# frozen_string_literal: true

require "rails_helper"

RSpec.describe CompactionTraversal, type: :model do
  let(:traversal) { described_class.new }

  describe "#entity_ids_for_phase" do
    let!(:project) { MemoryEntity.create!(name: "TraverseProject", entity_type: "Project") }
    let!(:child) { MemoryEntity.create!(name: "TraverseChild", entity_type: "Task") }
    let!(:orphan) { MemoryEntity.create!(name: "TraverseOrphan", entity_type: "Task") }

    before do
      fs_member!(project, child)
    end

    it "lists orphan entities first in the orphans phase" do
      expect(traversal.entity_ids_for_phase("orphans")).to include(orphan.id)
      expect(traversal.entity_ids_for_phase("orphans")).not_to include(project.id)
    end

    it "walks project roots and children in tree_walk phase, then disconnected nodes" do
      ids = traversal.entity_ids_for_phase("tree_walk")
      expect(ids).to eq([ project.id, child.id, orphan.id ])
    end

    it "lists non-project entities for relationship discovery" do
      ids = traversal.entity_ids_for_phase("relationship_discovery")
      expect(ids).to include(orphan.id, child.id)
      expect(ids).not_to include(project.id)
    end
  end

  describe "tree_walk order and cost" do
    # The walk as it was before the one-query rewrite (one query per visited entity): a run resumes
    # from a cursor's index in this list, so the new list must equal this one entity for entity.
    let(:reference_walk) do
      lambda do
        ids = []
        visited = Set.new
        queue = MemoryEntity.where(entity_type: "Project").order(:id).pluck(:id)
        until queue.empty?
          entity_id = queue.shift
          next if visited.include?(entity_id)

          visited.add(entity_id)
          ids << entity_id
          queue.concat(MemoryRelation
            .where(to_entity_id: entity_id, relation_type: CompactionTraversal::CHILD_RELATION_TYPES)
            .order(:from_entity_id).pluck(:from_entity_id))
        end
        ids.concat(MemoryEntity.where.not(entity_type: "Project").where.not(id: visited).order(:id).pluck(:id))
      end
    end

    def count_queries
      count = 0
      counter = lambda do |_name, _start, _finish, _id, payload|
        count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i)
      end
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      count
    end

    # Edges go in through insert_all, so the part_of rules (one parent, no cycle) don't stop a
    # graph that only an old or hand-edited database would hold.
    def edge!(from, to, type = "part_of", **columns)
      MemoryRelation.insert_all!([ { from_entity_id: from.id, to_entity_id: to.id, relation_type: type, **columns } ])
    end

    context "with every shape the walk meets", membership_drift: :allowed do
      let!(:synth_app) { MemoryEntity.create!(name: "SynthApp", entity_type: "Project") }
      let!(:synth_engine) { MemoryEntity.create!(name: "SynthEngine", entity_type: "Project") }
      let!(:svc_a) { MemoryEntity.create!(name: "SynthServiceA", entity_type: "Service") }
      let!(:svc_b) { MemoryEntity.create!(name: "SynthServiceB", entity_type: "Service") }
      let!(:svc_c) { MemoryEntity.create!(name: "SynthServiceC", entity_type: "Service") }
      let!(:svc_d) { MemoryEntity.create!(name: "SynthServiceD", entity_type: "Service") }
      let!(:svc_e) { MemoryEntity.create!(name: "SynthServiceE", entity_type: "Service") }
      let!(:svc_f) { MemoryEntity.create!(name: "SynthServiceF", entity_type: "Service") }
      let!(:svc_g) { MemoryEntity.create!(name: "SynthServiceG", entity_type: "Service") }
      let!(:svc_h) { MemoryEntity.create!(name: "SynthServiceH", entity_type: "Service") }
      let!(:loose_1) { MemoryEntity.create!(name: "SynthLoose1", entity_type: "Task") }
      let!(:loose_2) { MemoryEntity.create!(name: "SynthLoose2", entity_type: "Task") }
      let!(:ring_1) { MemoryEntity.create!(name: "SynthRing1", entity_type: "Task") }
      let!(:ring_2) { MemoryEntity.create!(name: "SynthRing2", entity_type: "Task") }

      before do
        # CHILD_RELATION_TYPES is only part_of today; a second type makes "an edge of each type" and
        # "two child edges from one child to one parent" (the unique key is per type) real cases.
        stub_const("CompactionTraversal::CHILD_RELATION_TYPES", %w[part_of contains].freeze)

        edge!(synth_engine, synth_app)                       # a Project nested under a Project
        edge!(svc_b, synth_app)                              # inserted before svc_a on purpose
        edge!(svc_a, synth_app)
        edge!(svc_c, synth_app)                              # two child-type edges to the same parent
        edge!(svc_c, synth_app, "contains")
        edge!(svc_d, svc_b)                                  # reachable from two parents
        edge!(svc_d, svc_a)
        edge!(svc_e, svc_a)                                  # a cycle: svc_e and svc_f under each other
        edge!(svc_f, svc_e)
        edge!(svc_e, svc_f)
        edge!(svc_g, synth_engine, "part_of", status: "ended", ended_at: Time.current)
        edge!(svc_h, synth_engine, "contains")
        edge!(svc_h, svc_g, "relates_to")                    # not a child edge: never followed
        edge!(ring_2, ring_1)                                # a cycle with no Project above it
        edge!(ring_1, ring_2)
      end

      it "walks the projects breadth-first, children by id, then the disconnected entities by id" do
        expect(traversal.entity_ids_for_phase("tree_walk")).to eq(
          [ synth_app, synth_engine, svc_a, svc_b, svc_c, svc_g, svc_h, svc_d, svc_e, svc_f,
            loose_1, loose_2, ring_1, ring_2 ].map(&:id)
        )
      end

      it "returns the list the per-entity walk returned" do
        expect(traversal.entity_ids_for_phase("tree_walk")).to eq(reference_walk.call)
      end

      # A phase marked id-sorted resumes a missing cursor after its id: the mark must match the list.
      it "marks as id-sorted exactly the entity phases whose list comes out in id order" do
        sorted = CompactionRun::ENTITY_PHASES.select do |phase|
          ids = traversal.entity_ids_for_phase(phase)
          ids.size > 1 && ids == ids.sort
        end

        expect(sorted).to match_array(CompactionTraversal::ID_SORTED_PHASES)
        expect(CompactionTraversal.id_sorted?("tree_walk")).to be(false)
        expect(CompactionTraversal.id_sorted?(:relationship_discovery)).to be(true)
      end
    end

    context "with the real child types" do
      it "returns the list the per-entity walk returned" do
        root = MemoryEntity.create!(name: "SynthApp", entity_type: "Project")
        kids = Array.new(3) { |i| fs_member!(root, "SynthService#{i}") }
        fs_member!(kids.first, "SynthLeaf")
        MemoryEntity.create!(name: "SynthLoose", entity_type: "Task")

        expect(traversal.entity_ids_for_phase("tree_walk")).to eq(reference_walk.call)
      end
    end

    it "runs the same number of queries for a small and a larger graph" do
      root = MemoryEntity.create!(name: "SynthApp", entity_type: "Project")
      parent = root
      grow = lambda do |from, to|
        (from...to).each do |i|
          parent = fs_member!(parent, "SynthService#{i}")
          MemoryEntity.create!(name: "SynthLoose#{i}", entity_type: "Task")
        end
      end

      grow.call(0, 5)
      small = count_queries { traversal.entity_ids_for_phase("tree_walk") }
      grow.call(5, 50)
      large = count_queries { traversal.entity_ids_for_phase("tree_walk") }

      expect(traversal.entity_ids_for_phase("tree_walk").size).to eq(1 + 50 + 50)
      expect(large).to eq(small)
      expect(large).to be <= 4
    end
  end

  describe "#next_phase_after" do
    it "returns tree_walk after orphans" do
      expect(traversal.next_phase_after("orphans")).to eq("tree_walk")
    end

    it "returns relationship_discovery after tree_walk" do
      expect(traversal.next_phase_after("tree_walk")).to eq("relationship_discovery")
    end

    it "returns nil after the final phase" do
      expect(traversal.next_phase_after("relationship_discovery")).to be_nil
    end
  end
end
