# frozen_string_literal: true

# Ends a dream-state run's counting (Dream State R3-2, plan item 2), right after its relationship
# discovery phase: RelationDiscoveryRun.finish writes the seed, the counts and the candidates, and the
# adoption's suggestions may call the embedding endpoint. That is why it runs here, in a job of its
# own, and not inside the phase's last batch: a batch holds the compaction run's row lock, which every
# mutating MCP tool waits for (CompactionValve), so network calls there would make an agent's write wait.
#
# Enqueued by DreamStateCompactor#advance_phase! from inside that batch's transaction, and only once it
# commits (enqueue_after_transaction_commit: the queue has its own database, so the job could otherwise
# start before the phase's last counts are visible, or for a batch that rolled back). All of finish
# runs in one transaction: a failure rolls it back and is logged, and never touches the run, which has
# completed and queued its review policies already. A finished report makes it a no-op.
#
#   RelationDiscoveryFinishJob.perform_later(run.id)
class RelationDiscoveryFinishJob < ApplicationJob
  queue_as :default
  self.enqueue_after_transaction_commit = true

  # @param run_id [Integer] the CompactionRun
  # @return [void]
  def perform(run_id)
    run = CompactionRun.find_by(id: run_id)
    return unless run
    return if RelationDiscoveryRun.report_for(run)&.data&.dig("finished_at").present?

    ActiveRecord::Base.transaction { RelationDiscoveryRun.finish(run) }
  rescue StandardError => e
    Rails.logger.error("[DreamState] run #{run_id}: counting the verbs failed: #{e.message}")
  end
end
