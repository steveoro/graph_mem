# frozen_string_literal: true

require "rails_helper"

# R2-2 (docs/plans/done/relation-lifecycle-plan.md, item 2): the one writer of a relation's status.
RSpec.describe RelationLifecycle do
  let!(:app_root) { fs_project!("SynthApp") }
  let!(:lib) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Gem") }
  let!(:old_edge) { MemoryRelation.create!(from_entity: app_root, to_entity: lib, relation_type: "depends_on") }
  let!(:new_edge) { MemoryRelation.create!(from_entity: app_root, to_entity: parser, relation_type: "depends_on") }
  let(:march) { Time.utc(2026, 3, 31) }

  describe ".end!" do
    it "ends the relation as one audited update, with the reason, the world date and the replacement" do
      ended = nil
      set = ChangeSet.record(kind: "graph.delete", actor: "operator:synth") do |context|
        ended = described_class.end!(old_edge, reason: "  SynthLib was replaced\nby SynthParser ", valid_until: march, superseded_by: new_edge)
        context
      end

      expect(ended).to be(true)
      expect(old_edge.reload).to have_attributes(status: "ended", ended_reason: "SynthLib was replaced by SynthParser",
                                                 valid_until: march, superseded_by_id: new_edge.id)
      expect(old_edge.ended_at).to be_within(5.seconds).of(Time.current)
      audit = AuditLog.where(auditable_type: "MemoryRelation", auditable_id: old_edge.id, action: "update").last
      expect(audit.changed_fields["status"]).to eq("from" => "active", "to" => "ended")
      expect(audit.change_set_id).to eq(ChangeSet.find_by(uuid: set.uuid).id)
    end

    it "keeps a stored valid_until when none is given, and cuts the reason to 255 characters" do
      old_edge.update!(valid_until: march)

      described_class.end!(old_edge, reason: "x" * 300)

      expect(old_edge.reload).to have_attributes(valid_until: march, ended_reason: "#{'x' * 252}...")
    end

    it "answers false on an ended relation and writes nothing" do
      described_class.end!(old_edge, reason: "SynthLib was removed")
      stamp = old_edge.reload.updated_at

      expect { expect(described_class.end!(old_edge, reason: "again")).to be(false) }.not_to change(AuditLog, :count)
      expect(old_edge.reload).to have_attributes(updated_at: stamp, ended_reason: "SynthLib was removed")
    end

    it "refuses a part_of, a blank reason and a valid_until before valid_from, with nothing written" do
      member = fs_member!(app_root, "SynthWidget")
      parent_edge = MemoryRelation.find_by!(from_entity_id: member.id, relation_type: "part_of")
      old_edge.update!(valid_from: march)

      expect { described_class.end!(parent_edge, reason: "gone") }.to raise_error(described_class::Refused, /part_of is never ended/)
      expect { described_class.end!(old_edge, reason: " ") }.to raise_error(described_class::Refused, /reason is required/)
      expect { described_class.end!(old_edge, reason: "gone", valid_until: march - 1.day) }
        .to raise_error(described_class::Refused, /on or after/)
      expect(MemoryRelation.ended).to be_empty
    end

    it "stops counting the edge in the structural boost of the two ends' observations" do
      to_fact = MemoryObservation.create!(memory_entity: lib, content: "SynthLib parses the synthetic manifests.")
      from_fact = MemoryObservation.create!(memory_entity: app_root, content: "SynthApp reads its manifests at boot.")
      before = [ to_fact, from_fact ].map { |fact| fact.reload.trust_score }

      described_class.end!(old_edge, reason: "SynthLib was removed")

      expect(to_fact.reload.trust_score).to be < before.first
      expect(from_fact.reload.trust_score).to be < before.last
    end
  end

  describe ".reactivate!" do
    before { described_class.end!(old_edge, reason: "SynthLib was replaced by SynthParser", valid_until: march, superseded_by: new_edge) }

    it "makes the relation active again and returns the end it undid" do
      ended_at = old_edge.reload.ended_at

      undone = described_class.reactivate!(old_edge)

      expect(undone).to eq(ended_at: ended_at, ended_reason: "SynthLib was replaced by SynthParser", valid_until: march)
      expect(old_edge.reload).to have_attributes(status: "active", ended_at: nil, ended_reason: nil, valid_until: nil, superseded_by_id: nil)
    end

    it "takes the write's dates: valid_from when given (else kept), valid_until when given (else cleared)" do
      old_edge.update_columns(valid_from: march - 1.year)

      described_class.reactivate!(old_edge, valid_until: march + 1.year)
      expect(old_edge.reload).to have_attributes(valid_from: march - 1.year, valid_until: march + 1.year)

      described_class.end!(old_edge, reason: "SynthLib was removed again")
      described_class.reactivate!(old_edge, valid_from: march)
      expect(old_edge.reload).to have_attributes(valid_from: march, valid_until: nil)
    end

    it "answers nil on an active relation" do
      expect(described_class.reactivate!(new_edge)).to be_nil
    end

    it "is what the generic undo of an end does, link included" do
      described_class.reactivate!(old_edge)
      set = ChangeSet.record(kind: "graph.delete", actor: "operator:synth") do |context|
        described_class.end!(old_edge, reason: "SynthLib was removed", superseded_by: new_edge)
        context
      end

      expect(ChangeSetUndo.call(set.uuid, actor: "operator:synth")).to be_ok
      expect(old_edge.reload).to have_attributes(status: "active", ended_at: nil, ended_reason: nil, superseded_by_id: nil)
    end
  end
end
