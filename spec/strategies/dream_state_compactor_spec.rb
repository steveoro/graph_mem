# frozen_string_literal: true

require "rails_helper"

RSpec.describe DreamStateCompactor, type: :model do
  let(:run) do
    CompactionRun.create!(
      status: "running",
      phase: "tree_walk",
      stats: {
        "entities_processed" => 0,
        "observations_deduped" => 0
      },
      started_at: Time.current
    )
  end

  let!(:project) { MemoryEntity.create!(name: "CompactProject", entity_type: "Project") }

  describe "observation deduplication" do
    it "removes byte-identical duplicate observations" do
      MemoryObservation.create!(memory_entity: project, content: "same note")
      MemoryObservation.create!(memory_entity: project, content: "same note")
      MemoryObservation.create!(memory_entity: project, content: "unique note")

      compactor = described_class.new(run: run)
      compactor.send(:dedupe_observations_for_entity, project.id)

      expect(project.memory_observations.pluck(:content)).to match_array([ "same note", "unique note" ])
      expect(run.reload.stats["observations_deduped"]).to eq(1)
    end
  end

  describe "pause handling" do
    it "pauses when pause_requested is set mid-batch" do
      MemoryEntity.create!(name: "CompactOther", entity_type: "Project")
      run.update!(phase: "tree_walk", cursor_entity_id: nil)

      allow_any_instance_of(described_class).to receive(:process_entity_for_phase) do
        run.update!(pause_requested: true)
      end

      result = described_class.new(run: run).process_batch!

      expect(result).to eq(:paused)
      expect(run.reload).to be_paused
    end
  end

  describe "orphan auto-parenting" do
    it "parents orphans with a high-confidence project token match" do
      match_project = MemoryEntity.create!(name: "TraverseProject", entity_type: "Project")
      orphan = MemoryEntity.create!(name: "TraverseProject_orphan", entity_type: "Task")
      orphan_run = CompactionRun.create!(
        status: "running",
        phase: "orphans",
        stats: {},
        started_at: Time.current
      )

      described_class.new(run: orphan_run).send(:process_orphan, orphan.id)

      relation = MemoryRelation.find_by(from_entity: orphan, to_entity: match_project, relation_type: "part_of")
      expect(relation).to be_present
      expect(orphan_run.reload.stats["orphans_parented"]).to eq(1)
    end

    it "leaves an orphan with no suggestion alone: no review row, no queued stat" do
      MemoryEntity.create!(name: "Swiftshop v2", entity_type: "Project")
      orphan = MemoryEntity.create!(name: "Make Sure The Scratch Folder Exists Before Writing", entity_type: "Task",
                                    description: "Create it if missing")
      orphan_run = CompactionRun.create!(status: "running", phase: "orphans", stats: {}, started_at: Time.current)
      compactor = described_class.new(run: orphan_run)

      compactor.send(:process_orphan, orphan.id)

      expect(compactor.instance_variable_get(:@review_items)).to be_empty
      expect(orphan_run.reload.stats["orphans_queued"].to_i).to eq(0)
      expect(MemoryRelation.where(from_entity: orphan)).to be_empty
    end
  end

  describe "phase completion" do
    it "marks the run completed after the final phase batch" do
      run.update!(phase: "relationship_discovery", cursor_entity_id: project.id)

      result = described_class.new(run: run).process_batch!

      expect(result).to eq(:completed)
      expect(run.reload.status).to eq("completed")
    end
  end

  describe "relationship discovery" do
    let(:discovery) { instance_double(RelationshipDiscoveryStrategy) }

    it "queues relationship proposals and flushes them to compaction_review" do
      issue = MemoryEntity.create!(name: "DiscoveryIssue", entity_type: "Issue")
      MemoryObservation.create!(memory_entity: issue, content: "Blocks DiscoveryProject login flow")
      solution = MemoryEntity.create!(name: "DiscoverySolution", entity_type: "PossibleSolution")
      MemoryObservation.create!(memory_entity: solution, content: "Fixes DiscoveryProject login flow")

      discovery_run = CompactionRun.create!(
        status: "running",
        phase: "relationship_discovery",
        stats: {},
        started_at: Time.current
      )

      allow(discovery).to receive(:proposals_for_entity).and_return(
        [ {
          kind: "relationship_proposal",
          from_entity_id: solution.id,
          to_entity_id: issue.id,
          relation_type: "solves",
          confidence_band: "high",
          score: 11,
          supporting_observation_ids: [ 1, 2 ],
          explanation: "test"
        } ]
      )

      compactor = described_class.new(run: discovery_run, relationship_discovery: discovery)
      compactor.send(:process_relationship_discovery, solution.id)
      compactor.send(:flush_review_queue!)

      expect(discovery).to have_received(:proposals_for_entity).with(
        solution.id,
        scope_entity_ids: [ solution.id ]
      )
      expect(discovery_run.reload.stats["relationships_queued"]).to eq(1)
      report = MaintenanceReport.by_type("compaction_review").recent.first
      row = report.maintenance_report_rows.first
      expect(row).to be_present
      expect(row.kind).to eq("relationship_proposal")
      expect(row.payload["from_entity_id"]).to eq(solution.id)
    end
  end

  describe "queued stats" do
    it "count the rows actually seeded, not the candidates: the per-run cap and dedupe come off the stat" do
      stub_const("ReviewRowClassifier::RUN_CAPS", ReviewRowClassifier::RUN_CAPS.merge("relationship_proposal" => 2))
      source = MemoryEntity.create!(name: "StatsSource", entity_type: "Component")
      targets = Array.new(4) { |i| MemoryEntity.create!(name: "StatsTarget #{i}", entity_type: "Component") }
      proposals = targets.map do |target|
        { id: SecureRandom.uuid, kind: "relationship_proposal", from_entity_id: source.id, to_entity_id: target.id,
          relation_type: "depends_on", confidence_band: "high", score: 12, explanation: "test" }
      end
      stats_run = CompactionRun.create!(status: "running", phase: "relationship_discovery", stats: {}, started_at: Time.current)
      discovery = instance_double(RelationshipDiscoveryStrategy, proposals_for_entity: proposals)
      compactor = described_class.new(run: stats_run, relationship_discovery: discovery)

      compactor.send(:process_relationship_discovery, source.id)
      expect(stats_run.reload.stats["relationships_queued"].to_i).to eq(0) # nothing seeded before the flush

      compactor.send(:flush_review_queue!)

      expect(stats_run.reload.stats["relationships_queued"]).to eq(2)
      expect(MaintenanceReportRow.where(kind: "relationship_proposal", maintenance_report_id: MaintenanceReport.recent.first.id).count).to eq(2)
    end
  end

  # PR 2 of the part_of membership plan: an auto-merge takes the membership lock before the entity's
  # transaction, never inside it.
  describe "membership lock", :with_test_embeddings do
    let!(:source) { fs_member!(project, "SynthWidget", "Task") }
    let!(:target) { fs_member!(project, "SynthWidgetTwin", "Task") }

    before do
      [ source, target ].each do |entity|
        MemoryObservation.create!(memory_entity: entity, content: "SynthWidget batches gadget frames before the nightly export run.")
        assign_test_embedding!(entity, 1.0, 0.0)
      end
      allow(EmbeddingsMaintenanceEnqueuer).to receive(:enqueue!).and_call_original
      run.update!(cursor_entity_id: project.id) # the tree walk visits the project, then source, then target
    end

    it "auto-merges with the lock taken before the entity's transaction" do
      result = nil
      expect(open_transactions_at_get_lock { result = described_class.new(run: run).process_batch! }).to eq(0)

      expect(result).to eq(:continued)
      expect(MemoryEntity.where(id: [ source.id, target.id ]).count).to eq(1)
      expect(run.reload.stats["merges_auto"]).to eq(1)
      expect(EmbeddingsMaintenanceEnqueuer).to have_received(:enqueue!).with("backfill")
      expect(membership_lock_free?).to be(true)
    end

    it "queues the embedding backfill only once the merge has committed" do
      ActiveRecord::Base.transaction(requires_new: true) do
        described_class.new(run: run).process_batch!
        expect(EmbeddingsMaintenanceEnqueuer).not_to have_received(:enqueue!)
      end

      expect(EmbeddingsMaintenanceEnqueuer).to have_received(:enqueue!).with("backfill")
    end

    it "takes no lock for a phase that neither moves nor merges" do
      run.update!(phase: "relationship_discovery", cursor_entity_id: nil)
      sql = []
      callback = ->(*, payload) { sql << payload[:sql].to_s }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { described_class.new(run: run).process_batch! }

      expect(sql.grep(/GET_LOCK/)).to be_empty
    end
  end

  describe "project root protection" do
    it "does not auto-merge Project entities" do
      project_a = MemoryEntity.create!(name: "MergeProjectA", entity_type: "Project")
      project_b = MemoryEntity.create!(name: "MergeProjectB", entity_type: "Project")
      node_ops = instance_double(NodeOperationsStrategy)
      allow(node_ops).to receive(:merge_into)

      compactor = described_class.new(run: run, node_ops: node_ops)
      compactor.send(:process_entity_merges, project_a.id)

      expect(node_ops).not_to have_received(:merge_into)
      expect(MemoryEntity.find_by(id: project_a.id)).to be_present
      expect(MemoryEntity.find_by(id: project_b.id)).to be_present
    end

    it "does not queue merge reviews involving Project entities" do
      _task = MemoryEntity.create!(name: "MergeTask", entity_type: "Task")
      node_ops = instance_double(NodeOperationsStrategy)
      allow(node_ops).to receive(:merge_into)

      compactor = described_class.new(run: run, node_ops: node_ops)
      compactor.send(:process_entity_merges, project.id)

      review_items = compactor.instance_variable_get(:@review_items)
      expect(review_items).to be_empty
      expect(node_ops).not_to have_received(:merge_into)
    end
  end

  # The tree walk visits every entity, embedded or not; an unembedded one holds the zero vector
  # (spec/support/zero_vector_helpers.rb).
  describe "an unembedded entity in the tree walk" do
    include_context "zero-vector placeholders"

    let!(:pending_entity) { unembedded { MemoryEntity.create!(name: "SynthEntity1", entity_type: "Task") } }

    it "runs no merge query for it" do
      twin = assign_test_embedding!(MemoryEntity.create!(name: "SynthEntity2", entity_type: "Task"), 1.0)
      compactor = described_class.new(run: run)

      sql = vector_distance_sql { compactor.send(:process_entity_for_phase, "tree_walk", pending_entity.id) }

      expect(sql).to be_empty
      expect(compactor.instance_variable_get(:@review_items)).to be_empty
      expect(MemoryEntity.where(id: [ pending_entity.id, twin.id ]).count).to eq(2)
    end
  end

  # tree_walk's list is breadth-first from the Project roots, not in id order, and it is the phase
  # that auto-merges: a merge removes an entity and moves edges, so the next batch's list changes.
  describe "resuming the tree walk", :with_test_embeddings do
    before { stub_const("#{described_class}::BATCH_SIZE", 1) }

    def ids(*entities) = entities.map(&:id)

    def tree_walk_ids = CompactionTraversal.new.entity_ids_for_phase("tree_walk")

    # One embedding and one distinctive fact for both, so processing +merged+ (the lower id)
    # auto-merges it into +survivor+, which holds one more fact and so is the one kept.
    def twins!(merged, survivor)
      [ merged, survivor ].each do |entity|
        MemoryObservation.create!(memory_entity: entity, content: "SynthFeature batches gadget frames before the nightly export run.")
      end
      MemoryObservation.create!(memory_entity: survivor, content: "SynthFeature keeps its gadget frames for a week.")
      [ merged, survivor ].each { |entity| assign_test_embedding!(entity, 1.0, 0.0) }
    end

    # Runs the run's batches while it stays in +phase+, a new compactor per batch, as the job does.
    #
    # @return [Array<Integer>] the entity ids processed, in order
    def walk!(phase = "tree_walk")
      visited = []
      30.times do
        break unless run.reload.running? && run.phase == phase

        compactor = described_class.new(run: run)
        allow(compactor).to receive(:process_entity_for_phase).and_wrap_original do |original, *args|
          visited << args.last
          original.call(*args)
        end
        compactor.process_batch!
      end
      visited
    end

    context "with a walk that isn't in id order" do
      # The project, its hubs, hub A's children, then hub B's: the late tasks hang one level down
      # under hub B, with lower ids than hub A's children.
      let!(:hub_a) { fs_member!(project, "SynthHubA") }
      let!(:hub_b) { fs_member!(project, "SynthHubB") }
      let!(:late_tasks) { Array.new(3) { |i| fs_member!(hub_b, "SynthLateTask#{i + 1}", "Task") } }
      let!(:feature) { fs_member!(hub_a, "SynthFeature", "Task") }
      let!(:feature_copy) { fs_member!(hub_a, "SynthFeatureCopy", "Task") }
      let!(:last_task) { fs_member!(hub_b, "SynthLastTask", "Task") }

      it "resumes after a merge removed the cursor entity without skipping the entities after it" do
        twins!(feature, feature_copy)
        expect(tree_walk_ids).to eq(ids(project, hub_a, hub_b, feature, feature_copy, *late_tasks, last_task))

        visited = walk!

        expect(MemoryEntity.exists?(feature.id)).to be(false) # merged into its copy while the cursor held it
        expect(visited).to eq(ids(project, hub_a, hub_b, feature, feature_copy, *late_tasks, last_task))
      end

      it "starts the phase over when the cursor entity was deleted between batches" do
        run.update!(cursor_entity_id: late_tasks[1].id)
        late_tasks[1].destroy!

        expect(walk!).to eq(ids(project, hub_a, hub_b, feature, feature_copy, late_tasks[0], late_tasks[2], last_task))
      end
    end

    # The merged feature's child moves under the copy, which the walk passed before the hub: in the
    # rebuilt list the child comes before the step the walk processed just ahead of the feature.
    context "when the merge moves a child ahead of the processed entities" do
      let!(:step) { MemoryEntity.create!(name: "SynthStepOne", entity_type: "Task") }
      let!(:feature) { MemoryEntity.create!(name: "SynthFeature", entity_type: "Task") }
      let!(:feature_copy) { fs_member!(project, "SynthFeatureCopy", "Task") }
      let!(:hub) { fs_member!(project, "SynthHub") }
      let!(:step_two) do
        fs_member!(hub, step)
        fs_member!(hub, feature)
        fs_member!(hub, "SynthStepTwo", "Task")
      end
      let!(:child) { fs_member!(feature, "SynthFeatureChild", "Task") }

      before { twins!(feature, feature_copy) }

      [ 1, 6 ].each do |size|
        it "goes back to the child, then repeats what follows it (batches of #{size})" do
          stub_const("#{described_class}::BATCH_SIZE", size)
          expect(tree_walk_ids).to eq(ids(project, feature_copy, hub, step, feature, step_two, child))

          visited = walk!

          expect(tree_walk_ids).to eq(ids(project, feature_copy, hub, child, step, step_two))
          expect(visited).to eq(ids(project, feature_copy, hub, step, feature, child, step, step_two))
        end
      end
    end

    it "clears the cursor when the merged entity was the first of the list, so the phase starts over" do
      project.destroy! # with no Project, the walk lists the entities by id
      feature = MemoryEntity.create!(name: "SynthFeature", entity_type: "Task")
      feature_copy = MemoryEntity.create!(name: "SynthFeatureCopy", entity_type: "Task")
      other = MemoryEntity.create!(name: "SynthService", entity_type: "Task")
      twins!(feature, feature_copy)

      described_class.new(run: run).process_batch!

      expect(MemoryEntity.exists?(feature.id)).to be(false)
      expect(run.reload.cursor_entity_id).to be_nil
      expect(walk!).to eq(ids(feature_copy, other))
    end

    it "resumes an id-sorted phase after the missing cursor's id, as before" do
      tasks = Array.new(4) { |i| MemoryEntity.create!(name: "SynthService#{i + 1}", entity_type: "Task") }
      run.update!(phase: "relationship_discovery", cursor_entity_id: tasks[1].id)
      tasks[1].destroy!

      expect(walk!("relationship_discovery")).to eq(ids(tasks[2], tasks[3]))
    end
  end
end
