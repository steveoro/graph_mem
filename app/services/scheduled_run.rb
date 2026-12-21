# frozen_string_literal: true

# What "Run all scheduled jobs now" runs (1.81.0): every job of ORDER, once, in that order: a backup
# first, then the jobs that delete or merge, then the ones that read what those changed. Since Dream
# State R3-3b (answers 21 and 26 of docs/plans/done/relation-discovery-plan.md) the steps are ORDER itself,
# in every environment, each behind its own setting (SETTINGS); a step's schedule is its job's first
# schedule in this environment's section of config/recurring.yml, nil when it has none (production
# keeps only the backups, garbage collection and the export cleanup there: the idle trigger starts the
# run). ScheduledRunJob runs the steps. ScheduledRunCatchUpJob, which starts the run, is in the
# schedule but is never a step (EXCLUDED); spec/services/scheduled_run_spec.rb flags any other
# scheduled job missing from ORDER.
#
#   ScheduledRun.steps.map(&:entry) # => ["DatabaseBackupJob", "GarbageCollectionJob", …]
#   ScheduledRun.steps.first.label  # => "Database backup"
module ScheduledRun
  SCHEDULE_PATH = Rails.root.join("config/recurring.yml").freeze

  ORDER = %w[
    DatabaseBackupJob GarbageCollectionJob DreamStateCompactionJob EmbeddingScheduledBackfillJob FactKeywordsJob
    KnowledgeConsolidationJob StaleMemoryScanJob ReviewPolicyJob MaintenanceReportRowCleanupJob ChangeSetPruneJob
    ExportJob.cleanup_old_exports
  ].freeze

  # Each job's own on/off setting (an AppSettings predicate): a step whose setting is off is skipped.
  SETTINGS = {
    "DatabaseBackupJob" => :scheduled_backups_enabled?,
    "GarbageCollectionJob" => :garbage_collector_enabled?,
    "DreamStateCompactionJob" => :dream_state_compactor_enabled?,
    "EmbeddingScheduledBackfillJob" => :scheduled_embedding_backfill_enabled?,
    "FactKeywordsJob" => :fact_keywords_enabled?,
    "KnowledgeConsolidationJob" => :knowledge_consolidation_enabled?,
    "StaleMemoryScanJob" => :stale_memory_scan_enabled?
  }.freeze

  # Jobs that stop between batches when a stop is requested (CooperativeStop); their progress lives
  # in the database, so running them again continues the work.
  STOPPABLE = %w[EmbeddingScheduledBackfillJob FactKeywordsJob KnowledgeConsolidationJob].freeze

  # Scheduled jobs that are not steps of the run: the catch-up job starts the run, so it can't be one.
  EXCLUDED = %w[ScheduledRunCatchUpJob].freeze

  COMPACTION = "DreamStateCompactionJob"
  CLASS_NAME = /\A[A-Z]\w*(?:::[A-Z]\w*)*\z/
  COMMAND = /\A(?<receiver>[A-Z]\w*(?:::[A-Z]\w*)*)\.(?<method>[a-z_]\w*[!?]?)\z/

  # Arguments a step's job is performed with.
  ARGS = { "ReviewPolicyJob" => { trigger: "scheduled_run" } }.freeze

  # One job of the run. `entry` is the job class name, or the command (a Ruby expression from
  # config/recurring.yml); `schedule` its schedule there.
  Step = Data.define(:entry, :schedule) do
    # @return [String] "Database backup" for DatabaseBackupJob; a command as written
    def label
      command? ? entry : entry.delete_suffix("Job").underscore.humanize
    end

    # @return [Boolean] false when the job's own setting (SETTINGS) is off
    def enabled?
      setting = SETTINGS[entry]
      setting.nil? || AppSettings.public_send(setting)
    end

    def compaction? = entry == COMPACTION

    def stoppable? = STOPPABLE.include?(entry)

    def command? = !entry.match?(CLASS_NAME)

    # Performs the job inline, or calls the command's class method. A command is never evaluated:
    # only the `Class.method` form (ExportJob.cleanup_old_exports) runs.
    #
    # @raise [ArgumentError] for a command of another form
    def run!
      return entry.constantize.perform_now(**ARGS.fetch(entry, {})) unless command?

      match = entry.match(COMMAND)
      raise ArgumentError, "#{entry}: not a Class.method command" unless match

      match[:receiver].constantize.public_send(match[:method])
    end
  end

  module_function

  # @param env [String] the recurring.yml section the schedules are read from
  # @param path [Pathname] the schedule file (specs pass a synthetic one)
  # @return [Array<Step>] one per ORDER entry, in ORDER, with its schedule or nil
  def steps(env: Rails.env, path: SCHEDULE_PATH)
    scheduled = schedules(env: env, path: path)
    ORDER.map { |entry| Step.new(entry: entry, schedule: scheduled[entry]) }
  end

  # @param env [String] the recurring.yml section
  # @param path [Pathname]
  # @return [Hash{String => String}] each scheduled job (class or command) to its first schedule there
  def schedules(env: Rails.env, path: SCHEDULE_PATH)
    section = YAML.safe_load(path.read, aliases: true)&.fetch(env.to_s, nil) || {}
    section.values.each_with_object({}) do |config, scheduled|
      entry = config["class"] || config["command"]
      scheduled[entry] ||= config["schedule"] if entry
    end
  end
end
