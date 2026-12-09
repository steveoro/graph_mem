# frozen_string_literal: true

require "rails_helper"

# Dream State R3-3a, plan item 5: the digest of the relation links (the Relation vocabulary page's last-pass
# list and its Remove, the Dream State card's line), why a verb was suspended (the page, Home), the review
# card of a mention row, and the refusal to remove a learned type a verb maps to.
RSpec.describe "System › Relation links", type: :request do
  let!(:project) { fs_project!("Synth Project") }
  let!(:step) { fs_member!(project, "SynthStep", "Step") }
  let!(:service) { fs_member!(project, "SynthService", "Service") }

  def html = Nokogiri::HTML(response.body)
  def toast(kind) = html.at_css("[data-testid='toast-#{kind}']")&.text.to_s.squish

  around do |example|
    RelationTypeMapping.reset_canonicalize_cache!
    example.run
  ensure
    RelationTypeMapping.reset_canonicalize_cache!
    AppSettings.where(var: "relation_links_auto_apply").delete_all
  end

  before { sign_in_operator }

  # A run that wrote SynthService implements SynthStep from the fact "Added SynthService …".
  def written!
    RelationVerbSeed.ensure!
    AppSettings.relation_links_auto_apply = true
    run = CompactionRun.create!(status: "completed", phase: "relationship_discovery", stats: {}, started_at: Time.current)
    fact = fs_observe!(step, "Added SynthService to cache the lookups.")
    MaintenanceReport.create!(report_type: RelationDiscoveryRun::REPORT_TYPE,
                              data: { "source_ref" => run.id, "finished_at" => Time.current.iso8601, "holders" => 1, "skips" => {}, "verbs" => {},
                                      "candidates" => [ [ step.id, service.id, fact.id, "add", "knowledge_code" ] ] })
    RelationLinkWriter.call(run)
    MemoryRelation.find_by!(relation_type: "implements")
  end

  it "lists the last run's edges with their verb and fact, and Remove deletes one as a revert" do
    edge = written!

    expect { get system_relation_types_path }.not_to(change { [ MemoryRelation.count, ChangeSet.count ] })
    section = html.at_css("[data-testid='relation-links']")
    expect(section.at_css("#relation-links-title").text.squish).to start_with("Last pass that wrote links (")
    expect(section.at_css("[data-testid='relation-links-summary']").text.squish).to start_with("1 relation link: add 1. Undo on Activity")
    link = section.at_css("[data-testid='relation-link'][data-relation-id='#{edge.id}']")
    expect(link.text.squish).to include("add", "SynthService implements SynthStep", "Added SynthService to cache the lookups.")

    delete system_relation_link_path(edge)

    expect(response).to redirect_to(system_relation_types_path(anchor: "relation-links"))
    expect(MemoryRelation.exists?(edge.id)).to be(false)
    expect(ChangeSet.find_by!(kind: "explore.relation_remove").actor).to start_with("operator:")
    expect(RelationLinkReverts.call).to include("reverted" => 1, "suppressed" => 1)
    get system_relation_types_path
    expect(html.at_css("[data-testid='relation-links']").text).to include("None of its edges is left.")
  end

  it "shows the pass on the Dream State card, and why a verb was suspended on the page and on Home" do
    written!
    RelationVerb.find_by!(verb: "add", shape: "knowledge_code").update!(status: "suspended", applied_count: 30, reverted_count: 6)

    get system_jobs_path
    expect(html.at_css("[data-testid='compaction-relation-links']").text.squish).to match(/\ALast links written .+: 1 relation link: add 1\. Activity\z/)

    get system_relation_types_path
    expect(html.at_css("[data-testid='relation-verb-suspended-why']").text.squish)
      .to eq("Suspended: 6 of 30 of its edges removed. No edge is written for it.")

    get home_section_path(:digest)
    expect(html.at_css("[data-testid='home-relation-verbs-why']").text.squish).to eq("(add (knowledge → code): 6 of 30 removed)")
  end

  it "offers a mention row's mappings first on its review card" do
    RelationVerbSeed.ensure!
    row = CompactionReviewService.seed_report(report_type: "compaction_review", source: "compaction_run", items: [ {
      kind: "relationship_proposal", rule: "mention", from_entity_id: service.id, to_entity_id: step.id, relation_type: "implements",
      confidence_band: "medium", score: 0, explanation: "Confirmed verbs give different relations for this pair.",
      evidence: { mappings: [
        { verb: "add", relation_type: "implements", from_entity_id: service.id, to_entity_id: step.id },
        { verb: "refactor", relation_type: "modifies", from_entity_id: step.id, to_entity_id: service.id }
      ] }
    } ]).sole

    get review_row_path(row.row_uuid)

    options = html.css("select[name='relation_type'] option")
    expect(options.first(2).map { |option| [ option.text, option["value"] ] })
      .to eq([ [ "SynthService implements SynthStep (add)", "mapping:0" ], [ "SynthStep modifies SynthService (refactor)", "mapping:1" ] ])
    expect(options.map { |option| option["value"] }).not_to include("implements", "modifies")
    expect(options.map { |option| option["value"] }).to include("depends_on")
  end

  it "writes the reading chosen on the card, its direction included, when two readings share a type" do
    RelationVerbSeed.ensure!
    AppSettings.relation_links_auto_apply = true
    task_a = fs_member!(project, "SynthTaskA", "Task")
    task_b = fs_member!(project, "SynthTaskB", "Task")
    run = CompactionRun.create!(status: "completed", phase: "relationship_discovery", stats: {}, started_at: Time.current)
    MaintenanceReport.create!(report_type: RelationDiscoveryRun::REPORT_TYPE, data: {
      "source_ref" => run.id, "finished_at" => Time.current.iso8601, "holders" => 2, "skips" => {}, "verbs" => {},
      "candidates" => [ [ task_a.id, task_b.id, fs_observe!(task_a, "Needs SynthTaskB first.").id, "need", "knowledge_knowledge" ],
                        [ task_b.id, task_a.id, fs_observe!(task_b, "Requires SynthTaskA first.").id, "require", "knowledge_knowledge" ] ]
    })
    RelationLinkWriter.call(run)
    row = MaintenanceReportRow.find_by!(kind: "relationship_proposal")
    second = row.payload["evidence"]["mappings"].index { |m| m["from_entity_id"] == task_b.id }

    get review_row_path(row.row_uuid)
    options = html.css("select[name='relation_type'] option")
    expect(options.first(2).map { |option| [ option.text, option["value"] ] })
      .to eq([ [ "SynthTaskA depends_on SynthTaskB (need)", "mapping:0" ], [ "SynthTaskB depends_on SynthTaskA (require)", "mapping:1" ] ])
    expect(html.at_css("select[name='relation_type'] option[selected]")["value"]).to eq("mapping:0")
    expect(options.map { |option| option["value"] }).not_to include("depends_on")

    card = { relation_type: "mapping:#{second}", from_id: task_a.id, to_id: task_b.id } # the entity fields post the row's ends
    get review_row_preview_path(row.row_uuid), params: card
    expect(response.body).to include("Creates &#39;SynthTaskB&#39; depends_on &#39;SynthTaskA&#39;")
    post review_row_apply_path(row.row_uuid), params: card

    expect(MemoryRelation.where(relation_type: "depends_on", from_entity_id: [ task_a.id, task_b.id ], to_entity_id: [ task_a.id, task_b.id ])
                         .pluck(:from_entity_id, :to_entity_id)).to eq([ [ task_b.id, task_a.id ] ])
    expect(row.reload.status).to eq("approved")
  end

  it "refuses to remove a learned type's accepted row while a verb maps to it" do
    RelationVerbSeed.ensure!
    mapping = RelationTypeMapping.find_by!(variant: "modifies")

    delete system_relation_type_mapping_path(mapping)

    follow_redirect!
    expect(toast(:alert)).to include("modifies is the relation of a verb on this page: Change… that verb to another type first.")
    expect(RelationTypeMapping.exists?(mapping.id)).to be(true)

    RelationVerb.where(relation_type: "modifies").delete_all
    delete system_relation_type_mapping_path(mapping)
    expect(RelationTypeMapping.exists?(mapping.id)).to be(false)
  end
end
