# frozen_string_literal: true

require "rails_helper"

# 1.100.2: "show in graph" links (GraphLinksHelper) wherever a fact or its entity is named, and Explore's
# `observation_id`: Explore opens on the fact's entity with its panel at the fact.
RSpec.describe "Show in graph links", type: :request do
  let!(:gadget) { fs_project!("Gadget Project") }
  let!(:widget) { fs_member!(gadget, "SynthWidget") }
  let!(:old) { fs_observe!(widget, "The SynthWidget server runs on fast-mcp.") }
  let(:helpers) { ApplicationController.helpers }

  def html = Nokogiri::HTML5(response.body)
  def fact_href(observation, entity = widget) = explore_path(entity_id: entity.id, observation_id: observation.id)
  def fact_links(scope = html) = scope.css("[data-testid='fact-graph-link']").map { |link| link["href"] }

  before { sign_in_operator }

  describe "Explore and the entity panel" do
    it "opens Explore on a fact's entity with the panel at the fact, and ignores a fact of another entity or a gone one" do
      get explore_path(observation_id: old.id)

      page = html.at_css("[data-testid='explore-page']")
      expect([ page["data-explore-scope-value"], page["data-explore-entity-id-value"] ]).to eq([ "entity", widget.id.to_s ])
      expect(html.at_css("turbo-frame#entity-panel")["src"]).to eq(entity_panel_path(widget, observation_id: old.id))

      get explore_path(entity_id: gadget.id, observation_id: old.id)
      expect(html.at_css("[data-testid='explore-page']")["data-explore-entity-id-value"]).to eq(gadget.id.to_s)
      expect(html.at_css("turbo-frame#entity-panel")["src"]).to be_nil

      get explore_path(observation_id: MemoryObservation.maximum(:id) + 1000)
      expect(html.at_css("[data-testid='explore-page']")["data-explore-scope-value"]).to eq("root")
    end

    it "opens the panel on the fact's page, obsolete ones shown when it is one, and focuses it" do
      facts = Array.new(EntityPanel::OBSERVATIONS_PER_PAGE + 1) { |index| fs_observe!(widget, "SynthWidget fact #{index}.") }
      facts.each_with_index { |each_fact, index| each_fact.update_columns(trust_score: 0.9 - (index * 0.01)) }
      old.update_columns(trust_score: 0.1)

      get entity_panel_path(widget, observation_id: old.id)

      focused = html.css("[data-testid='entity-panel-observation'][autofocus]")
      expect(focused.map { |item| item["data-observation-id"] }).to eq([ old.id.to_s ])
      expect(focused.first["tabindex"]).to eq("-1")
      expect(focused.first["class"]).to include("entity-panel__observation--focus")
      expect(html.at_css(".entity-panel__pager").text).to include("Previous")

      old.update!(status: "obsolete", obsoleted_at: Time.current)
      get entity_panel_path(widget, observation_id: old.id)
      expect(html.at_css("[data-testid='entity-panel-observation'][autofocus]")["data-observation-id"]).to eq(old.id.to_s)

      get entity_panel_path(gadget, observation_id: old.id)
      expect(html.css("[autofocus]")).to be_empty
    end
  end

  it "links both fact cards of an Outdated by a fact row, and the row line to its fact" do
    FactSupersedeJob.perform_now((fact = fs_fact!(gadget, tags: [ "replaces:fast-mcp" ])).id)
    row = MaintenanceReportRow.find_by!(kind: "fact_supersede")

    get review_row_path(row.row_uuid)
    expect(fact_links(html.at_css("[data-testid='fact-supersede-fact']"))).to eq([ fact_href(fact, gadget) ])
    expect(fact_links(html.at_css("[data-testid='fact-supersede-observation']"))).to eq([ fact_href(old) ])

    get review_group_path(key: row.group_key)
    expect(fact_links(html.at_css("[data-testid='review-row']"))).to eq([ fact_href(old) ])
  end

  it "links a row line without a fact to its entity, and a contradiction's two sides" do
    other = fs_observe!(widget, "The SynthWidget server never runs on fast-mcp.")
    rows = CompactionReviewService.seed_report(report_type: "compaction_review", source: "test", items: [
                                                 { id: SecureRandom.uuid, kind: "orphan_parent", entity_id: widget.id, entity_name: widget.name },
                                                 { id: SecureRandom.uuid, kind: "contradiction", observation_id_1: old.id, observation_id_2: other.id,
                                                   entity_name_1: widget.name, entity_name_2: widget.name }
                                               ])
    orphan, contradiction = rows.sort_by { |row| row.kind == "orphan_parent" ? 0 : 1 }
    orphan.update_column(:anchor_entity_id, widget.id)

    get review_group_path(key: orphan.group_key)
    link = html.at_css("[data-testid='review-row'] [data-testid='entity-graph-link']")
    expect(link["href"]).to eq(explore_path(entity_id: widget.id))

    get review_row_path(contradiction.row_uuid)
    expect(fact_links(html.at_css("[data-testid='contradiction-sides']"))).to eq([ fact_href(old), fact_href(other) ])
  end

  it "links the facts and entities of Find & supersede, a scan review fact and Search's snippets" do
    get review_supersede_path(project_id: gadget.id, q: "fast-mcp")
    row = html.at_css("[data-testid='supersede-row'][data-observation-id='#{old.id}']")
    expect(fact_links(row)).to eq([ fact_href(old) ])
    expect(row.at_css("a.system-link[href='#{explore_path(entity_id: widget.id)}']").text).to eq("SynthWidget")

    scan = CompactionReviewService.seed_report(report_type: "scan_review", source: "test",
                                               items: [ { id: SecureRandom.uuid, kind: "delete_observation", observation_id: old.id, reason: "synthetic" } ]).sole
    get review_row_path(scan.row_uuid)
    expect(fact_links(html.at_css("[data-testid='review-detail-card']"))).to eq([ fact_href(old) ])

    get search_path, params: { q: "SynthWidget", mode: "text" }
    expect(fact_links(html.at_css("[data-testid='search-result'][data-entity-id='#{widget.id}']"))).to eq([ fact_href(old) ])
  end

  it "links a fact's audit log row to the fact, and renders a gone one as plain text" do
    gone = AuditLog.create!(auditable_type: "MemoryObservation", auditable_id: MemoryObservation.maximum(:id) + 1000, action: "delete", changed_fields: {})
    log = AuditLog.where(auditable_type: "MemoryObservation", auditable_id: old.id).last ||
          AuditLog.create!(auditable_type: "MemoryObservation", auditable_id: old.id, action: "create", changed_fields: {})

    get system_audit_log_path

    expect(fact_links(html.at_css("#audit-log-#{log.id}"))).to eq([ fact_href(old) ])
    expect(fact_links(html.at_css("#audit-log-#{gone.id}"))).to be_empty
    expect(html.at_css("#audit-log-#{gone.id}").text).to include("MemoryObservation##{gone.auditable_id}")
  end
end
