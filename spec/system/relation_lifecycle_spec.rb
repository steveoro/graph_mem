# frozen_string_literal: true

require "rails_helper"

# Relation lifecycle, R2-3, in a browser (synthetic data): Explore's Show ended relations (dashed),
# the entity panel's End… and Reactivate, and the Review card's End the relation….
RSpec.describe "Relation lifecycle", type: :system do
  let!(:project) { fs_project!("SynthApp") }
  let!(:library) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Gem") }
  let!(:uses) { MemoryRelation.create!(from_entity: project, to_entity: library, relation_type: "depends_on") }
  let!(:uses_parser) { MemoryRelation.create!(from_entity: project, to_entity: parser, relation_type: "depends_on") }

  before do
    ENV["OPERATOR_USERNAME"] = OperatorAuthHelpers::TEST_OPERATOR_USERNAME
    ENV["OPERATOR_PASSWORD"] = OperatorAuthHelpers::TEST_OPERATOR_PASSWORD
    sign_in_through_form
    expect(page).to have_current_path(root_path, wait: 5)
  end

  def edge_style(relation, property)
    evaluate_script(explore_js("ctrl.cy.getElementById('r#{relation.id}').style(#{property.to_json})"))
  end

  it "draws ended relations dashed only when Show ended relations is on, and keeps it in the URL" do
    RelationLifecycle.end!(uses, reason: "SynthLib was replaced by SynthParser")

    visit explore_path(entity_id: project.id)
    wait_for_nodes(2)
    expect(evaluate_script(explore_js("ctrl.cy.edges().map(e => e.data('relation_id'))"))).to eq([ uses_parser.id ])

    check "Show ended relations"
    wait_for_nodes(3)
    expect(page).to have_current_path("#{explore_path}?entity_id=#{project.id}&ended=1")
    expect(edge_style(uses, "line-style")).to eq("dashed")
    expect(edge_style(uses_parser, "line-style")).to eq("solid")

    visit explore_path(entity_id: project.id, ended: 1)
    wait_for_nodes(3)
    expect(page).to have_checked_field("Show ended relations")
    expect(csp_console_errors).to be_empty
  end

  it "ends a relation from the panel, then reactivates it" do
    visit explore_path(entity_id: project.id)
    wait_for_nodes(3)
    execute_script(explore_js("ctrl.select(#{project.id.to_s.to_json})"))

    within("turbo-frame#entity-panel [data-relation-id='#{uses.id}']") do
      find("[data-testid='entity-panel-end-relation'] summary").click
      fill_in "Why it ended", with: "SynthLib was replaced by SynthParser"
      fill_in "Valid until (optional)", with: Date.new(2026, 3, 31)
      click_button "End the relation"
    end

    expect(page).to have_css("#toasts .ui-toast--undo", text: "Ended 'SynthApp depends_on SynthLib'.")
    within("turbo-frame#entity-panel [data-testid='entity-panel-ended']") do
      expect(page).to have_text("Ended relations (1)")
      expect(page).to have_text("ended #{Date.current}: SynthLib was replaced by SynthParser")
      expect(page).to have_text("until 2026-03-31")
      click_button "Reactivate"
    end

    expect(page).to have_css("#toasts .ui-toast--undo", text: "Reactivated 'SynthApp depends_on SynthLib'.")
    expect(page).to have_no_css("turbo-frame#entity-panel [data-testid='entity-panel-ended']")
    expect(uses.reload).to have_attributes(status: "active", valid_until: nil)
    expect(csp_console_errors).to be_empty
  end

  it "ends the relation of a relation_review row from its card, after the confirm card" do
    fact = fs_observe!(project, "SynthApp replaced SynthLib with SynthParser.")
    item = CompactionReviewApplier::RelationReview.item(MemoryRelation.includes(:from_entity, :to_entity).find(uses.id), fact)
    row = CompactionReviewService.seed_report(report_type: "compaction_review", source: "test", items: [ item ]).sole

    visit review_path(view: "kind")
    wait_for_stimulus
    click_link "Review", exact: true
    find("##{ActionView::RecordIdentifier.dom_id(row)} .review-row__open").click
    within("[data-testid='review-detail-card']") do
      expect(page).to have_text("Replaced by 'SynthApp' depends_on 'SynthParser' (##{uses_parser.id})")
      click_link "End the relation…"
    end
    within("[data-testid='review-preview-card']") { click_button "End the relation" }

    expect(page).to have_css("#toasts .ui-toast", text: "Ended 'SynthApp' depends_on 'SynthLib'")
    expect(uses.reload).to have_attributes(status: "ended", superseded_by_id: uses_parser.id)
    expect(row.reload.status).to eq("approved")
    expect(csp_console_errors).to be_empty
  end
end
