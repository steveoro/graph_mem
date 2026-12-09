# frozen_string_literal: true

require "rails_helper"

# The scheduled run's starter: the idle trigger (Dream State R3-3b, item 8 of the R3 plan; the boot
# catch-up of 1.86.0 before). It starts "Run all scheduled jobs now" after an idle hour, stops it when
# someone comes back and resumes it after the next idle period.
RSpec.describe ScheduledRunCatchUpJob do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  # The test environment keeps no Solid Queue tables (production has them in its own SQLite queue
  # database): create the one table the job reads, the way db/queue_schema.rb defines it.
  before(:all) do
    ActiveRecord::Base.connection.create_table :solid_queue_processes, if_not_exists: true do |t|
      t.string :kind, null: false
      t.datetime :last_heartbeat_at, null: false
      t.bigint :supervisor_id
      t.integer :pid, null: false
      t.string :hostname
      t.text :metadata
      t.datetime :created_at, null: false
      t.string :name, null: false
    end
  end

  after(:all) { ActiveRecord::Base.connection.drop_table :solid_queue_processes, if_exists: true }

  let(:calls) { [] }
  # Called, in order, by the first step of a run (SynthActivityJob): what happens while it runs.
  let(:during_step) { [] }

  before do
    log = calls
    hooks = during_step
    stub_const("SynthActivityJob", Class.new(ApplicationJob) { define_method(:perform) { log << :activity; hooks.shift&.call } })
    stub_const("SynthBetaJob", Class.new(ApplicationJob) { define_method(:perform) { log << :beta } })
    allow(ScheduledRun).to receive(:steps).and_return(%w[SynthActivityJob SynthBetaJob].map { |entry| ScheduledRun::Step.new(entry: entry, schedule: nil) })
    travel_to(at(7, 0))
    supervisor(age: 0.minutes) # booted at 07:00
    finished_run(started: at(18, 30) - 1.day, finished: at(19, 30) - 1.day) # yesterday's run: no fallback today
  end

  after do
    travel_back
    OperationProgress.where(operation_type: %w[scheduled_run compaction]).delete_all
    CompactionRun.delete_all
    AppSettings.where(var: %w[scheduled_run_catch_up_enabled scheduled_run_idle_minutes scheduled_run_min_gap_hours]).delete_all
  end

  # @return [Time] that time on the scenarios' day
  def at(hour, minute = 0) = Time.zone.local(2026, 12, 9, hour, minute, 0)

  # A Solid Queue supervisor that has been up for `age` and still beats.
  def supervisor(age: 25.minutes, kind: "Supervisor(fork)", heartbeat: Time.current)
    SolidQueue::Process.create!(kind: kind, name: "supervisor-#{SecureRandom.hex(4)}", pid: rand(2..99_999),
                                last_heartbeat_at: heartbeat, created_at: age.ago)
  end

  # The starter's tick, enqueued by the scheduler and performed at `time` (the supervisor still beating). By
  # default the machine stayed awake, ticking every 5 minutes since the last tick performed here (the
  # previous tick was enqueued `gap` before: the ticks in between are skipped, not missed); `gap: nil`
  # keeps the previous tick recorded, as after a sleep.
  def tick(time = nil, gap: 5.minutes)
    travel_to(time) if time
    SolidQueue::Process.update_all(last_heartbeat_at: Time.current)
    ActivityMark.starter_mark!("starter", gap.ago) if gap
    described_class.new.tap { |job| job.enqueued_at = Time.current }.perform_now
  end

  # A tick the scheduler enqueued at `enqueued` and a worker performed at `performed`, through the queue
  # (serialized, then deserialized as Solid Queue does).
  def queued_tick(enqueued, performed)
    travel_to(enqueued)
    described_class.perform_later
    travel_to(performed)
    SolidQueue::Process.update_all(last_heartbeat_at: Time.current)
    perform_enqueued_jobs(only: described_class)
  end

  # Ticks every 5 minutes from `from` to `to`, both included, and returns what each returned.
  def ticks(from, to)
    (0..((to - from) / 300).to_i).map { |n| tick(from + (n * 5).minutes) }
  end

  def tool_call(time = Time.current)
    ToolInvocation.create!(tool_name: "search", client_id: "synth-client", outcome: "ok", duration_ms: rand(1..80),
                           argument_keys: [ "query" ], created_at: time)
  end

  def finished_run(started:, finished:)
    OperationProgress.start!(operation_type: "scheduled_run", total_count: 1, details: { "steps" => [], "index" => 0 }).tap do |row|
      row.update!(status: "completed", started_at: started, finished_at: finished)
    end
  end

  # Performs the run's job as Solid Queue would: its steps, until it ends, pauses or waits.
  def run_job(row) = ScheduledRunJob.perform_now(row.operation_id, row.reload.details["token"])

  def runs = OperationProgress.where(operation_type: "scheduled_run").order(:id)

  def current_run = ScheduledRunJob.current

  def outcomes(row) = row.reload.details["steps"].map { |step| step["outcome"] }

  describe "the scenarios of item 8 (a job runs the steps)" do
    before { allow(ScheduledRunJob).to receive(:live_job?).and_return(true) }

    it "paused for activity at 9:30 and idle again from 10:00: at 11:00 the paused run resumes and no new run starts" do
      tool_call(at(8, 0))
      expect(tick(at(8, 55))).to be_nil
      run = tick(at(9, 0))
      expect(run.details).to include("trigger" => "idle", "yields" => true)

      during_step << lambda {
        travel_to(at(9, 30))
        tool_call
        expect(tick).to be_nil # asks the run to stop: someone came back
      }
      run_job(run)
      expect(outcomes(run)).to eq([ "done", nil ])
      expect(run).to have_attributes(status: "paused", message: "Paused for activity at: Synth beta")
      expect(run.details["paused_for"]).to eq("activity")

      [ at(9, 45), at(10, 0) ].each { |time| tool_call(time) }
      expect(ticks(at(9, 35), at(10, 55))).to all(be_nil)

      expect(tick(at(11, 0))).to eq(run)
      expect(run.reload).to have_attributes(status: "running", started_at: at(9, 0))
      expect(run.details).to include("index" => 1, "yields" => true, "paused_for" => nil)
      expect(runs.count).to eq(2) # yesterday's and this one: no new run

      run_job(run)
      expect(calls).to eq(%i[activity beta])
      expect(run.reload.status).to eq("completed")
    end

    it "a run first started at 13:00, paused at 13:40 and resumed at 15:00 leaves the next new start at 19:00" do
      tool_call(at(12, 0))
      expect(tick(at(12, 55))).to be_nil
      run = tick(at(13, 0))
      during_step << lambda {
        travel_to(at(13, 40))
        tool_call
        tick
      }
      run_job(run)
      expect(run.reload.status).to eq("paused")

      tool_call(at(14, 0))
      expect(ticks(at(13, 45), at(14, 55))).to all(be_nil)
      expect(tick(at(15, 0))).to eq(run)
      run_job(run)
      expect(run.reload).to have_attributes(status: "completed", finished_at: at(15, 0))

      expect(ticks(at(15, 5), at(18, 55))).to all(be_nil)
      fresh = tick(at(19, 0))
      expect(fresh).to be_a(OperationProgress)
      expect(fresh).not_to eq(run)
      expect(fresh.started_at).to eq(at(19, 0))
    end

    it "the 24-hour fallback run stops between steps when a tool call arrives, and resumes after 15 idle minutes" do
      runs.delete_all
      finished_run(started: at(9, 0) - 2.days, finished: at(10, 0) - 2.days) # nothing finished for 24 hours
      tool_call(at(10, 0))

      expect(tick(at(10, 10))).to be_nil
      run = tick(at(10, 15))
      expect(run.details).to include("trigger" => "idle", "yields" => true)

      during_step << lambda {
        travel_to(at(10, 20))
        tool_call
        tick
      }
      run_job(run)

      expect(calls).to eq(%i[activity])
      expect(outcomes(run)).to eq([ "done", nil ])
      expect(run).to have_attributes(status: "paused", message: "Paused for activity at: Synth beta")

      expect(tick(at(10, 30))).to be_nil
      expect(tick(at(10, 35))).to eq(run)
      run_job(run)
      expect(calls).to eq(%i[activity beta])
      expect(run.reload.status).to eq("completed")
    end

    it "a run the operator paused is never resumed by itself, and blocks new starts" do
      tool_call(at(8, 0))
      run = tick(at(9, 0))
      expect(ScheduledRunJob.stop!(run, live: false)).to eq(:paused) # the operator's Pause now

      tool_call(at(10, 0))
      (1..30).each { |hours| expect(tick(at(10, 0) + hours.hours)).to be_nil } # idle hours, then the fallback

      expect(run.reload).to have_attributes(status: "paused", message: "Stopped at: Synth activity")
      expect(run.details["paused_for"]).to be_nil
      expect(runs.count).to eq(2)
    end
  end

  describe "starting a run" do
    it "starts after an idle hour, counted from the latest activity or the supervisor's start, whichever is later" do
      tool_call(at(6, 30)) # before the boot at 07:00

      expect(tick(at(7, 55))).to be_nil
      expect(tick(at(8, 0))).to be_a(OperationProgress)
      expect(current_run.details["trigger"]).to eq("idle")
      expect(ScheduledRunJob).to have_been_enqueued.with(current_run.operation_id, current_run.details["token"])
    end

    it "counts operator-UI and REST stamps as activity" do
      tool_call(at(6, 30))
      ActivityMark.stamp!("ui", at: at(7, 30))
      ActivityMark.stamp!("api", at: at(7, 40))

      expect(tick(at(8, 35))).to be_nil
      expect(tick(at(8, 40))).to be_a(OperationProgress)
    ensure
      ActivityMark.reset_stamps!
    end

    it "starts one run per idle period: a new one needs new activity, then an idle hour" do
      tool_call(at(7, 10))
      first = tick(at(8, 10))
      first.complete!

      expect(ticks(at(14, 15), at(20, 0))).to all(be_nil) # idle all along, gap passed: no new activity
      tool_call(at(20, 5))
      expect(tick(at(21, 0))).to be_nil
      expect(tick(at(21, 5))).to be_a(OperationProgress)
    end

    it "waits the minimum gap from the last start, a setting" do
      AppSettings.scheduled_run_min_gap_hours = 3
      tool_call(at(7, 10))
      tick(at(8, 10)).complete!
      tool_call(at(9, 0))

      expect(tick(at(11, 5))).to be_nil
      expect(tick(at(11, 10))).to be_a(OperationProgress)
    end

    it "waits the idle minutes of the setting" do
      AppSettings.scheduled_run_idle_minutes = 30
      tool_call(at(7, 10))

      expect(tick(at(7, 35))).to be_nil
      expect(tick(at(7, 40))).to be_a(OperationProgress)
    end

    it "counts only the scheduled run's starts toward the gap, not an operator's compaction run (answer 24)" do
      tool_call(at(7, 10))
      CompactionRun.create!(status: "completed", started_at: at(7, 30), finished_at: at(7, 40))

      expect(tick(at(8, 10))).to be_a(OperationProgress)
    end

    it "logs one info line naming the reasons when it starts a run, and none when it skips" do
      tool_call(at(7, 10))
      allow(Rails.logger).to receive(:info)

      tick(at(8, 5))
      expect(Rails.logger).not_to have_received(:info).with(/\[ScheduledRunCatchUp\]/)
      tick(at(8, 10))
      expect(Rails.logger).to have_received(:info).with(/\[ScheduledRunCatchUp\] started .*idle 60 min \(>= 60\).*last start/).once
    end
  end

  describe "a running run" do
    before { allow(ScheduledRunJob).to receive(:live_job?).and_return(true) }

    it "lets a run it didn't start finish, whatever the activity" do
      run = ScheduledRunJob.start! # the operator's button
      tool_call(at(7, 30))

      expect(tick(at(7, 30))).to be_nil
      expect(ScheduledRunJob.state(run.reload)).to eq(:running)
    end

    it "lets a run paused for activity that the operator resumed finish" do
      tool_call(at(7, 10))
      run = tick(at(8, 10))
      tool_call(at(8, 20))
      tick(at(8, 20))
      ScheduledRunJob.pause!(run, token: run.reload.details["token"]) # the job pauses between steps
      expect(ScheduledRunJob.resume!(run)).to be(true) # the operator's Resume

      tool_call(at(8, 30))
      expect(tick(at(8, 30))).to be_nil
      expect(ScheduledRunJob.state(run.reload)).to eq(:running)
      expect(run.details["yields"]).to be(false)
    end

    it "leaves a stopping run with a live job alone" do
      tool_call(at(7, 10))
      run = tick(at(8, 10))
      tool_call(at(8, 20))
      tick(at(8, 20))

      expect(ScheduledRunJob.state(run.reload)).to eq(:stopping)
      expect(tick(at(9, 30))).to be_nil
      expect(ScheduledRunJob.state(run.reload)).to eq(:stopping)
    end
  end

  describe "a run cut off by a power cut or a shutdown (running, no job left for it)" do
    before { allow(ScheduledRunJob).to receive(:live_job?).and_return(false) }

    def interrupted(trigger: "manual", stop_requested: false)
      row = ScheduledRunJob.start!(trigger: trigger)
      row.update!(details: row.details.merge("index" => 1, "stop_requested" => stop_requested))
      row
    end

    it "resumes a run it didn't start at once, at its stored step, with one info line" do
      row = interrupted
      old_token = row.details["token"]
      tool_call(at(7, 25))
      allow(Rails.logger).to receive(:info)

      expect { expect(tick(at(7, 30))).to eq(row) }.to have_enqueued_job(ScheduledRunJob).with(row.operation_id, anything)

      row.reload
      expect(row).to have_attributes(status: "running")
      expect(row.details).to include("index" => 1, "stop_requested" => false, "yields" => false)
      expect(row.details["token"]).not_to eq(old_token)
      expect(Rails.logger).to have_received(:info).with(/\[ScheduledRunCatchUp\] resumed an interrupted run at step 2 of 2/).once
    end

    it "pauses a run it started for activity, and resumes it the way it started, after the next idle period" do
      row = interrupted(trigger: "idle")
      tool_call(at(7, 25))

      expect(tick(at(7, 30))).to be_nil
      expect(row.reload).to have_attributes(status: "paused", message: "Paused for activity at: Synth beta")

      expect(tick(at(8, 20))).to be_nil
      expect(tick(at(8, 25))).to eq(row)
      expect(row.reload.details).to include("index" => 1, "yields" => true)
    end

    it "only finishes the stop of one the operator was stopping" do
      row = interrupted(stop_requested: true)

      expect { expect(tick(at(7, 30))).to be_nil }.not_to have_enqueued_job(ScheduledRunJob)
      expect(row.reload.status).to eq("paused")
      expect(tick(at(12, 0))).to be_nil
      expect(row.reload.status).to eq("paused")
    end

    it "finishes the stop of one stopping for activity, and resumes it after the next idle period" do
      row = interrupted(trigger: "idle")
      tool_call(at(7, 25))
      ScheduledRunJob.stop!(row, live: true, for_activity: true)

      expect(tick(at(7, 30))).to be_nil
      expect(row.reload).to have_attributes(status: "paused")
      expect(tick(at(8, 25))).to eq(row)
    end

    it "waits for the boot grace period" do
      row = interrupted

      expect { expect(tick(at(7, 15))).to be_nil }.not_to have_enqueued_job(ScheduledRunJob)
      expect(row.reload.status).to eq("running")
    end

    it "is left alone when the setting is off" do
      row = interrupted
      AppSettings.scheduled_run_catch_up_enabled = false

      expect(tick(at(9, 0))).to be_nil
      expect(row.reload.status).to eq("running")
    end
  end

  # Graphy #238: a suspended host keeps its supervisor, whose start is from before the sleep; a tick more
  # than WAKE_AFTER after the previous one is a wake, which counts as a boot and is never activity.
  describe "a wake from sleep" do
    before do
      SolidQueue::Process.delete_all
      runs.delete_all
      travel_to(at(9, 0) - 1.day)
      supervisor(age: 0.minutes) # up since yesterday 09:00
      finished_run(started: at(10, 0) - 1.day, finished: at(11, 0) - 1.day) # no 24-hour fallback before 11:00 today
      tool_call(at(18, 0) - 1.day)
      expect(ticks(at(18, 0) - 1.day, at(18, 30) - 1.day)).to all(be_nil) # then the host sleeps: no tick until 08:00
    end

    it "starts nothing at the first tick after it, then a run once the idle minutes have passed since it" do
      expect(tick(at(8, 2), gap: nil)).to be_nil
      expect(ActivityMark.starter_mark("wake")).to eq(at(8, 2))
      expect(ActivityMark.latest_activity_at).to eq(at(18, 0) - 1.day) # the wake isn't activity

      expect(ticks(at(8, 7), at(8, 57))).to all(be_nil)
      run = tick(at(9, 2))
      expect(run).to be_a(OperationProgress)
      expect(run.details["trigger"]).to eq("idle")
    end

    it "waits the boot grace after it, as after a boot" do
      allow(ScheduledRunJob).to receive(:live_job?).and_return(false)
      row = ScheduledRunJob.start! # the operator's run at 18:30, cut off by the sleep

      expect(tick(at(8, 2), gap: nil)).to be_nil
      expect(tick(at(8, 17))).to be_nil
      expect(row.reload.status).to eq("running")
      expect(tick(at(8, 22))).to eq(row) # resumed once awake 20 minutes
    end

    it "is no activity: a run started since the last call keeps a new one from starting after it" do
      finished_run(started: at(18, 20) - 1.day, finished: at(18, 25) - 1.day)

      expect(tick(at(8, 2), gap: nil)).to be_nil
      expect(ticks(at(8, 7), at(10, 57))).to all(be_nil)
    end

    it "is no activity for a yielding run either: the run the host slept in goes on" do
      allow(ScheduledRunJob).to receive(:live_job?).and_return(true)
      run = tick(at(19, 0) - 1.day)
      expect(run.details["yields"]).to be(true)

      expect(tick(at(8, 2), gap: nil)).to be_nil
      expect(ticks(at(8, 7), at(9, 2))).to all(be_nil)
      expect(ScheduledRunJob.state(run.reload)).to eq(:running)
    end

    it "is never the 5-minute cadence, and needs more than 15 minutes between two ticks' enqueue times" do
      allow(ScheduledRunJob).to receive(:live_job?).and_return(true)
      expect((1..5).map { |n| tick(at(18, 30) - 1.day + (n * 5).minutes, gap: nil) }).to all(be_nil) # 18:35 to 18:55
      expect(tick(at(19, 0) - 1.day, gap: nil)).to be_a(OperationProgress) # an idle hour since the 18:00 call
      expect(tick(at(19, 14) - 1.day, gap: nil)).to be_nil # enqueued 14 minutes after the one before
      expect(ActivityMark.starter_mark("wake")).to be_nil

      tick(at(19, 30) - 1.day, gap: nil) # 16 minutes: a wake
      expect(ActivityMark.starter_mark("wake")).to eq(at(19, 30) - 1.day)
    end

    # Graphy #238, round 2: busy workers perform a tick late, but the scheduler enqueued it on time.
    it "is not a tick that busy workers held back: the gap is between enqueue times, and the run yields at once" do
      allow(ScheduledRunJob).to receive(:live_job?).and_return(true)
      run = tick(at(19, 0) - 1.day)
      tool_call(at(19, 5) - 1.day)

      queued_tick(at(19, 5) - 1.day, at(19, 16) - 1.day) # enqueued 5 minutes after the 19:00 tick, performed 11 later

      expect(ActivityMark.starter_mark("starter")).to eq(at(19, 5) - 1.day)
      expect(ActivityMark.starter_mark("wake")).to be_nil
      expect(ScheduledRunJob.state(run.reload)).to eq(:stopping)
      expect(run.details["paused_for"]).to eq("activity")
    end

    it "keeps a going run yielding on the first tick after activity, even within its boot grace" do
      allow(ScheduledRunJob).to receive(:live_job?).and_return(true)
      run = ScheduledRunJob.start!(trigger: "idle") # yesterday 18:30, going when the host fell asleep

      queued_tick(at(8, 2), at(8, 2)) # the wake: no tick enqueued since 18:30
      expect(ActivityMark.starter_mark("wake")).to eq(at(8, 2))
      expect(ScheduledRunJob.state(run.reload)).to eq(:running) # no activity since it started

      tool_call(at(8, 4))
      queued_tick(at(8, 7), at(8, 7)) # awake 5 minutes, within the 20-minute grace
      expect(ScheduledRunJob.state(run.reload)).to eq(:stopping)
      expect(run.details["paused_for"]).to eq("activity")
    end

    it "reads the enqueue time as a Time or an ISO 8601 string, and takes now for a tick performed directly" do
      travel_to(at(8, 10))
      described_class.new.tap { |job| job.enqueued_at = at(8, 2).utc.iso8601(9) }.perform_now
      expect(ActivityMark.starter_mark("starter")).to eq(at(8, 2))
      expect(ActivityMark.starter_mark("wake")).to eq(at(8, 2))

      travel_to(at(8, 30))
      described_class.perform_now # no enqueued_at
      expect(ActivityMark.starter_mark("starter")).to eq(at(8, 30))
      expect(ActivityMark.starter_mark("wake")).to eq(at(8, 30)) # 28 minutes after the 08:02 tick
    end
  end

  describe "the conditions before anything" do
    it "does nothing when the setting is off" do
      AppSettings.scheduled_run_catch_up_enabled = false
      tool_call(at(7, 0))
      allow(Rails.logger).to receive(:info)

      expect { tick(at(12, 0)) }.not_to have_enqueued_job(ScheduledRunJob)
      expect(runs.count).to eq(1)
      expect(Rails.logger).not_to have_received(:info).with(/\[ScheduledRunCatchUp\]/)
    end

    it "is on by default, with an idle hour and a 6-hour gap" do
      expect(AppSettings.scheduled_run_catch_up_enabled?).to be(true)
      expect(AppSettings.scheduled_run_number(:scheduled_run_idle_minutes)).to eq(60)
      expect(AppSettings.scheduled_run_number(:scheduled_run_min_gap_hours)).to eq(6)
    end

    it "uses the oldest live supervisor, ignoring one that stopped beating, and needs one" do
      tool_call(at(5, 0))
      travel_to(at(9, 0))
      SolidQueue::Process.delete_all
      supervisor(age: 3.days, heartbeat: 1.hour.ago) # a dead one from before the last boot
      supervisor(age: 5.minutes)

      expect(described_class.perform_now).to be_nil

      SolidQueue::Process.delete_all
      expect(described_class.perform_now).to be_nil
      expect(runs.count).to eq(1)
    end
  end

  it "recurs every 5 minutes in production only" do
    schedule = YAML.safe_load_file(Rails.root.join("config/recurring.yml"), aliases: true)

    entry = schedule.fetch("production").values.find { |config| config["class"] == "ScheduledRunCatchUpJob" }
    expect(entry["schedule"]).to eq("every 5 minutes")
    expect(schedule.fetch("development").values.map { |config| config["class"] }).not_to include("ScheduledRunCatchUpJob")
  end
end
