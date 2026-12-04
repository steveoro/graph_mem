# frozen_string_literal: true

# Runs a dream-state compaction run (DreamStateCompactor) in time slices (R3-0): each job processes
# batches for up to SLICE_SECONDS, then enqueues one follow-up job while work remains. A batch is
# the unit of work a job ran before R3-0: the membership lock when its phase needs it,
# run.with_lock, one DreamStateCompactor#process_batch!. Both locks are taken and released by every
# batch, so no transaction and no hold of the run row or the membership lock lasts longer than one
# batch, and a pause request (CompactionValve, the operator's Pause, ScheduledRunJob.stop!) gets
# the run row between two batches, as it got it between two jobs.
#
#   DreamStateCompactionJob.perform_later(run.id) # continues that run
#   DreamStateCompactionJob.perform_later         # starts or resumes one (CompactionRunner.acquire_run!)
class DreamStateCompactionJob < ApplicationJob
  queue_as :default

  # How long a batch waits to run again when the membership lock stayed busy.
  LOCK_RETRY_WAIT = 1.minute
  DEFAULT_SLICE_SECONDS = 2

  # @param value [String, nil] DREAM_STATE_SLICE_SECONDS
  # @return [Integer] whole seconds, clamped to 0..30; blank or not a whole number gives the default (a
  #   blank value from docker-compose or a typo must not switch slicing off, as 0 does) (Graphy, #230)
  def self.slice_seconds(value)
    (Integer(value.presence || DEFAULT_SLICE_SECONDS.to_s, 10, exception: false) || DEFAULT_SLICE_SECONDS).clamp(0, 30)
  end

  # How long one job keeps running batches before it hands the run to a follow-up job, in whole
  # seconds (DREAM_STATE_SLICE_SECONDS, 0 to 30). 0 is one batch per job, the behaviour before R3-0.
  SLICE_SECONDS = slice_seconds(ENV["DREAM_STATE_SLICE_SECONDS"])
  # A run in one of these has nothing left to do.
  ENDED = %w[completed failed].freeze
  # Batch results after which the run has work left (#run_batch).
  CONTINUING = %i[continued phase_moved].freeze

  # @return [#call] the slice's clock, monotonic seconds (a spec may set a fake one)
  attr_writer :clock

  # Re-enqueue while work remains so recurring triggers can also resume paused runs.
  #
  # @param run_id [Integer, nil] the CompactionRun; nil starts or resumes one
  # @return [void]
  def perform(run_id = nil)
    unless AppSettings.dream_state_compactor_enabled?
      Rails.logger.info("[DreamState] Skipping compaction — dream-state compactor is disabled")
      return
    end

    run = resolve_run(run_id)
    return unless run
    return if run.status.in?(ENDED)

    run_preflight(run) if preflight_pending?(run)
    run_slice(run)
  rescue ProjectMembership::LockTimeout => e
    # An import, backfill or merge holds the lock: the batch runs later and the run isn't failed.
    Rails.logger.warn "[DreamState] run #{run&.id} waits for the membership lock: #{e.message}"
    self.class.set(wait: LOCK_RETRY_WAIT).perform_later(run.id) if run
  rescue StandardError => e
    run&.mark_failed!(e)
    if run&.operation_progress
      run.operation_progress.fail!(e)
      OperationProgressBroadcaster.call(run.operation_progress)
    end
    Rails.logger.error "[DreamState] run #{run_id} failed: #{e.message}"
    raise
  end

  private

  # Runs batches while the run continues and the slice lasts, then acts on the last result as a job
  # did on its one batch before R3-0: one follow-up job while work remains, the review policies on
  # completion. The clock is read after each batch, so a slice runs at least one; with
  # SLICE_SECONDS 0, exactly one. The enqueues happen outside every lock.
  def run_slice(run)
    deadline = clock.call + SLICE_SECONDS
    result = run_batch(run)
    result = run_batch(run) while CONTINUING.include?(result) && clock.call < deadline

    case result
    when *CONTINUING
      self.class.perform_later(run.id)
    when :paused, :completed
      Rails.logger.info "[DreamState] run #{run.id} #{result}"
      enqueue_review_policies(run) if result == :completed
    end
  end

  # One batch. run.with_lock's transaction wraps it, so a batch that can move or merge entities
  # takes the membership lock before it (DreamStateCompactor.with_membership_lock). The phase is
  # read fresh for that choice; if an overlapping job still advanced the run into a membership
  # phase before the row lock, the batch doesn't run, and the next one takes the lock instead of
  # taking it inside the transaction.
  #
  # @return [Symbol] process_batch!'s :continued, :paused or :completed; :phase_moved (the next
  #   batch takes the membership lock); :ended (the run completed or failed meanwhile)
  def run_batch(run)
    locked_phase = run.reload.phase
    DreamStateCompactor.with_membership_lock(locked_phase) do
      run.with_lock do
        run.reload
        next :ended if run.status.in?(ENDED)
        next :phase_moved if DreamStateCompactor.membership_phase?(run.phase) && !DreamStateCompactor.membership_phase?(locked_phase)

        DreamStateCompactor.new(run: run).process_batch!
      end
    end
  end

  def clock
    @clock ||= -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
  end

  # The integrity sweep, once per run before its first batch; a failed sweep is logged and the run
  # goes on.
  def run_preflight(run)
    begin
      result = GraphIntegrityService.call
      queue_integrity_issues(run, result)
      log_integrity_summary(result)
    rescue StandardError => e
      Rails.logger.error "[DreamState] Pre-flight integrity sweep failed: #{e.message}"
    end
    run.merge_stats!("integrity_sweep_done" => true)
  end

  # Once per run, before its first batch. The relation_types phase (first since R1a) keeps its
  # cursor in the stats, not in cursor_entity_id, so the run records that the sweep ran; a run
  # started before R1a has no flag and still runs it only while nothing was processed.
  def preflight_pending?(run)
    stats = run.stats || {}
    return false if stats["integrity_sweep_done"]

    run.cursor_entity_id.blank? && stats["entities_processed"].to_i.zero? && stats["relations_processed"].to_i.zero?
  end

  # Policies run after a completed compaction run that seeded review rows (any flush or the sweep).
  def enqueue_review_policies(run)
    reports = MaintenanceReport.by_type("compaction_review").where("JSON_VALUE(data, '$.source_ref') = ?", run.id.to_s)
    ReviewPolicyJob.enqueue_if_seeded(trigger: "compaction",
                                      seeded: MaintenanceReportRow.where(maintenance_report_id: reports.select(:id)).exists?)
  end

  def resolve_run(run_id)
    run_id ? CompactionRun.find_by(id: run_id) : CompactionRunner.acquire_run!
  end

  def queue_integrity_issues(run, result)
    review_items = []

    (result.dig(:embeddings_backfilled, :failed) || []).each do |failed|
      review_items << {
        id: SecureRandom.uuid,
        kind: "embedding_backfill_failed",
        entity_id: failed[:entity_id],
        entity_name: failed[:name],
        issue: "Embedding backfill failed — Ollama may be unavailable"
      }
    end

    (result[:observation_lifecycle_issues] || []).each do |issue|
      review_items << issue.merge(id: SecureRandom.uuid)
    end

    return if review_items.empty?

    CompactionReviewService.seed_report(
      report_type: "compaction_review",
      source: "integrity_sweep",
      source_ref: run.id,
      items: review_items
    )
  end

  def log_integrity_summary(result)
    Rails.logger.info "[DreamState] Pre-flight: " \
      "backfilled #{result.dig(:embeddings_backfilled, :backfilled) || 0} embeddings, " \
      "repaired #{result[:counters_repaired]} counters, " \
      "removed #{result[:dangling_relations_removed]} dangling relations, " \
      "found #{(result[:observation_lifecycle_issues] || []).size} lifecycle issues"
  end
end
