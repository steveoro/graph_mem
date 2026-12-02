# frozen_string_literal: true

require "rails_helper"

# R2-2 (docs/plans/done/relation-lifecycle-plan.md, item 4; finding 4 of #211): relation_retype rows meet
# ended relations. A swap keeps an ended `Project depends_on library` ended and says so; the retype
# policy leaves such a row for the operator; a retype row whose variant is ended is refused and
# dismissed by Dangling.
RSpec.describe "relation_retype rows and ended relations" do
  let(:operator) { "operator:synth@127.0.0.1" }
  let!(:app) { fs_project!("SynthApp") }
  let!(:library) { fs_member!(app, "SynthLib", "Gem") }
  let(:part_of) { MemoryRelation.find_by!(from_entity_id: library.id, relation_type: "part_of") }

  after { AppSettings.where(var: "enable_auto_apply_relation_retype").delete_all }

  def seed(item) = CompactionReviewService.seed_report(report_type: "compaction_review", source: "test", items: [ item ]).sole

  def swap_row
    names = { app.id => app.name, library.id => library.name }
    seed(CompactionReviewApplier::RelationRetypeDependency.swap_item(part_of, names, evidence: { entity_type: "Gem", facts: [] }))
  end

  describe "a swap that meets an ended depends_on" do
    let!(:twin) do
      MemoryRelation.create!(from_entity: app, to_entity: library, relation_type: "depends_on").tap do |edge|
        RelationLifecycle.end!(edge, reason: "SynthLib was removed")
      end
    end
    let(:note) { "Keeps the existing 'SynthApp' depends_on 'SynthLib', ended on #{twin.reload.ended_at.to_date}; it stays ended, so SynthApp has no active edge to SynthLib" }

    it "keeps it ended, and the preview and the answer say so" do
      row = swap_row

      expect(CompactionReviewApplier.preview(row)[:effects]).to include(note)
      result = Current.set(actor: operator) { CompactionReviewService.apply(row.row_uuid) }

      expect(result[:message]).to end_with(". #{note}")
      expect(twin.reload).to be_ended
      expect(MemoryRelation.exists?(part_of.id)).to be(false)
    end

    it "is left for the operator by the retype policy" do
      row = swap_row
      AppSettings.enable_auto_apply_relation_retype = true

      expect(ReviewPolicies::AutoApplyRelationRetype.new.call).to include("acted" => 0, "skipped" => 1)
      expect(row.reload.status).to eq("active")
    end
  end

  it "refuses a retype row whose variant is ended, and Dangling dismisses it" do
    variant = MemoryRelation.create!(from_entity: MemoryEntity.create!(name: "SynthWidget", entity_type: "Component"), to_entity: app,
                                     relation_type: "uses")
    RelationLifecycle.end!(variant, reason: "SynthWidget left")
    variant.update_column(:relation_type, "child_of") # a mapping that changed after the end
    row = seed({ id: SecureRandom.uuid, kind: "relation_retype", operation: "retype", relation_id: variant.id,
                 from_entity_id: variant.from_entity_id, to_entity_id: app.id, old_type: "child_of", new_type: "part_of", reason: "synthetic" })

    result = Current.set(actor: operator) { CompactionReviewService.apply(row.row_uuid) }

    expect(result).to include(success: false, error: "Cannot retype relation ##{variant.id}: the relation is ended; dismiss this row")
    expect(ReviewPolicies::DanglingCheck.reason(row.reload)).to eq("relation ##{variant.id} ended")
  end
end
