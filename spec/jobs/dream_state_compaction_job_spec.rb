# frozen_string_literal: true

require "rails_helper"

RSpec.describe DreamStateCompactionJob, type: :job do
  include ActiveJob::TestHelper

  after { CompactionRun.delete_all }

  let!(:project) { MemoryEntity.create!(name: "JobProject", entity_type: "Project") }

  describe "job queueing" do
    it "queues on the default queue" do
      expect {
        described_class.perform_later
      }.to have_enqueued_job(described_class).on_queue("default")
    end
  end

  describe "#perform" do
    it "skips when dream-state compactor is disabled" do
      AppSettings.enable_dream_state_compactor = false

      expect(CompactionRunner).not_to receive(:acquire_run!)
      described_class.new.perform
    end

    it "acquires a run when no run_id is provided" do
      expect(CompactionRunner).to receive(:acquire_run!).and_call_original

      described_class.new.perform
    end

    it "re-enqueues itself while work remains" do
      stub_const("DreamStateCompactionJob::SLICE_SECONDS", 0)
      run = CompactionRun.create!(
        status: "running",
        phase: "tree_walk",
        stats: {},
        started_at: Time.current
      )

      allow_any_instance_of(DreamStateCompactor).to receive(:process_batch!).and_return(:continued)

      expect {
        described_class.new.perform(run.id)
      }.to have_enqueued_job(described_class).with(run.id)
    end

    it "does not re-enqueue when paused" do
      run = CompactionRun.create!(
        status: "running",
        phase: "tree_walk",
        stats: {},
        started_at: Time.current
      )

      allow_any_instance_of(DreamStateCompactor).to receive(:process_batch!).and_return(:paused)

      expect {
        described_class.new.perform(run.id)
      }.not_to have_enqueued_job(described_class)
    end

    it "marks failed runs on unexpected errors" do
      run = CompactionRun.create!(
        status: "running",
        phase: "orphans",
        stats: {},
        started_at: Time.current
      )

      allow_any_instance_of(DreamStateCompactor).to receive(:process_batch!).and_raise(StandardError, "boom")

      expect {
        described_class.new.perform(run.id)
      }.to raise_error(StandardError, "boom")

      expect(run.reload.status).to eq("failed")
      expect(run.stats["error"]).to eq("boom")
    end

    it "runs a pre-flight integrity sweep for a brand-new run" do
      CompactionRun.create!(
        status: "running",
        phase: "tree_walk",
        stats: {},
        started_at: Time.current
      )

      allow_any_instance_of(DreamStateCompactor).to receive(:process_batch!).and_return(:completed)
      expect(GraphIntegrityService).to receive(:call)

      described_class.new.perform
    end

    it "skips the pre-flight sweep when resuming a run" do
      CompactionRun.create!(
        status: "running",
        phase: "tree_walk",
        cursor_entity_id: project.id,
        stats: { "entities_processed" => 5 },
        started_at: Time.current
      )

      allow_any_instance_of(DreamStateCompactor).to receive(:process_batch!).and_return(:completed)
      expect(GraphIntegrityService).not_to receive(:call)

      described_class.new.perform
    end

    it "logs and continues when the pre-flight sweep raises" do
      CompactionRun.create!(
        status: "running",
        phase: "tree_walk",
        stats: {},
        started_at: Time.current
      )

      allow_any_instance_of(DreamStateCompactor).to receive(:process_batch!).and_return(:completed)
      allow(GraphIntegrityService).to receive(:call).and_raise(StandardError, "sweep failed")

      expect(Rails.logger).to receive(:error).with(/Pre-flight integrity sweep failed/)

      described_class.new.perform
    end
  end

  # PR 2 of the part_of membership plan: run.with_lock opens a transaction around the batch, so a
  # batch that can merge takes the membership lock before it.
  describe "membership lock" do
    let(:run) do
      CompactionRun.create!(status: "running", phase: "tree_walk", cursor_entity_id: project.id,
                            stats: { "integrity_sweep_done" => true }, started_at: Time.current)
    end

    before { AppSettings.enable_dream_state_compactor = true }

    it "auto-merges with the lock taken before run.with_lock's transaction", :with_test_embeddings do
      pair = [ fs_member!(project, "SynthWidget", "Task"), fs_member!(project, "SynthWidgetTwin", "Task") ]
      pair.each do |entity|
        MemoryObservation.create!(memory_entity: entity, content: "SynthWidget batches gadget frames before the nightly export run.")
        assign_test_embedding!(entity, 1.0, 0.0)
      end

      expect(open_transactions_at_get_lock { described_class.new.perform(run.id) }).to eq(0)

      expect(MemoryEntity.where(id: pair.map(&:id)).count).to eq(1)
      expect(run.reload.stats["merges_auto"]).to eq(1)
      expect(membership_lock_free?).to be(true)
    end

    it "runs again, without locking inside the transaction, when the run moved into a membership phase after the lock was chosen" do
      stub_const("DreamStateCompactionJob::SLICE_SECONDS", 0) # the race's last batch of a slice
      run.update!(phase: "relationship_discovery", cursor_entity_id: nil)
      fs_member!(project, "SynthWidget", "Task")
      advanced = false
      # Another slice advances the run between this slice's phase read and its row lock.
      allow_any_instance_of(CompactionRun).to receive(:with_lock).and_wrap_original do |original, *args, &block|
        CompactionRun.where(id: run.id).update_all(phase: "orphans") unless advanced
        advanced = true
        original.call(*args, &block)
      end

      locks = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        locks << payload[:sql] if payload[:sql].to_s.include?("GET_LOCK")
      end
      expect { described_class.new.perform(run.id) }.to have_enqueued_job(described_class).with(run.id)
      ActiveSupport::Notifications.unsubscribe(subscriber)

      expect(locks).to be_empty # the batch didn't run in this slice, so no lock inside its transaction
      expect(run.reload.phase).to eq("orphans")
      expect(run.stats["entities_processed"].to_i).to eq(0)
      expect(membership_lock_free?).to be(true)
    end

    it "runs the batch later, without failing the run, while the lock stays busy" do
      fs_member!(project, "SynthWidget", "Task") # the batch's entity, left unprocessed
      stub_const("ProjectMembership::LOCK_TIMEOUT_SECONDS", 0)
      conn = ActiveRecord::Base.connection
      holder = stub_const("DreamStateLockHolder", Class.new(ActiveRecord::Base) { self.abstract_class = true })
      holder.establish_connection(ActiveRecord::Base.connection_db_config)
      holder.connection.select_value("SELECT GET_LOCK(#{conn.quote(ProjectMembership.lock_name(conn))}, 5)")

      expect { described_class.new.perform(run.id) }.to have_enqueued_job(described_class).with(run.id)

      expect(run.reload.status).to eq("running")
      expect(run.stats["entities_processed"].to_i).to eq(0)
    ensure
      holder&.connection&.select_value("SELECT RELEASE_LOCK(#{conn.quote(ProjectMembership.lock_name(conn))})")
      holder&.connection_pool&.disconnect!
    end
  end

  # R3-0: a job runs batches for up to SLICE_SECONDS, each batch under its own locks, then enqueues
  # one follow-up while work remains. A ticking clock (one second a read) makes SLICE_SECONDS n
  # allow n batches; the clock is read once at the start and after each batch, between the locks.
  describe ".slice_seconds" do
    # DREAM_STATE_SLICE_SECONDS reaches the app blank when docker-compose passes an unset one, or as a typo:
    # neither may switch slicing off (0) (Graphy, #230).
    {
      nil => 2, "" => 2, "abc" => 2, "2.5" => 2,
      "0" => 0, "5" => 5, "010" => 10, "-5" => 0, "45" => 30
    }.each do |value, seconds|
      it "reads #{value.inspect} as #{seconds}" do
        expect(described_class.slice_seconds(value)).to eq(seconds)
      end
    end
  end

  describe "time slices" do
    include ActiveSupport::Testing::TimeHelpers

    let(:entities) { Array.new(5) { |i| fs_member!(project, "SynthSliceTask#{i + 1}", "Task") } }
    let(:job) { described_class.new }

    before { AppSettings.enable_dream_state_compactor = true }

    # A run with its OperationProgress (CompactionRunner), past the preflight sweep, at +phase+.
    def slice_run(phase)
      run = CompactionRunner.acquire_run!
      run.update!(phase: phase, cursor_entity_id: nil)
      run.merge_stats!("integrity_sweep_done" => true)
      run
    end

    # @param on_read [Proc, nil] called with the read's number (2 is right after the first batch)
    def ticking_clock(on_read: nil)
      reads = 0
      lambda do
        reads += 1
        on_read&.call(reads)
        reads
      end
    end

    def compaction_jobs = enqueued_jobs.select { |enqueued| enqueued["job_class"] == described_class.name }

    it "processes several entities in one job, then enqueues one follow-up" do
      stub_const("DreamStateCompactionJob::SLICE_SECONDS", 3)
      entities
      run = slice_run("relationship_discovery")
      job.clock = ticking_clock

      expect { job.perform(run.id) }.to have_enqueued_job(described_class).with(run.id).exactly(:once)

      expect(run.reload.stats["entities_processed"]).to eq(3)
      expect(run.cursor_entity_id).to eq(entities[2].id)
      expect(run.operation_progress.reload.current_count).to eq(3) # one progress broadcast per entity
    end

    it "enqueues nothing when the run completes within the slice" do
      stub_const("DreamStateCompactionJob::SLICE_SECONDS", 30)
      entities
      run = slice_run("relationship_discovery")

      expect { job.perform(run.id) }.not_to have_enqueued_job(described_class)

      expect(run.reload.status).to eq("completed")
      expect(run.stats["entities_processed"]).to eq(entities.size)
    end

    it "runs one batch per job with a slice of 0, as before R3-0" do
      stub_const("DreamStateCompactionJob::SLICE_SECONDS", 0)
      entities
      run = slice_run("relationship_discovery")
      clear_enqueued_jobs

      described_class.perform_later(run.id)
      processed = []
      while (enqueued = compaction_jobs.first)
        enqueued_jobs.delete(enqueued)
        before = run.reload.stats["entities_processed"].to_i
        ActiveJob::Base.execute(enqueued)
        processed << (run.reload.stats["entities_processed"].to_i - before)
      end

      expect(processed).to eq([ 1 ] * entities.size) # one job per entity, the last one completing the run
      expect(run.status).to eq("completed")
    end

    it "holds no transaction and no membership lock between batches" do
      stub_const("DreamStateCompactionJob::SLICE_SECONDS", 4)
      entities
      run = slice_run("tree_walk")
      baseline = ActiveRecord::Base.connection.open_transactions
      between = []
      job.clock = ticking_clock(on_read: lambda { |_read|
        between << [ ActiveRecord::Base.connection.open_transactions - baseline, membership_lock_free? ]
      })

      job.perform(run.id)

      expect(between.size).to eq(5) # the start, then after each of the 4 batches
      expect(between.uniq).to eq([ [ 0, true ] ])
      expect(run.reload.stats["entities_processed"]).to eq(4)
    end

    it "stops after the current entity when a pause is requested mid-slice, and enqueues nothing" do
      stub_const("DreamStateCompactionJob::SLICE_SECONDS", 30)
      entities
      run = slice_run("relationship_discovery")
      visited = 0
      allow_any_instance_of(DreamStateCompactor).to receive(:process_entity_for_phase).and_wrap_original do |original, *args|
        visited += 1
        CompactionRun.where(id: run.id).update_all(pause_requested: true) if visited == 2 # lands during entity 2
        original.call(*args)
      end

      expect { job.perform(run.id) }.not_to have_enqueued_job(described_class)

      expect(run.reload.status).to eq("paused")
      expect(run.stats["entities_processed"]).to eq(2)
      expect(run.cursor_entity_id).to eq(entities[1].id)
    end

    it "takes the membership lock, before the batch's transaction, once the run enters a membership phase mid-slice" do
      stub_const("DreamStateCompactionJob::SLICE_SECONDS", 30)
      orphan = MemoryEntity.create!(name: "SynthSliceOrphan", entity_type: "Task")
      run = slice_run("dependency_edges")
      locked_phases = []
      # The job's own lock calls, one per batch (the compactor's per-entity ones re-enter the lock).
      allow(DreamStateCompactor).to receive(:with_membership_lock).and_wrap_original do |original, phase, &block|
        locked_phases << phase if DreamStateCompactor.membership_phase?(phase) && !ProjectMembership.membership_lock_held?
        original.call(phase, &block)
      end

      outside = nil
      expect { outside = open_transactions_at_get_lock { job.perform(run.id) } }.not_to have_enqueued_job(described_class)

      expect(outside).to eq(0) # the first GET_LOCK, in orphans, came before the batch's transaction
      expect(locked_phases).to eq(%w[orphans tree_walk tree_walk]) # the orphan; the project, then the orphan
      expect(run.reload.status).to eq("completed")
      expect(run.stats["entities_processed"]).to eq(4) # orphans 1, tree_walk 2, relationship_discovery 1
      expect(MemoryEntity.exists?(orphan.id)).to be(true)
      expect(membership_lock_free?).to be(true)
    end

    it "re-enqueues the run after LOCK_RETRY_WAIT when the membership lock stays busy mid-slice" do
      stub_const("DreamStateCompactionJob::SLICE_SECONDS", 30)
      stub_const("ProjectMembership::LOCK_TIMEOUT_SECONDS", 0)
      orphans = Array.new(3) { |i| MemoryEntity.create!(name: "SynthSliceOrphan#{i + 1}", entity_type: "Task") }
      run = slice_run("orphans")
      conn = ActiveRecord::Base.connection
      lock = conn.quote(ProjectMembership.lock_name(conn))
      holder = stub_const("DreamStateSliceLockHolder", Class.new(ActiveRecord::Base) { self.abstract_class = true })
      holder.establish_connection(ActiveRecord::Base.connection_db_config)
      taken = nil
      # Another session takes the lock right after the first batch (at once: the batch released it).
      job.clock = ticking_clock(on_read: ->(read) { taken = holder.connection.select_value("SELECT GET_LOCK(#{lock}, 0)") if read == 2 })

      freeze_time do
        expect { job.perform(run.id) }.to have_enqueued_job(described_class).with(run.id).at(described_class::LOCK_RETRY_WAIT.from_now).exactly(:once)
      end

      expect(taken).to eq(1)
      expect(run.reload.status).to eq("running")
      expect(run.stats["entities_processed"]).to eq(1)
      expect(run.cursor_entity_id).to eq(orphans.first.id) # the orphans phase walks ids in order
    ensure
      holder&.connection&.select_value("SELECT RELEASE_LOCK(#{lock})") if lock
      holder&.connection_pool&.disconnect!
    end

    it "enqueues the review policies once when the run completes within the slice" do
      stub_const("DreamStateCompactionJob::SLICE_SECONDS", 30)
      entities
      run = slice_run("relationship_discovery")
      CompactionReviewService.seed_report(report_type: "compaction_review", source: "compaction_run", source_ref: run.id,
                                          items: [ { id: SecureRandom.uuid, kind: "entity_error", entity_id: entities.first.id,
                                                     phase: "relationship_discovery", error_class: "RuntimeError",
                                                     error_message: "SynthSlice failure" } ])

      expect { job.perform(run.id) }.to have_enqueued_job(ReviewPolicyJob).with(trigger: "compaction").exactly(:once)

      expect(run.reload.status).to eq("completed")
      expect(compaction_jobs).to be_empty
    end

    it "marks the run failed, keeping the batches before, when a batch raises mid-slice" do
      stub_const("DreamStateCompactionJob::SLICE_SECONDS", 30)
      entities
      run = slice_run("relationship_discovery")
      batches = 0
      allow_any_instance_of(DreamStateCompactor).to receive(:process_batch!).and_wrap_original do |original|
        batches += 1
        raise StandardError, "SynthSlice boom" if batches == 3

        original.call
      end

      expect { job.perform(run.id) }.to raise_error(StandardError, "SynthSlice boom")

      expect(run.reload.status).to eq("failed")
      expect(run.stats["error"]).to eq("SynthSlice boom")
      expect(run.stats["entities_processed"]).to eq(2)
      expect(run.operation_progress.reload.status).to eq("failed")
      expect(compaction_jobs).to be_empty
    end
  end
end
