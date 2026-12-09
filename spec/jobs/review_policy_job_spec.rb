# frozen_string_literal: true

require "rails_helper"
require "fugit"

RSpec.describe ReviewPolicyJob, type: :job do
  include ActiveJob::TestHelper

  it "runs the policies and writes a review_policy_run report" do
    expect { described_class.perform_now(trigger: "nightly") }.to change { MaintenanceReport.by_type("review_policy_run").count }.by(1)
    expect(MaintenanceReport.by_type("review_policy_run").last.data["trigger"]).to eq("nightly")
  end

  # A separate session (transactional tests share one pooled connection, and GET_LOCK is
  # re-entrant within a session).
  it "never overlaps a run already holding the lock" do
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    holder = Mysql2::Client.new(**config.slice(:host, :port, :socket, :username, :password, :database))
    holder.query("SELECT GET_LOCK('#{described_class::LOCK_PREFIX}:#{config[:database]}', 0)")

    expect(described_class.perform_now).to be_nil
    expect(MaintenanceReport.by_type("review_policy_run")).not_to exist
  ensure
    holder&.close
  end

  describe ".running? (1.86.2)" do
    it "is false when no run holds the lock and no job is waiting" do
      expect(described_class.running?).to be(false)
    end

    it "is true while another session holds the run's lock" do
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      holder = Mysql2::Client.new(**config.slice(:host, :port, :socket, :username, :password, :database))
      holder.query("SELECT GET_LOCK('#{described_class::LOCK_PREFIX}:#{config[:database]}', 0)")

      expect(described_class.running?).to be(true)
    ensure
      holder&.close
    end

    # The test database has no Solid Queue tables, so the job half is stubbed.
    it "is true while a Solid Queue job of the class hasn't finished" do
      allow(described_class).to receive(:pending_job?).and_return(true)

      expect(described_class.running?).to be(true)
    end
  end

  it "is enqueued only when rows were seeded" do
    expect { described_class.enqueue_if_seeded(trigger: "stale_scan", seeded: []) }.not_to have_enqueued_job(described_class)
    expect { described_class.enqueue_if_seeded(trigger: "stale_scan", seeded: 0) }.not_to have_enqueued_job(described_class)
    expect { described_class.enqueue_if_seeded(trigger: "compaction", seeded: false) }.not_to have_enqueued_job(described_class)
    expect { described_class.enqueue_if_seeded(trigger: "project_scan", seeded: [ :row ]) }
      .to have_enqueued_job(described_class).with(trigger: "project_scan")
  end

  it "is enqueued after a stale scan that seeded rows, and not after one that seeded none" do
    allow(AppSettings).to receive(:stale_memory_scan_enabled?).and_return(true)
    allow(StaleMemoryScanner).to receive(:scan).and_return(items: [], contradiction_items: [], next_watermark: Time.current)
    expect { StaleMemoryScanJob.perform_now }.not_to have_enqueued_job(described_class)

    entity = MemoryEntity.create!(name: "SynthWidget", entity_type: "Component")
    observation = MemoryObservation.create!(memory_entity: entity, content: "SynthWidget expired.", valid_until: 1.day.ago)
    item = StaleMemoryScanner.item(entity.id, entity.name, [ observation ], signal: "valid_until_elapsed", reason: "synthetic")
    allow(StaleMemoryScanner).to receive(:scan).and_return(items: [ item ], contradiction_items: [], next_watermark: Time.current)
    expect { StaleMemoryScanJob.perform_now }.to have_enqueued_job(described_class).with(trigger: "stale_scan")
  end

  # R3-3b (answer 21): production has no night entries; there it runs as a step of the scheduled run.
  it "is scheduled in development, and is a step of the scheduled run in production" do
    recurring = YAML.load_file(Rails.root.join("config/recurring.yml"))

    config = recurring.dig("development", "review_policy")
    expect(config).to include("class" => "ReviewPolicyJob", "queue" => "low_priority")
    expect(Fugit.parse(config["schedule"], multi: :fail)).to be_a(Fugit::Cron)
    expect(config["class"].safe_constantize).to eq(described_class)
    expect(recurring.fetch("production").values.map { |entry| entry["class"] }).not_to include("ReviewPolicyJob")
    expect(ScheduledRun::ORDER).to include("ReviewPolicyJob")
  end
end
