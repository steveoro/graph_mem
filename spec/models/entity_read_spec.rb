# frozen_string_literal: true

require "rails_helper"

RSpec.describe EntityRead do
  include ActiveSupport::Testing::TimeHelpers

  let!(:service) { MemoryEntity.create!(name: "SynthService", entity_type: "Service") }
  let!(:router) { MemoryEntity.create!(name: "SynthRouter", entity_type: "Service") }

  def totals = described_class.order(:memory_entity_id, :read_on).pluck(:memory_entity_id, :read_on, :returned, :opened)

  describe ".record" do
    it "adds each call to the day's row, one row per entity and day" do
      travel_to(Time.zone.local(2026, 11, 3, 23, 50)) { described_class.record(returned: [ service.id, router.id ]) }
      travel_to(Time.zone.local(2026, 11, 4, 0, 10)) do
        described_class.record(returned: [ service.id ])
        described_class.record(returned: [ service.id ])
        described_class.record(opened: [ service.id ])
      end

      third, fourth = Date.new(2026, 11, 3), Date.new(2026, 11, 4)
      expect(totals).to eq([ [ service.id, third, 1, 0 ], [ service.id, fourth, 2, 1 ], [ router.id, third, 1, 0 ] ])
    end

    it "counts an entity once per call, and leaves out an id that isn't there" do
      described_class.record(opened: [ service.id, service.id, 0, nil ])

      expect(totals).to eq([ [ service.id, Date.current, 0, 1 ] ])
    end

    it "sends one statement, and none with nothing to count" do
      statements = []
      count = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?("entity_reads") }

      ActiveSupport::Notifications.subscribed(count, "sql.active_record") do
        described_class.record
        described_class.record(returned: [], opened: [])
        described_class.record(returned: [ service.id, router.id ])
      end

      expect(statements.size).to eq(1)
    end
  end

  # A write can hold an entity's row for long (an import, a merge): the count is skipped, the reader never waits.
  describe "an entity another session has locked" do
    self.use_transactional_tests = false

    # Real commits: nothing rolls these back.
    after do
      ids = [ service.id, router.id ]
      MemoryEntity.where(id: ids).delete_all
      AuditLog.where(auditable_type: "MemoryEntity", auditable_id: ids).delete_all
    end

    it "doesn't wait for it" do
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      writer = Mysql2::Client.new(config.slice(:host, :socket, :port, :username, :password, :database).compact)
      writer.query("START TRANSACTION")
      writer.query("SELECT id FROM memory_entities WHERE id = #{service.id} FOR UPDATE")

      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { described_class.record(opened: [ service.id ]) }.to raise_error(ActiveRecord::LockWaitTimeout)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at).to be < 0.9
      expect(totals).to be_empty

      writer.query("ROLLBACK")
      described_class.record(opened: [ service.id ])
      expect(totals).to eq([ [ service.id, Date.current, 0, 1 ] ])
      expect(described_class.connection.select_value("SELECT @@innodb_lock_wait_timeout")).to be > 0
    ensure
      writer&.close
    end
  end

  it "counts the opened ones of the last 90 days, today included" do
    { 0 => 2, 89 => 3, 90 => 100 }.each do |days, opened|
      described_class.create!(memory_entity: service, read_on: days.days.ago.to_date, opened: opened, returned: 7)
    end

    expect(described_class.opened_count(service.id)).to eq(5)
    expect(described_class.opened_count(router.id)).to eq(0)
  end

  it "keeps 400 days and goes with its entity" do
    rows = [ 401, 400, 0 ].map { |days| described_class.create!(memory_entity: service, read_on: days.days.ago.to_date, returned: 1) }

    expect(described_class.prune!).to eq(1)
    expect(described_class.ids).to match_array(rows.last(2).map(&:id))

    service.destroy!
    expect(described_class.count).to eq(0)
  end
end
