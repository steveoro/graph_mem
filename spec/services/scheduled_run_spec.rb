# frozen_string_literal: true

require "rails_helper"

# 1.81.0: every scheduled job once, in a safe order, for the "Run all scheduled jobs now" switch on
# System › Background jobs. Since Dream State R3-3b the steps are ORDER itself, in every environment;
# recurring.yml only gives a step its schedule (answers 21 and 26 of the R3 plan).
RSpec.describe ScheduledRun do
  let(:path) { Rails.root.join("tmp", "scheduled_run_#{SecureRandom.hex(4)}.yml") }

  after do
    FileUtils.rm_f(path)
    AppSettings.where(var: "enable_garbage_collector").delete_all
  end

  def schedule(env, entries)
    path.write({ env => entries }.to_yaml)
    path
  end

  it "has the steps of ORDER, each once, with its first schedule in this environment, or none" do
    schedule("production", {
      "backup_at_13" => { "class" => "DatabaseBackupJob", "schedule" => "every day at 1pm" },
      "garbage_collection" => { "class" => "GarbageCollectionJob", "schedule" => "at 2pm every day" },
      "backup_at_17" => { "class" => "DatabaseBackupJob", "schedule" => "every day at 5pm" },
      "cleanup" => { "command" => "ExportJob.cleanup_old_exports", "schedule" => "every hour" }
    })

    steps = described_class.steps(env: "production", path: path)

    expect(steps.map(&:entry)).to eq(described_class::ORDER)
    expect(steps.to_h { |step| [ step.entry, step.schedule ] }.compact).to eq(
      "DatabaseBackupJob" => "every day at 1pm", "GarbageCollectionJob" => "at 2pm every day",
      "ExportJob.cleanup_old_exports" => "every hour"
    )
    expect(steps.first.label).to eq("Database backup")
    expect(steps.last.label).to eq("ExportJob.cleanup_old_exports")
  end

  it "has the same steps in an environment that schedules none of them (development gains the backup and GC)" do
    schedule("development", { "prune" => { "class" => "ChangeSetPruneJob", "schedule" => "at 5:30am every day" } })

    expect(described_class.steps(env: "development", path: path).map(&:entry)).to eq(described_class::ORDER)
    expect(described_class.steps(env: "production", path: path).map(&:schedule).compact).to eq([])
    expect(described_class.steps(env: "development").map(&:entry)).to include("DatabaseBackupJob", "GarbageCollectionJob")
  end

  it "runs a command as a class method, and refuses any other command" do
    expect(ScheduledRun::Step.new(entry: "ExportJob.cleanup_old_exports", schedule: nil).run!).to be_nil.or be_an(Array)
    expect { ScheduledRun::Step.new(entry: "system('true')", schedule: nil).run! }.to raise_error(ArgumentError, /not a Class\.method/)
  end

  it "reports a step whose own setting is off" do
    schedule("production", { "gc" => { "class" => "GarbageCollectionJob", "schedule" => "at 2pm every day" },
                             "prune" => { "class" => "ChangeSetPruneJob", "schedule" => "at 5:30am every day" } })
    AppSettings.enable_garbage_collector = false

    gc, prune = described_class.steps(env: "production", path: path).index_by(&:entry).values_at("GarbageCollectionJob", "ChangeSetPruneJob")

    expect(gc.enabled?).to be(false)
    expect(prune.enabled?).to be(true)
  end

  it "knows the compaction and the stoppable steps" do
    steps = described_class.steps(env: "production").index_by(&:entry)

    expect(steps.values.select(&:compaction?).map(&:entry)).to eq(%w[DreamStateCompactionJob])
    expect(steps.values.select(&:stoppable?).map(&:entry)).to eq(%w[EmbeddingScheduledBackfillJob FactKeywordsJob KnowledgeConsolidationJob])
  end

  it "never makes the catch-up job a step: it starts the run" do
    schedule("production", {
      "catch_up" => { "class" => "ScheduledRunCatchUpJob", "schedule" => "every 5 minutes" },
      "prune" => { "class" => "ChangeSetPruneJob", "schedule" => "at 5:30am every day" }
    })

    expect(described_class.steps(env: "production", path: path).map(&:entry)).not_to include("ScheduledRunCatchUpJob")
  end

  it "has a step for every job config/recurring.yml schedules: place a newly scheduled job in ORDER" do
    %w[development production].each do |env|
      scheduled = described_class.schedules(env: env).keys - described_class::EXCLUDED

      expect(scheduled - described_class::ORDER).to eq([]), env
    end
  end
end
