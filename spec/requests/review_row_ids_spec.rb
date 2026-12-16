# frozen_string_literal: true

require "rails_helper"

# 1.100.2: every Review & Fix row shows its id (#939), small, muted and selectable, on its line, in the detail
# pane, the confirm cards, the done line and Resolved; the search box finds a row by `#939` or `939`.
RSpec.describe "Review & Fix: row ids", type: :request do
  let!(:widget) { MemoryEntity.create!(name: "SynthWidget", entity_type: "Component") }
  let!(:beta) { MemoryEntity.create!(name: "SynthBeta", entity_type: "Component") }
  let(:turbo) { { "Accept" => "text/vnd.turbo-stream.html" } }

  def seed(*items)
    CompactionReviewService.seed_report(report_type: "compaction_review", source: "test",
                                        items: items.map { |item| item.merge(id: SecureRandom.uuid) })
  end

  def proposal(from = widget, to = beta, band: "high")
    seed({ kind: "relationship_proposal", from_entity_id: from.id, to_entity_id: to.id, relation_type: "depends_on",
           confidence_band: band, score: 14 }).sole
  end

  def html = Nokogiri::HTML5(response.body)
  def ids(scope = html) = scope.css("[data-testid='review-row-id']").map { |node| node.text.squish }

  before { sign_in_operator }

  it "shows the id on a group's row lines, in the detail pane and on the confirm card" do
    row = proposal

    get review_group_path(key: row.group_key)
    expect(ids(html.at_css("[data-testid='review-row']"))).to eq([ "##{row.id}" ])

    get review_row_path(row.row_uuid)
    expect(ids(html.at_css("[data-testid='review-detail-card'] header"))).to eq([ "##{row.id}" ])

    get review_row_preview_path(row.row_uuid)
    expect(ids(html.at_css("[data-testid='review-preview-card'] h2"))).to eq([ "##{row.id}" ])
  end

  it "lists the ids a group confirm card includes and leaves out" do
    row = proposal
    other = seed({ kind: "relationship_proposal", from_entity_id: beta.id, to_entity_id: widget.id, relation_type: "depends_on",
                   confidence_band: "low", confidence: 0.1, score: 2 }).sole
    other.update_columns(group_key: row.group_key, confidence: 0.1)

    get review_group_preview_path(key: row.group_key, op: "apply", min_confidence: ReviewDigest::HIGH_CONFIDENCE)

    card = html.at_css("[data-testid='group-preview-card']")
    expect(ids(card.at_css("[data-testid='group-preview-included']"))).to eq([ "##{row.id}" ])
    expect(ids(card.at_css("details"))).to eq([ "##{other.id}" ])
  end

  it "names the row on the done line, and in Resolved" do
    row = proposal

    post review_row_dismiss_path(row.row_uuid), headers: turbo
    done = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[target='review-detail'] template")
    expect(Nokogiri::HTML5.fragment(done.inner_html).at_css("[data-testid='review-detail-done']").text.squish)
      .to eq("##{row.id} Done. Pick the next suggestion.")

    get review_path(view: "resolved")
    expect(ids(html.at_css("[data-testid='resolved-row']"))).to eq([ "##{row.id}" ])
  end

  it "finds a row by #id or bare id, first, and nothing else for an id no row has" do
    first = proposal
    row = proposal(beta, widget)

    [ "##{row.id}", row.id.to_s, " ##{row.id} " ].each do |query|
      get review_path(q: query)
      expect(html.css("[data-testid='review-row']").first["data-row-uuid"]).to eq(row.row_uuid), query
    end
    get review_path(q: "##{first.id}")
    expect(html.css("[data-testid='review-row']").map { |node| node["data-row-uuid"] }).to eq([ first.row_uuid ])
    get review_path(q: "##{MaintenanceReportRow.maximum(:id) + 1000}")
    expect(html.css("[data-testid='review-row']")).to be_empty
  end
end
