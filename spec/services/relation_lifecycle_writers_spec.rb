# frozen_string_literal: true

require "rails_helper"

# R2-2 (docs/plans/done/relation-lifecycle-plan.md, items 5-6): ending over MCP (graph_delete end_relation),
# reactivating by a re-add (graph_write create_relation), and the relation's dates on create.
RSpec.describe "Ending and reactivating relations" do
  let!(:app_root) { fs_project!("SynthApp") }
  let!(:lib) { MemoryEntity.create!(name: "SynthLib", entity_type: "Library") }
  let!(:edge) { MemoryRelation.create!(from_entity: app_root, to_entity: lib, relation_type: "depends_on") }

  def end_relation(**attributes)
    GraphDeleteService.call(operations: [ { type: "end_relation", relation_id: edge.id, reason: "SynthLib was removed" }.merge(attributes) ])
  end

  def add_edge(**attributes)
    GraphWriteService.call(operations: [ { type: "create_relation", from_entity_id: app_root.id, to_entity_id: lib.id,
                                           relation_type: "depends_on" }.merge(attributes) ])
  end

  describe "graph_delete end_relation" do
    it "ends the relation in a graph.delete change set and counts it" do
      result = end_relation(valid_until: "2026-03-31T00:00:00Z")

      expect(edge.reload).to have_attributes(status: "ended", ended_reason: "SynthLib was removed", valid_until: Time.utc(2026, 3, 31))
      expect(result[:summary]).to include(relations_ended: 1, relations_deleted: 0)
      expect(result[:results].first[:result]).to include(relation_id: edge.id, status: "ended", message: "Relation with ID=#{edge.id} ended.")
      expect(ChangeSet.last).to have_attributes(kind: "graph.delete", undo_strategy: "audit")
    end

    it "answers an ended relation with \"already ended\" and writes nothing" do
      end_relation

      result = nil
      expect { result = end_relation(reason: "again") }.not_to change(AuditLog, :count)
      expect(result[:summary][:relations_ended]).to eq(0)
      expect(result[:results].first[:result][:message]).to include("already ended; nothing was written")
    end

    it "refuses a part_of as a validation error that says how to move the entity, with nothing written" do
      member = fs_member!(app_root, "SynthWidget")
      parent_edge = MemoryRelation.find_by!(from_entity_id: member.id, relation_type: "part_of")

      expect { GraphDeleteService.call(operations: [ { type: "end_relation", relation_id: parent_edge.id, reason: "moved" } ]) }
        .to raise_error(McpGraphMemErrors::OperationFailed) { |error|
          expect([ error.category, error.retriable ]).to eq([ "validation", false ])
          expect(error.next_move).to include("delete_relation", "create_relation part_of", "relation_review")
        }
      expect(parent_edge.reload).to be_active
    end

    it "refuses a blank reason, a malformed or early valid_until and a gone relation, none of them retriable" do
      edge.update!(valid_from: Time.utc(2026, 1, 1))

      expect { end_relation(reason: "") }.to raise_error(GraphMem::InvalidArgumentsError, /reason is required/)
      expect { end_relation(valid_until: "March") }.to raise_error(GraphMem::InvalidArgumentsError, /\[0\]: valid_until must be a date \(YYYY-MM-DD\) or an ISO 8601 date-time\z/)
      expect { end_relation(valid_until: "2025-12-31T00:00:00Z") }.to raise_error(GraphMem::InvalidArgumentsError, /on or after/)
      expect { end_relation(relation_id: 0) }.to raise_error(McpGraphMemErrors::ResourceNotFound) { |error| expect(error.retriable).to be(false) }
      expect(edge.reload).to be_active
    end

    it "takes a date alone as valid_until, at midnight UTC, and refuses an impossible day or a number as invalid arguments" do
      [ "2026-02-30", 1_781_481_600 ].each do |value|
        expect { end_relation(valid_until: value) }.to raise_error(GraphMem::InvalidArgumentsError, /valid_until must be a date/), value.inspect
      end
      expect(edge.reload).to be_active

      end_relation(valid_until: "2026-03-31")

      expect(edge.reload).to have_attributes(status: "ended", valid_until: Time.utc(2026, 3, 31))
    end

    it "ends a relation through the MCP tool path, and get_entities shows it with include_ended" do
      result, = GraphDeleteTool.new.call_with_schema_validation!(
        operations: [ { type: "end_relation", relation_id: edge.id, reason: "SynthLib was removed", valid_until: "2026-03-31T00:00:00Z" } ]
      )
      shown, = GetEntitiesTool.new.call_with_schema_validation!(entity_ids: [ app_root.id ], include_ended: true)

      expect(result[:summary][:relations_ended]).to eq(1)
      expect(shown[:relations]).to contain_exactly(include(relation_id: edge.id, status: "ended", valid_until: "2026-03-31T00:00:00Z"))
      expect(GetEntitiesTool.new.call_with_schema_validation!(entity_ids: [ app_root.id ]).first[:relations]).to be_empty
    end

    it "answers a busy membership lock as retriable" do
      allow(ProjectMembership).to receive(:with_membership_lock).and_raise(ProjectMembership::LockTimeout, "membership lock busy")

      expect { end_relation }.to raise_error(McpGraphMemErrors::OperationFailed) { |error|
        expect([ error.category, error.retriable ]).to eq([ "concurrency", true ])
      }
    end
  end

  describe "graph_write create_relation" do
    it "reactivates an ended twin instead of answering possible_duplicate, and says which end it undid" do
      end_relation(valid_until: "2026-03-31T00:00:00Z")
      ended_at = edge.reload.ended_at

      result = add_edge(valid_from: "2026-11-01T00:00:00Z")

      expect(result[:status]).to eq("ok")
      expect(result[:summary]).to include(relations_created: 0, relations_reactivated: 1)
      expect(result[:results].first[:result]).to include(
        relation_id: edge.id, valid_from: "2026-11-01T00:00:00Z",
        reactivated: { ended_at: ended_at.iso8601, ended_reason: "SynthLib was removed", valid_until: "2026-03-31T00:00:00Z" }
      )
      expect(edge.reload).to have_attributes(status: "active", ended_at: nil, valid_until: nil)
      expect(MemoryRelation.count).to eq(1)
    end

    it "still answers possible_duplicate for an active twin, and lists only an active one as skipped" do
      expect(add_edge).to include(status: "possible_duplicate", reason: "same_relation")

      skipped = GraphWriteService.call(operations: [ { type: "create_relation", from_entity_id: app_root.id, to_entity_id: lib.id,
                                                       relation_type: "depends_on" } ], on_duplicate: "skip")
      expect(skipped[:skipped]).to contain_exactly(include(existing_id: edge.id, reason: "exists"))

      end_relation
      reactivated = GraphWriteService.call(operations: [ { type: "create_relation", from_entity_id: app_root.id, to_entity_id: lib.id,
                                                           relation_type: "depends_on" } ], on_duplicate: "skip")
      expect(reactivated[:summary]).to include(relations_reactivated: 1, skipped: 0)
    end

    it "takes valid_from and valid_until on create, and fails the batch on a valid_until before valid_from" do
      parser = MemoryEntity.create!(name: "SynthParser", entity_type: "Library")
      write = lambda do |valid_until|
        GraphWriteService.call(operations: [ { type: "create_relation", from_entity_id: app_root.id, to_entity_id: parser.id,
                                               relation_type: "depends_on", valid_from: "2026-04-01T00:00:00Z", valid_until: valid_until } ])
      end

      expect { write.call("2026-03-01T00:00:00Z") }.to raise_error(GraphMem::InvalidArgumentsError, /Valid until must be on or after/)
      expect(MemoryRelation.where(to_entity_id: parser.id)).to be_empty

      result = write.call("2027-04-01T00:00:00Z")
      expect(result[:results].first[:result]).to include(valid_from: "2026-04-01T00:00:00Z", valid_until: "2027-04-01T00:00:00Z")
    end

    it "takes a date alone, and refuses a value that isn't a date instead of storing no date" do
      parser = MemoryEntity.create!(name: "SynthParser", entity_type: "Library")
      write = ->(valid_until) { GraphWriteService.call(operations: [ { type: "create_relation", from_entity_id: app_root.id, to_entity_id: parser.id, relation_type: "depends_on", valid_until: valid_until } ]) }

      expect { write.call("soon") }.to raise_error(GraphMem::InvalidArgumentsError, /\[0\]: valid_until must be a date \(YYYY-MM-DD\) or an ISO 8601 date-time\z/)
      expect(MemoryRelation.where(to_entity_id: parser.id)).to be_empty

      expect(write.call("2027-04-01")[:results].first[:result]).to include(valid_until: "2027-04-01T00:00:00Z")
    end

    it "refuses a value that isn't a date on a reactivation too, and the relation stays ended" do
      RelationLifecycle.end!(edge, reason: "SynthLib was removed")

      expect { add_edge(valid_from: "someday") }.to raise_error(GraphMem::InvalidArgumentsError, /valid_from must be a date/)
      expect(edge.reload).to be_ended
    end
  end
end
