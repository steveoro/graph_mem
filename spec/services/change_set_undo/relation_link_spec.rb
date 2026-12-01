# frozen_string_literal: true

require "rails_helper"

# An undo writes a relation's replacement link back as it was stored (MemoryRelation#restoring_link):
# the link's target checks only hold when a link is first written, so a replacement that ended since
# doesn't block the restore, and a replacement deleted since comes back as NULL (as ON DELETE SET NULL
# would have left it). SynthWidget depended on SynthLib until SynthParser replaced it.
RSpec.describe "Undo of a relation with a replacement link" do
  let(:operator) { "operator:synth@127.0.0.1" }
  let!(:widget) { MemoryEntity.create!(name: "SynthWidget", entity_type: "Component") }
  let!(:lib) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Gem") }
  let!(:replacement) { MemoryRelation.create!(from_entity: widget, to_entity: parser, relation_type: "depends_on") }
  let!(:removed) do
    MemoryRelation.create!(from_entity: widget, to_entity: lib, relation_type: "depends_on").tap do |edge|
      edge.update!(status: "ended", ended_at: Time.utc(2026, 11, 30, 12), ended_reason: "synthetic removal", superseded_by: replacement)
    end
  end

  around do |example|
    Current.actor = "mcp:synthetic"
    example.run
  ensure
    Current.reset
  end

  def recorded(kind)
    ChangeSet.record(kind: kind) do |context|
      yield
      context.uuid
    end
  end

  def end_replacement! = replacement.update_columns(status: "ended", ended_at: Time.current)

  def delete_removed! = recorded("graph.delete") { GraphDeleteService.call(operations: [ { type: "delete_relation", relation_id: removed.id } ]) }

  describe ChangeSetUndo::AuditInverse do
    it "re-creates a deleted relation with its link to a replacement that has ended since" do
      uuid = delete_removed!
      end_replacement!

      expect(ChangeSetUndo.call(uuid, actor: operator)).to be_ok
      expect(MemoryRelation.find(removed.id)).to have_attributes(status: "ended", superseded_by_id: replacement.id)
    end

    it "re-creates a deleted relation with no link when its replacement is gone" do
      uuid = delete_removed!
      replacement.delete

      expect(ChangeSetUndo.call(uuid, actor: operator)).to be_ok
      expect(MemoryRelation.find(removed.id)).to have_attributes(status: "ended", superseded_by_id: nil).and(be_valid)
    end

    it "writes an update's link back although its replacement has ended since" do
      uuid = recorded("graph.write") { removed.update!(status: "active", ended_at: nil, ended_reason: nil, superseded_by: nil) }
      end_replacement!

      expect(ChangeSetUndo.call(uuid, actor: operator)).to be_ok
      expect(removed.reload).to have_attributes(status: "ended", ended_reason: "synthetic removal", superseded_by_id: replacement.id)
    end
  end

  describe ChangeSetUndo::Merge do
    let!(:old_widget) { MemoryEntity.create!(name: "SynthWidget Old", entity_type: "Component") }

    it "restores a destroyed relation with its link to a replacement that has ended since" do
      [ removed, replacement ].each { |edge| edge.update_column(:from_entity_id, old_widget.id) }
      MemoryRelation.create!(from_entity: widget, to_entity: lib, relation_type: "depends_on")
      uuid = NodeOperationsStrategy.new.merge_into(old_widget.id, widget.id).fetch(:change_set_uuid)
      expect(MemoryRelation.exists?(removed.id)).to be(false)
      end_replacement!

      expect(ChangeSetUndo.call(uuid, actor: operator)).to be_ok
      expect(MemoryRelation.find(removed.id)).to have_attributes(from_entity_id: old_widget.id, status: "ended", superseded_by_id: replacement.id)
      expect(replacement.reload.from_entity_id).to eq(old_widget.id)
    end
  end
end
