# frozen_string_literal: true

# Computes the keyword path (FactKeywords) of every active fact still pending (keywords_at NULL), in
# batches, until none is left (1.77.0). Requested by MemoryObservation's after_commit when a fact is
# written or its text changes (FactKeywordsJob.request!), and run as a step of the scheduled run for
# anything a request missed. One run at a time: a request while one is queued or running is
# discarded, and the running one picks up facts written meanwhile on its next batch. Off when the
# fact_keywords_enabled setting is. Inside "Run all scheduled jobs now" it stops between batches when
# a stop is requested (CooperativeStop).
#
# Dream State R3-3b (answer 23): the scheduled run performs it inline (perform_now skips
# limits_concurrency), so #perform also takes a database advisory lock (GET_LOCK, LOCK_NAME), before
# any transaction; a run that doesn't get it skips, and the one that holds it computes the pending
# facts. Its LLM calls run inside this lock, which is the job's own: it is never a compaction lock,
# and is never taken inside one.
class FactKeywordsJob < ApplicationJob
  queue_as :low_priority
  limits_concurrency to: 1, key: "fact_keywords", duration: 1.hour, on_conflict: :discard

  # The advisory lock's name, before ":<database>" (GET_LOCK names are server-wide).
  LOCK_NAME = "graph_mem.fact_keywords"

  BATCH_SIZE = 500
  # A guard on one run (BATCH_SIZE × this facts); the next request or night continues.
  MAX_BATCHES = 200
  # A burst of writes (an import, a scan) asks for one run, a moment after its first write.
  REQUEST_DELAY = 5
  # 1.83.0: LLM word batches per run that reach the LLM (FactKeywords::LlmWords::BATCH_SIZE facts
  # each); the next request or night continues. A batch the cloud gate refused isn't charged.
  LLM_BATCHES_PER_RUN = 25
  # Batches in a row the LLM failed to answer (down, not JSON) before the run gives up; one such
  # batch is passed over, so it never blocks the facts behind it. A batch the cloud gate refused
  # (nothing sent) never counts: the run walks past it, however many there are.
  LLM_EMPTY_BATCHES = 3

  class << self
    # Enqueues one run, at most once per REQUEST_DELAY in this process, when the setting is on.
    #
    # @return [Boolean] whether a run was enqueued
    def request!
      return false unless AppSettings.fact_keywords_enabled?

      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return false if @requested_at && now - @requested_at < REQUEST_DELAY

      @requested_at = now
      set(wait: REQUEST_DELAY.seconds).perform_later
      true
    end

    # Forgets the last request (specs).
    def reset_request!
      @requested_at = nil
    end
  end

  # @return [Integer] the facts computed; 0 when another run holds the lock
  def perform
    return 0 unless AppSettings.fact_keywords_enabled?

    with_run_lock { compute_pending } || 0
  end

  private

  # Runs the block while this connection holds the advisory lock; another run holding it makes this
  # one skip (no wait). Both statements bypass the query cache, as ProjectMembership's do.
  #
  # @return [Object, nil] the block's value; nil when the lock is taken
  def with_run_lock
    conn = ActiveRecord::Base.connection
    name = conn.quote("#{LOCK_NAME}:#{conn.current_database}")
    unless conn.uncached { conn.select_value("SELECT GET_LOCK(#{name}, 0)") }.to_i == 1
      Rails.logger.info("[FactKeywordsJob] skipped: another run is computing the pending facts")
      return nil
    end

    begin
      yield
    ensure
      conn.uncached { conn.select_value("SELECT RELEASE_LOCK(#{name})") }
    end
  end

  # @return [Integer] the facts computed (paths, then LLM words)
  def compute_pending
    computed = 0
    # 1.84.0: a scheduled run shows how far this step is (StepProgress); counted only there.
    total = pending_count { MemoryObservation.active.keywords_pending }
    StepProgress.report(done: 0, total: total, label: "Keyword paths")
    MAX_BATCHES.times do
      # Inside a scheduled run with a stop requested (1.81.0): the rest stays pending for the next run.
      break if CooperativeStop.requested?

      batch = MemoryObservation.active.keywords_pending.includes(:memory_entity).order(:id).limit(BATCH_SIZE).to_a
      break if batch.empty?

      computed += FactKeywords.compute!(batch)
      StepProgress.report(done: computed, total: total, label: "Keyword paths")
    end
    computed + compute_llm_words
  end

  # 1.83.0: the LLM words of facts whose path is computed (FactKeywords::LlmWords), at most
  # LLM_BATCHES_PER_RUN batches, stopping between batches inside a scheduled run asked to stop.
  # 1.84.0: inside a scheduled run there is no cap (Stop works between batches), and the step's
  # progress is reported.
  #
  # @return [Integer] the facts stamped
  def compute_llm_words
    return 0 unless FactKeywords::LlmWords.enabled?

    stamped = 0
    after_id = 0
    empty = 0
    asked = 0
    walked = 0
    capped = !CooperativeStop.active?
    total = pending_count { MemoryObservation.active.where.not(keywords_at: nil).llm_words_pending }
    StepProgress.report(done: 0, total: total, label: "LLM words")
    # Ends: the cursor only moves forward, and the loop breaks on an empty batch, the cap (outside a
    # scheduled run) or a stop.
    loop do
      break if (capped && asked >= LLM_BATCHES_PER_RUN) || CooperativeStop.requested?

      batch = MemoryObservation.active.where.not(keywords_at: nil).llm_words_pending.where("memory_observations.id > ?", after_id)
                               .includes(:memory_entity).order(:id).limit(FactKeywords::LlmWords::BATCH_SIZE).to_a
      break if batch.empty?

      after_id = batch.last.id
      refused = []
      unanswered = []
      answered = []
      done = FactKeywords::LlmWords.compute!(batch, refused: refused, unanswered: unanswered, answered: answered)
      stamped += done
      walked += batch.size
      StepProgress.report(done: [ walked, total ].min, total: total, label: "LLM words")
      # The whole batch refused by the cloud gate (nothing sent): neither the LLM failing nor a call to
      # charge. With done 0 the batch holds no named fact, so every fact in it was asked or refused.
      next if done.zero? && refused.size == batch.size

      asked += 1
      # Failed: the LLM was asked and answered none of the batch, even when its facts naming an entity
      # were stamped without a call (1.84.0: no cap in a scheduled run bounds it otherwise). One answered
      # project resets the count, so a project the LLM keeps failing never stops the others (Graphy).
      empty = unanswered.any? && answered.empty? ? empty + 1 : 0
      break if empty >= LLM_EMPTY_BATCHES
    end
    stamped
  end

  # @return [Integer] the scope's size inside a scheduled run (read past the query cache), 0 outside
  def pending_count
    return 0 unless StepProgress.active?

    MemoryObservation.uncached { yield.count }
  end
end
