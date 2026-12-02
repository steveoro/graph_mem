# frozen_string_literal: true

require "rails_helper"

# R2-1 (docs/plans/done/relation-lifecycle-plan.md, items 1-2): the relation's status, dates and replacement
# link, their validations and the JSON rule. Nothing ends a relation yet (RelationLifecycle is R2-2), so
# ended rows are written here directly.
RSpec.describe MemoryRelation, type: :model do
  let(:lifecycle_columns) { %w[status ended_at ended_reason valid_from valid_until superseded_by_id] }
  let!(:app_root) { fs_project!("SynthApp") }
  let!(:lib) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Gem") }
  let!(:old_edge) { described_class.create!(from_entity: app_root, to_entity: lib, relation_type: "depends_on") }
  let!(:new_edge) { described_class.create!(from_entity: app_root, to_entity: parser, relation_type: "depends_on") }

  def ended(**attributes)
    { status: "ended", ended_at: Time.current, ended_reason: "SynthLib was replaced by SynthParser" }.merge(attributes)
  end

  # The errors on `attribute` once `edge`, reloaded, takes `attributes`.
  def errors_with(edge, attribute, **attributes)
    edge.reload.assign_attributes(attributes)
    edge.valid?
    edge.errors[attribute]
  end

  it "starts active, with no end, no dates and no replacement; the scopes split active and ended rows" do
    expect(old_edge.reload).to have_attributes(status: "active", ended_at: nil, ended_reason: nil, valid_from: nil, valid_until: nil,
                                               superseded_by_id: nil)
    expect(old_edge).to be_active
    expect(old_edge).not_to be_ended

    old_edge.update!(ended)

    expect(described_class.active).to contain_exactly(new_edge)
    expect(described_class.ended).to contain_exactly(old_edge)
    expect(described_class.where(from_entity_id: app_root.id)).to contain_exactly(old_edge, new_edge) # no default scope
  end

  describe "validations" do
    it "takes active or ended only, with ended_at exactly when ended and a reason of at most 255 characters" do
      expect(errors_with(old_edge, :status, status: "closed")).to include("is not included in the list")
      expect(errors_with(old_edge, :ended_at, status: "ended", ended_reason: "gone")).to include("must be present for an ended relation")
      expect(errors_with(old_edge, :ended_at, ended_at: Time.current)).to include("must be blank for an active relation")
      expect(errors_with(old_edge, :ended_reason, **ended(ended_reason: "x" * 256))).to be_present
      expect(errors_with(old_edge, :ended_reason, **ended(ended_reason: "x" * 255))).to be_empty
      expect(old_edge).to be_valid
    end

    it "takes valid_until on or after valid_from, on an active or an ended relation" do
      day = Time.utc(2026, 3, 31)

      expect(errors_with(old_edge, :valid_until, valid_from: day, valid_until: day - 1)).to include("must be on or after valid_from")
      expect(errors_with(old_edge, :valid_until, valid_from: day, valid_until: day)).to be_empty
      expect(errors_with(old_edge, :valid_until, **ended(valid_until: day))).to be_empty # the end in the world, before graph_mem learned it
      expect(old_edge).to be_valid
    end

    it "never ends a part_of: the stored type as SQL reads it, or its canonical type" do
      member = fs_member!(app_root, "SynthWidget")
      parent_edge = described_class.find_by!(from_entity_id: member.id, relation_type: "part_of")

      expect(errors_with(parent_edge, :relation_type, **ended)).to include("part_of can't be ended")
      old_edge.update_column(:relation_type, "child_of") # stored as a variant SQL doesn't read as part_of
      expect(errors_with(old_edge, :relation_type, **ended)).to include("part_of can't be ended")
      expect(described_class.part_of_type?("Part_Of")).to be(true)
      expect(described_class.part_of_type?("depends_on")).to be(false)
    end
  end

  describe "superseded_by (the replacement)" do
    it "links an ended relation to the active one of the same from entity and type that replaced it" do
      old_edge.update!(ended(superseded_by: new_edge))

      expect(old_edge.reload.superseded_by).to eq(new_edge)
      expect(new_edge.superseded_relations).to contain_exactly(old_edge)
    end

    it "refuses the link on an active relation, to itself, to another from entity or type, and to a target that is ended" do
      other_type = described_class.create!(from_entity: app_root, to_entity: parser, relation_type: "relates_to")
      other_from = described_class.create!(from_entity: lib, to_entity: parser, relation_type: "depends_on")
      codec = MemoryEntity.create!(name: "SynthCodec", entity_type: "Gem")
      gone = described_class.create!(from_entity: app_root, to_entity: codec, relation_type: "depends_on")
      gone.update!(ended)

      expect(errors_with(old_edge, :superseded_by, superseded_by: new_edge)).to include("is only valid for an ended relation")
      { old_edge => "must be another relation", other_type => "must have the same from entity and relation type",
        other_from => "must have the same from entity and relation type", gone => "must be active when the link is written" }.each do |target, error|
        expect(errors_with(old_edge, :superseded_by, **ended(superseded_by: target))).to include(error)
      end
    end

    it "keeps a link valid once its replacement ended too (a chain), and lets a deleted replacement clear it" do
      old_edge.update!(ended(superseded_by: new_edge))
      new_edge.update!(ended)

      expect(old_edge.reload.update(valid_until: Time.utc(2026, 3, 31))).to be(true)
      new_edge.destroy!
      expect(old_edge.reload.superseded_by_id).to be_nil
    end
  end

  describe "JSON (the REST API and the MCP resources)" do
    it "reads an active relation with no dates byte for byte as before the lifecycle columns" do
      edge = old_edge.reload

      expect(edge.as_json.keys).to eq(%w[id from_entity_id to_entity_id relation_type created_at updated_at weight confidence properties])
      expect(edge.to_json).to eq(edge.attributes.except(*lifecycle_columns).to_json)
      expect(described_class.where(id: edge.id).to_json).to eq([ edge.attributes.except(*lifecycle_columns) ].to_json)
    end

    it "adds the end to an ended relation, and each date and the link only when set" do
      old_edge.update!(ended(superseded_by: new_edge))
      new_edge.update!(valid_from: Time.utc(2026, 4, 1))

      expect(old_edge.reload.as_json.keys).to include("status", "ended_at", "ended_reason", "superseded_by_id")
      expect(old_edge.as_json).not_to include("valid_from", "valid_until")
      expect(new_edge.reload.as_json.keys).to include("valid_from")
      expect(new_edge.as_json).not_to include("status", "ended_at", "ended_reason", "valid_until", "superseded_by_id")
    end
  end
end
