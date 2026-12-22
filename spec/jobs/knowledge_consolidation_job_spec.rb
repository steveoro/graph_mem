# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1a: the scheduled step that runs a knowledge consolidation pass.
RSpec.describe KnowledgeConsolidationJob do
  let(:app) { fs_project!("SynthApp") }
  let(:provider) { kc_provider { |_id, _text| { aspects: [ "implementation" ], kind: "rule" } } }

  before { fs_observe!(fs_member!(app, "SynthBilling"), "Invoices are numbered per year.") }

  def perform = with_llm_provider(provider) { described_class.perform_now }

  it "does nothing while the setting is off: no prompt, no report, no seed" do
    expect(perform).to be_nil
    expect(provider.calls).to be_empty
    expect([ MaintenanceReport.count, TopicLabel.count ]).to eq([ 0, 0 ])
  end

  it "runs a pass when on" do
    kc_enable!

    expect(perform).to have_attributes(report_type: "knowledge_consolidation_run")
    expect(provider.calls.size).to eq(2)
  end

  it "doesn't start while a compaction run is running" do
    kc_enable!
    CompactionRun.create!(status: "running", phase: "orphans", stats: {}, started_at: Time.current)

    expect(perform).to be_nil
    expect(provider.calls).to be_empty
  end

  it "skips while another pass holds the advisory lock" do
    kc_enable!
    conn = ActiveRecord::Base.connection
    name = conn.quote("#{described_class::LOCK_NAME}:#{conn.current_database}")
    holder = stub_const("KnowledgeConsolidationLockHolder", Class.new(ActiveRecord::Base) { self.abstract_class = true })
    holder.establish_connection(ActiveRecord::Base.connection_db_config)
    expect(holder.connection.select_value("SELECT GET_LOCK(#{name}, 0)").to_i).to eq(1)

    expect(perform).to be_nil
    expect(provider.calls).to be_empty
  ensure
    holder&.connection&.select_value("SELECT RELEASE_LOCK(#{name})")
    holder&.connection_pool&.disconnect!
  end

  it "is a stoppable step of the scheduled run, after the keyword paths and before the stale memory scan" do
    order = ScheduledRun::ORDER
    expect(order.index("KnowledgeConsolidationJob")).to eq(order.index("FactKeywordsJob") + 1)
    expect(order.index("StaleMemoryScanJob")).to eq(order.index("KnowledgeConsolidationJob") + 1)
    expect(ScheduledRun::SETTINGS["KnowledgeConsolidationJob"]).to eq(:knowledge_consolidation_enabled?)
    expect(ScheduledRun::STOPPABLE).to include("KnowledgeConsolidationJob")
  end

  it "keeps its own concurrency key, and shares the one cloud semaphore while its chain names a cloud provider" do
    AppSettings.clear_cache
    expect(described_class.new.concurrency_key).to eq("KnowledgeConsolidationJob/knowledge_consolidation")
    AppSettings.llm_chain_consolidation = "devin,ollama"
    expect(described_class.new.concurrency_key).to eq("llm/llm_cloud")
    expect(described_class.concurrency_limit).to eq(1)

    # R4-2: a pass also asks the judge (the "fixed by" links).
    AppSettings.llm_chain_consolidation = "ollama"
    AppSettings.llm_chain_judge = "devin,ollama"
    expect(described_class.new.concurrency_key).to eq("llm/llm_cloud")
  ensure
    AppSettings.clear_cache
  end
end
