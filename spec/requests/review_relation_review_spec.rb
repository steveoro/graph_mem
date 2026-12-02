# frozen_string_literal: true

require "rails_helper"

# Dream State R1c's relation_review card. Since R2-3 it offers End the relation… (the preview, then
# the confirm card) next to Dismiss and Snooze, and the relation cards label an ended relation.
RSpec.describe "Review & Fix › relation_review", type: :request do
  let!(:project) { fs_project!("SynthApp") }
  let!(:library) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Gem") }
  let!(:uses) { MemoryRelation.create!(from_entity: project, to_entity: library, relation_type: "depends_on") }
  let!(:uses_parser) { MemoryRelation.create!(from_entity: project, to_entity: parser, relation_type: "depends_on") }
  let!(:fact) { fs_observe!(project, "SynthApp replaced SynthLib with SynthParser in 2.0.") }
  let!(:row) { seed(uses, fact) }
  let(:turbo) { { "Accept" => "text/vnd.turbo-stream.html" } }

  before { sign_in_operator }

  def seed(relation, removal)
    item = CompactionReviewApplier::RelationReview.item(MemoryRelation.includes(:from_entity, :to_entity).find(relation.id), removal)
    CompactionReviewService.seed_report(report_type: "compaction_review", source: "test", items: [ item ]).sole
  end

  def card = Nokogiri::HTML5.fragment(response.body)

  def labels(node) = node.css("a, button, input[type=submit]").map { |button| (button.text.presence || button["value"]).to_s.squish }

  it "shows the relation, the fact and what ending it does, with End the relation…, Dismiss and Snooze" do
    get review_row_path(row.row_uuid)

    expect(response).to have_http_status(:ok)
    expect(card.at_css("[data-testid='relation-review-summary']").text.squish)
      .to eq("Relation ##{uses.id}: 'SynthApp' depends_on 'SynthLib'. A fact of SynthApp says 'SynthLib' was removed, replaced or dropped.")
    expect(card.css("[data-testid='relation-review-evidence'] li").map { |li| li.text.squish })
      .to eq([ "##{fact.id} on SynthApp: SynthApp replaced SynthLib with SynthParser in 2.0." ])
    expect(card.at_css("[data-testid='relation-review-hint']").text).to start_with("End the relation… when it no longer holds")
    expect(card.css("[data-testid='review-effects'] li").map { |li| li.text.squish }).to include(
      "Ends 'SynthApp' depends_on 'SynthLib' (##{uses.id}): removal fact ##{fact.id} on 'SynthApp': SynthApp replaced SynthLib with SynthParser in 2.0.",
      "Replaced by 'SynthApp' depends_on 'SynthParser' (##{uses_parser.id})"
    )
    expect(labels(card)).to include("End the relation…", "Dismiss", "Snooze 30 days")
  end

  it "ends the relation from the confirm card, linking its replacement" do
    get review_row_preview_path(row.row_uuid)
    expect(card.at_css("h2").text).to start_with("End the relation: SynthApp depends_on SynthLib")
    confirm = card.at_css("[data-testid='preview-confirm']")
    expect(confirm.text.presence || confirm["value"]).to eq("End the relation")

    post review_row_apply_path(row.row_uuid), headers: turbo

    expect(response).to have_http_status(:ok)
    expect(row.reload.status).to eq("approved")
    expect(uses.reload).to have_attributes(status: "ended", superseded_by_id: uses_parser.id)
  end

  it "offers End the relation… on the list row, never in a group apply" do
    get review_group_path(key: row.group_key)
    expect(labels(Nokogiri::HTML5(response.body).at_css("##{ActionView::RecordIdentifier.dom_id(row)} .review-row__actions"))).to include("End the relation…")

    get review_group_preview_path(key: row.group_key, op: "apply")
    expect(response.body).to include("destructive: apply one by one")
    expect(uses.reload).to be_active
  end

  it "shows the scope effect on a library's part_of row" do
    tool = fs_member!(project, "SynthCli", "Tool")
    part_of = MemoryRelation.find_by!(from_entity_id: tool.id, relation_type: "part_of")
    part_of_row = seed(part_of, fs_observe!(project, "SynthApp removed SynthCli."))

    get review_row_path(part_of_row.row_uuid)

    expect(card.at_css("[data-testid='relation-review-scope']").text.squish)
      .to eq("A library's part_of: ending it swaps it into the project's depends_on first. SynthCli leaves SynthApp's scope (it becomes global)")
  end

  it "labels an ended relation on its own card and on a delete_relation card" do
    RelationLifecycle.end!(uses, reason: "SynthLib is gone")
    delete_row = CompactionReviewService.seed_report(report_type: "compaction_review", source: "test",
                                                     items: [ { id: SecureRandom.uuid, kind: "delete_relation", relation_id: uses.id, reason: "synthetic" } ]).sole

    get review_row_path(row.row_uuid)
    expect(card.at_css("[data-testid='relation-review-summary']").text.squish).to end_with("dropped. (ended)")
    expect(card.at_css("[data-testid='relation-review-ended']").text).to eq("The relation is ended since #{Date.current} (Dangling dismisses this row).")

    get review_row_path(delete_row.row_uuid)
    expect(card.text).to include("SynthApp depends_on SynthLib (##{uses.id}) (ended)")
  end

  it "dismisses it" do
    post review_row_dismiss_path(row.row_uuid), headers: turbo

    expect(response).to have_http_status(:ok)
    expect(row.reload.status).to eq("dismissed")
  end
end
