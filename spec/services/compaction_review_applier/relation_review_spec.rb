# frozen_string_literal: true

require "rails_helper"

# Dream State R1c's relation_review row, applied since R2-2 (docs/plans/done/relation-lifecycle-plan.md,
# item 7): apply ends the relation with the fact as the reason, links the replacement the fact names,
# swaps a library's part_of first, and answers the stale cases. Never bulk-, group- or policy-applied;
# Dangling dismisses it once its relation is ended or gone.
RSpec.describe CompactionReviewApplier::RelationReview do
  let(:operator) { "operator:synth@127.0.0.1" }
  let!(:app) { fs_project!("SynthApp") }
  let!(:library) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Gem") }
  let!(:uses) { MemoryRelation.create!(from_entity: app, to_entity: library, relation_type: "depends_on") }
  let!(:uses_parser) { MemoryRelation.create!(from_entity: app, to_entity: parser, relation_type: "depends_on") }
  let!(:fact) { fs_observe!(app, "SynthApp replaced SynthLib with SynthParser.", valid_from: Time.utc(2026, 3, 31)) }
  let(:row) { seed(uses) }

  def seed(relation)
    item = described_class.item(relation.reload, fact)
    CompactionReviewService.seed_report(report_type: "compaction_review", source: "test", items: [ item ]).sole
  end

  def apply(target = row) = Current.set(actor: operator) { CompactionReviewService.apply(target.row_uuid) }

  describe "on a Project's depends_on" do
    it "ends it with the fact as the reason, its valid_from as valid_until and the replacement linked, in one undoable change set" do
      result = apply

      expect(result).to include(success: true, message: "Ended 'SynthApp' depends_on 'SynthLib' (##{uses.id}); replaced by " \
                                                        "'SynthApp' depends_on 'SynthParser' (##{uses_parser.id})")
      expect(uses.reload).to have_attributes(status: "ended", valid_until: Time.utc(2026, 3, 31), superseded_by_id: uses_parser.id,
                                             ended_reason: "removal fact ##{fact.id} on 'SynthApp': SynthApp replaced SynthLib with SynthParser.")
      expect(row.reload.status).to eq("approved")
      set = ChangeSet.order(:id).last
      expect(set).to have_attributes(kind: "review.apply", undo_strategy: "audit")

      expect(ChangeSetUndo.call(set.uuid, actor: operator)).to be_ok
      expect(uses.reload).to have_attributes(status: "active", ended_at: nil, superseded_by_id: nil, valid_until: nil)
    end

    it "links no replacement when the Project has no active depends_on to it" do
      RelationLifecycle.end!(uses_parser, reason: "SynthParser was dropped too")

      apply

      expect(uses.reload).to have_attributes(status: "ended", superseded_by_id: nil)
    end

    it "previews what ends and what replaced it, writing nothing" do
      preview = CompactionReviewApplier.preview(row)

      expect(preview).to include(ok: true, undo: "30 days")
      expect(preview[:effects]).to eq([
        "Ends 'SynthApp' depends_on 'SynthLib' (##{uses.id}): removal fact ##{fact.id} on 'SynthApp': SynthApp replaced SynthLib with SynthParser.",
        "Valid until 2026-03-31 (the removal fact's valid_from)",
        "Replaced by 'SynthApp' depends_on 'SynthParser' (##{uses_parser.id})"
      ])
      expect(uses.reload).to be_active
    end

    it "answers an ended relation with success and nothing written, a gone one or an inactive fact with an error to dismiss" do
      target = row
      RelationLifecycle.end!(uses, reason: "ended by hand")
      expect(apply(target)).to include(success: true, message: "Nothing to do: relation ##{uses.id} is already ended")

      other = MemoryRelation.create!(from_entity: app, to_entity: MemoryEntity.create!(name: "SynthCodec", entity_type: "Gem"), relation_type: "depends_on")
      gone = seed(other)
      other.destroy!
      expect(apply(gone)).to include(success: false, error: "Cannot end relation ##{other.id}: it no longer exists; dismiss this row")

      RelationLifecycle.reactivate!(uses)
      CompactionReviewService.restore(target.row_uuid)
      fact.mark_obsolete!(reason: "synthetic retire")
      expect(apply(target)[:error]).to include("removal fact is gone or no longer active")
      expect(uses.reload).to be_active
    end
  end

  describe "on a library's part_of" do
    let!(:uses) { fs_member!(app, library).then { MemoryRelation.find_by!(from_entity_id: library.id, relation_type: "part_of") } }

    it "swaps it for an ended depends_on in one change set: the library turns global" do
      result = apply

      swapped = MemoryRelation.find_by!(from_entity_id: app.id, to_entity_id: library.id, relation_type: "depends_on")
      expect(result[:message]).to eq("Relation ##{uses.id} 'SynthLib' part_of 'SynthApp' swapped; ended 'SynthApp' depends_on 'SynthLib' " \
                                     "(##{swapped.id}); replaced by 'SynthApp' depends_on 'SynthParser' (##{uses_parser.id}); " \
                                     "SynthLib leaves SynthApp's scope (it becomes global)")
      expect(MemoryRelation.exists?(uses.id)).to be(false)
      expect(swapped).to have_attributes(status: "ended", superseded_by_id: uses_parser.id)
      expect(library.reload.project_id).to be_nil

      expect(ChangeSetUndo.call(ChangeSet.order(:id).last.uuid, actor: operator)).to be_ok
      expect(MemoryRelation.exists?(uses.id)).to be(true)
      expect(library.reload.project_id).to eq(app.id)
    end

    it "ends the Project's depends_on when the part_of was swapped meanwhile, and Dangling keeps the row until then" do
      target = row
      Current.set(actor: operator) do
        swap = CompactionReviewApplier::RelationRetypeDependency.swap_plan({ relation_id: uses.id }, lock: false)
        CompactionReviewApplier::RelationRetypeDependency.swap!(swap[:relation], swap[:library], swap[:project])
      end
      swapped = MemoryRelation.find_by!(from_entity_id: app.id, to_entity_id: library.id, relation_type: "depends_on")
      expect(ReviewPolicies::DanglingCheck.reason(target.reload)).to be_nil

      expect(apply(target)[:message]).to start_with("'SynthLib' part_of 'SynthApp' was swapped (##{swapped.id}); ended 'SynthApp' depends_on")
      expect(swapped.reload).to be_ended
      expect(ReviewPolicies::DanglingCheck.reason(target.reload)).to eq("relation ##{uses.id} gone")
    end
  end

  it "can be dismissed and snoozed like any row, and refuses an edit" do
    expect(CompactionReviewService.snooze(row.row_uuid)).to include(success: true)
    expect(CompactionReviewService.restore(row.row_uuid)).to include(success: true)
    expect(CompactionReviewService.dismiss(row.row_uuid, reason: "still used")).to include(success: true)
    expect(CompactionReviewService.suppressed?("relation_review", row.payload)).to be(true)
    expect(CompactionReviewService.edit_item(row.row_uuid, { relation_id: 1 }))
      .to eq(success: false, error: "Validation failed: Relation review rows can't be edited; dismiss or snooze them")
  end

  describe "never applied in bulk" do
    it "is a destructive kind: refused by an auto-apply policy, excluded from group and bulk apply" do
      expect(ReviewRowClassifier::DESTRUCTIVE_KINDS).to include("relation_review")
      policy = ReviewPolicies::AutoApplyRelationships.new
      allow(policy).to receive_messages(enabled?: true, eligible: MaintenanceReportRow.where(id: row.id))
      expect(policy.call).to include("acted" => 0, "refused" => 1)

      preview = ReviewGroupActions.preview(group_key: row.group_key, op: "apply")
      expect(preview[:excluded]).to contain_exactly(include(row_uuid: row.row_uuid))
      expect(CompactionReviewService.bulk_apply([ row.row_uuid ])[:message]).to include("1 skipped (not bulk-applicable")
      expect(row.reload.status).to eq("active")
      expect(uses.reload).to be_active
    end
  end

  describe "Dangling policy" do
    def dangling = ReviewPolicies::DanglingCheck.reason(row.reload)

    it "keeps a live row, and dismisses one whose relation is ended or gone or whose fact is inactive" do
      expect(dangling).to be_nil

      RelationLifecycle.end!(uses, reason: "ended by hand")
      expect(dangling).to eq("relation ##{uses.id} ended")
      ReviewPolicies::Dangling.new.call
      expect(row.reload).to have_attributes(status: "dismissed", resolution_reason: "dangling: relation ##{uses.id} ended")
    end

    it "dismisses a row whose fact is no longer active, or whose relation is gone" do
      target = row
      fact.mark_obsolete!(reason: "synthetic retire")
      expect(ReviewPolicies::DanglingCheck.reason(target.reload)).to eq("observation ##{fact.id} gone or no longer active")

      uses.destroy!
      expect(ReviewPolicies::DanglingCheck.reason(target.reload)).to eq("relation ##{uses.id} gone")
    end
  end
end
