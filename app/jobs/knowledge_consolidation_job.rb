# frozen_string_literal: true

# Dream State R4-1a (docs/plans/done/knowledge-consolidation-plan.md item 8): labels facts and entities at idle time
# with topic labels from one shared vocabulary (KnowledgeConsolidation::Pass). A step of the scheduled run, after
# FactKeywordsJob and before StaleMemoryScanJob; not a dream-state phase, so its LLM calls never sit inside the
# compaction run's lock. Off (knowledge_consolidation_enabled, default false), it does nothing and builds no
# prompt. One pass at a time: a database advisory lock (GET_LOCK, as FactKeywordsJob's), since the scheduled run
# performs it inline and perform_now skips limits_concurrency. No pass starts while a compaction run is running,
# so it reads a graph no merge is changing. Since R4-2 a pass also asks the judge (the "fixed by" links), so it takes
# the one cloud slot while either task's chain names a cloud provider; since R4-3a it also writes the topic summaries
# of long fact lists (KnowledgeConsolidation::Summarizer), with the labels' own task.
class KnowledgeConsolidationJob < ApplicationJob
  queue_as :low_priority
  limits_concurrency to: 1, duration: 2.hours,
                     group: ->(*) { Llm::Router.concurrency_for(self.class.cloud_task, self.class.name, Llm::Router::CLOUD_GROUP) },
                     key: ->(*) { Llm::Router.concurrency_for(self.class.cloud_task, "knowledge_consolidation", Llm::Router::CLOUD_KEY) }

  # The advisory lock's name, before ":<database>" (GET_LOCK names are server-wide).
  LOCK_NAME = "graph_mem.knowledge_consolidation"

  # The tasks a pass calls.
  TASKS = %i[consolidation judge].freeze

  # @return [Symbol] the task that decides the concurrency key: the first with a cloud chain, else the pass's own
  def self.cloud_task = TASKS.find { |task| Llm::Router.cloud_chain?(task) } || TASKS.first

  # @return [MaintenanceReport, nil] the pass's report; nil when off, during a compaction run, or while another
  #   pass holds the lock
  def perform
    return nil unless KnowledgeConsolidation.enabled?
    return log_skip("a compaction run is running") if CompactionRun.dream_state_active?

    with_run_lock { KnowledgeConsolidation::Pass.new.call }
  end

  private

  # @return [Object, nil] the block's value; nil when another pass holds the lock (no wait)
  def with_run_lock
    conn = ActiveRecord::Base.connection
    name = conn.quote("#{LOCK_NAME}:#{conn.current_database}")
    return log_skip("another pass is running") unless conn.uncached { conn.select_value("SELECT GET_LOCK(#{name}, 0)") }.to_i == 1

    begin
      yield
    ensure
      conn.uncached { conn.select_value("SELECT RELEASE_LOCK(#{name})") }
    end
  end

  def log_skip(reason)
    Rails.logger.info("[KnowledgeConsolidationJob] skipped: #{reason}")
    nil
  end
end
