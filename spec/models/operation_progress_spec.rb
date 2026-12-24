# frozen_string_literal: true

require "rails_helper"

RSpec.describe OperationProgress, type: :model do
  describe ".start!" do
    it "captures a fixed baseline and creates a unique operation ID" do
      operation = described_class.start!(operation_type: "import", total_count: 3)

      expect(operation.operation_id).to be_present
      expect(operation.status).to eq("running")
      expect(operation.current_count).to eq(0)
      expect(operation.total_count).to eq(3)
    end
  end

  describe "#update_progress!" do
    it "does not allow current progress or total to regress" do
      operation = described_class.start!(operation_type: "export", total_count: 10)
      operation.update_progress!(current: 5, total: 10)
      operation.update_progress!(current: 2, total: 4)

      expect(operation.reload.current_count).to eq(5)
      expect(operation.total_count).to eq(10)
      expect(operation.percentage).to eq(50.0)
    end
  end

  # 1.103.0 (docs/plans/done/ranking-undo-and-ui-plan.md, item 4)
  describe ".prune!" do
    def row(status, age, type: "export", **details)
      described_class.create!(operation_id: SecureRandom.uuid, operation_type: type, status: status, details: details, created_at: age.ago)
    end

    around do |example|
      previous = AppSettings.operation_progress_retention_days
      example.run
    ensure
      AppSettings.operation_progress_retention_days = previous
    end

    it "deletes completed rows after 90 days and failed ones after 180, and never an active one" do
      old = [ row("completed", 91.days), row("failed", 181.days) ]
      kept = [ row("completed", 89.days), row("failed", 179.days), row("pending", 400.days), row("running", 400.days), row("paused", 400.days),
               row("completed", 1.day) ]

      expect(described_class.prune!).to eq(2)
      expect(described_class.where(id: old.map(&:id))).to be_empty
      expect(described_class.where(id: kept.map(&:id)).count).to eq(kept.size)
    end

    it "follows the setting, and deletes nothing at 0" do
      old = row("completed", 11.days)
      row("completed", 1.day)

      AppSettings.operation_progress_retention_days = 0
      expect(described_class.prune!).to eq(0)
      AppSettings.operation_progress_retention_days = 10
      expect(described_class.prune!).to eq(1)
      expect(described_class.exists?(old.id)).to be(false)
    end

    it "keeps the last row and the last completed one of each kind and project, so a project keeps its scan folder" do
      synth, other = [ "Synth One", "Synth Two" ].map { |name| MemoryEntity.create!(name: name, entity_type: "Project") }
      older = row("completed", 500.days, type: "project_scan", project_entity_id: synth.id, project_root: "/synthetic/old")
      scan = row("completed", 400.days, type: "project_scan", project_entity_id: synth.id, project_root: "/synthetic/one")
      failed = row("failed", 390.days, type: "project_scan", project_entity_id: synth.id)
      elsewhere = row("completed", 1.day, type: "project_scan", project_entity_id: other.id, project_root: "/synthetic/two")
      run = row("completed", 300.days, type: "scheduled_run")

      described_class.prune!

      expect(described_class.where(id: [ older, scan, failed, elsewhere, run ].map(&:id)).ids).to match_array([ scan, failed, elsewhere, run ].map(&:id))
      expect(synth.last_scan_root).to eq("/synthetic/one")
    end

    it "clears a compaction run's reference and keeps the run" do
      old = row("completed", 91.days, type: "compaction")
      row("completed", 1.day, type: "compaction")
      run = CompactionRun.create!(status: "completed", operation_progress: old)

      expect(described_class.prune!).to eq(1)
      expect(run.reload.operation_progress_id).to be_nil
    end
  end

  it "completes at one hundred percent" do
    operation = described_class.start!(operation_type: "garbage_collection", total_count: 2)
    operation.complete!(current: 2)

    expect(operation.reload.status).to eq("completed")
    expect(operation.percentage).to eq(100.0)
  end
end
