# frozen_string_literal: true

require "rails_helper"

# Dream State R3-2, plan items 3 and 4: the Relation vocabulary page's Verbs section (Confirm,
# Change…, Ignore, Suspend, Resume), the new-type path with Map here, the card's and Home's counts.
RSpec.describe "System › Background jobs › Relation vocabulary: verbs", type: :request do
  include ActiveJob::TestHelper

  let!(:step) { MemoryEntity.create!(name: "SynthStep", entity_type: "Step") }
  let!(:fact) { MemoryObservation.create!(memory_entity: step, content: "Set up SynthService for the lookups.") }
  let!(:candidate) do
    RelationVerb.create!(verb: "set up", shape: "knowledge_code", status: "candidate", uses: 4, holders: 3, pairs: 4,
                         type_pairs: { "Step > Service" => 4 }, example_observation_ids: [ fact.id ],
                         suggested_type: "implements", suggested_direction: "to", suggested_similarity: 0.91, suggested_from_verb: "add")
  end

  def html = Nokogiri::HTML(response.body)
  def row(verb, shape = "knowledge_code") = html.at_css("[data-testid='relation-verb'][data-verb='#{verb}'][data-shape='#{shape}']")
  def toast(kind) = html.at_css("[data-testid='toast-#{kind}']")&.text.to_s.squish

  around do |example|
    RelationTypeMapping.reset_canonicalize_cache!
    example.run
  ensure
    RelationTypeMapping.reset_canonicalize_cache!
  end

  before { sign_in_operator }

  it "writes nothing on a GET, and says the seed comes with the next run until a run has written it" do
    candidate.destroy!

    expect { get system_relation_types_path }.not_to change { [ RelationVerb.count, RelationTypeMapping.count, MaintenanceReport.count ] }

    expect(response).to have_http_status(:ok)
    expect(html.at_css("h1").text).to include("Relation vocabulary")
    expect(html.at_css("[data-testid='relation-verbs-unseeded']").text).to include("written by the next dream-state run")
    expect(html.css("[data-testid='relation-verb']")).to be_empty
    expect(RelationVerb.count).to eq(0)
    expect(RelationTypeMapping.count).to eq(0)
  end

  it "lists the verbs by status, a candidate with its counts, examples and suggestion, and writes nothing" do
    RelationVerbSeed.ensure!
    RelationVerb.create!(verb: "graze", shape: "issue_code", uses: 1, holders: 1)

    expect { get system_relation_types_path }.not_to change { [ RelationVerb.count, RelationTypeMapping.count ] }

    expect(response).to have_http_status(:ok)
    expect(html.at_css("[data-testid='relation-verbs-unseeded']")).to be_nil
    waiting = row("set up")
    expect(waiting["data-status"]).to eq("candidate")
    expect(waiting.text.squish).to include("4 uses, 3 holders, 4 pairs (100% of its uses)", "Step > Service 4",
                                           "Suggested: code implements knowledge", "like add (0.91)")
    expect(waiting.at_css("[data-testid='relation-verb-examples']").text).to include("SynthStep", "Set up SynthService for the lookups.")
    expect(waiting.at_css("[data-testid='btn-confirm-relation-verb']")).to be_present
    expect(waiting.at_css("[data-testid='btn-ignore-relation-verb']")).to be_present
    expect(row("add")["data-status"]).to eq("confirmed")
    expect(row("add").at_css("[data-testid='btn-suspend-relation-verb']")).to be_present
    expect(html.at_css("[data-testid='relation-verbs-counting-details']").text).to include("graze")
    expect(row("graze", "issue_code").css("form, a.ui-btn")).to be_empty
  end

  it "confirms, ignores, suspends and resumes, and writes no edge" do
    relations = MemoryRelation.count

    post system_confirm_relation_verb_path(candidate)
    follow_redirect!
    expect(toast("notice")).to include("set up (knowledge → code) is confirmed as implements.")
    expect(candidate.reload).to have_attributes(status: "confirmed", relation_type: "implements", direction: "to")

    post system_suspend_relation_verb_path(candidate)
    expect(candidate.reload.status).to eq("suspended")
    post system_resume_relation_verb_path(candidate)
    expect(candidate.reload).to have_attributes(status: "confirmed", resumed_at: be_present)
    post system_resume_relation_verb_path(candidate)
    follow_redirect!
    expect(toast("alert")).to include("changed meanwhile")
    expect(MemoryRelation.count).to eq(relations)
  end

  # 1.100.2: a confirmed or suspended verb that isn't a seed verb can be ignored; the confirm says what stays.
  # An ignored verb comes back through Change….
  it "offers Ignore on confirmed and suspended learned verbs, never on a seed verb, and Change… on an ignored one" do
    RelationVerbSeed.ensure!
    candidate.update!(status: "confirmed", relation_type: "implements", direction: "to")
    RelationVerb.create!(verb: "wire", shape: "knowledge_code", status: "suspended", relation_type: "implements", direction: "to")
    RelationVerb.create!(verb: "graze", shape: "issue_code", status: "ignored", uses: 2, holders: 2)
    RelationVerb.find_by!(verb: "fix", shape: "knowledge_issue").update!(status: "suspended")

    get system_relation_types_path

    ignore = row("set up").at_css("[data-testid='btn-ignore-relation-verb']")
    expect(ignore).to be_present
    expect(ignore["data-turbo-confirm"]).to include("Ignore set up (knowledge → code)?", "implements", "edges it already wrote stay")
    expect(row("wire").at_css("[data-testid='btn-ignore-relation-verb']")).to be_present
    expect(row("add").at_css("[data-testid='btn-ignore-relation-verb']")).to be_nil
    expect(row("fix", "knowledge_issue").at_css("[data-testid='btn-ignore-relation-verb']")).to be_nil
    expect(row("fix", "knowledge_issue").at_css("[data-testid='btn-resume-relation-verb']")).to be_present
    ignored = row("graze", "issue_code")
    expect(ignored["data-status"]).to eq("ignored")
    expect(ignored.at_css("[data-testid='btn-change-relation-verb']")["href"]).to eq(system_edit_relation_verb_path(RelationVerb.find_by!(verb: "graze")))
  end

  it "ignores a confirmed learned verb, keeps the edges it wrote, refuses a seed verb, and maps it again from Change…" do
    RelationVerbSeed.ensure!
    candidate.update!(status: "confirmed", relation_type: "implements", direction: "to")
    service = MemoryEntity.create!(name: "SynthService", entity_type: "Service")
    edge = MemoryRelation.create!(from_entity: service, to_entity: step, relation_type: "implements")

    post system_ignore_relation_verb_path(candidate)
    follow_redirect!

    expect(toast("notice")).to include("set up (knowledge → code) is ignored")
    expect(candidate.reload).to have_attributes(status: "ignored", relation_type: nil, direction: nil)
    expect(MemoryRelation.exists?(edge.id)).to be(true)

    seed = RelationVerb.find_by!(verb: "add", shape: "knowledge_code")
    post system_ignore_relation_verb_path(seed)
    follow_redirect!
    expect(toast("alert")).to include("add (knowledge → code) is a seed verb")
    expect(seed.reload.status).to eq("confirmed")

    patch system_relation_verb_path(candidate), params: { relation_type: "depends_on", direction: "from" }
    follow_redirect!
    expect(toast("notice")).to include("set up (knowledge → code) is confirmed as depends_on.")
    expect(candidate.reload).to have_attributes(status: "confirmed", relation_type: "depends_on", direction: "from")
  end

  it "changes the mapping from Change…, nearest types first, never offering part_of or relates_to" do
    get system_edit_relation_verb_path(candidate)

    expect(response).to have_http_status(:ok)
    options = html.css("#relation_verb_type option").map(&:text)
    expect(options).to match_array(RelationVocabulary.types - %w[part_of relates_to])
    expect(options).not_to include("part_of", "relates_to")
    expect(html.at_css("#relation_verb_type option[selected]").text).to eq("implements")

    patch system_relation_verb_path(candidate), params: { relation_type: "depends_on", direction: "from" }

    expect(response).to redirect_to(system_relation_types_path(anchor: "relation-verbs"))
    expect(candidate.reload).to have_attributes(status: "confirmed", relation_type: "depends_on", direction: "from")
  end

  # 1.100.2: the two radios read by role, so they differ even when both ends of the shape have the same class; the
  # shape (or the one type pair) stays as a hint, and an example fact under the legend names the two ends.
  it "labels Change…'s directions by role, with the type pair as a hint and an example fact naming both ends" do
    service = MemoryEntity.create!(name: "SynthService", entity_type: "Service")
    MaintenanceReport.create!(report_type: RelationDiscoveryRun::REPORT_TYPE,
                              data: { "source_ref" => 1, "finished_at" => Time.current.iso8601,
                                      "candidates" => [ [ step.id, service.id, fact.id, "set up", "knowledge_code" ] ] })

    get system_edit_relation_verb_path(candidate)

    fieldsets = html.css("[data-testid='relation-verb-edit'] fieldset")
    expect(fieldsets.size).to eq(2)
    fieldsets.each do |fieldset|
      expect(fieldset.css("label").map { |label| label.text.squish })
        .to eq([ "the fact's entity → the entity it names (Step → Service)", "the entity it names → the fact's entity (Service → Step)" ])
      expect(fieldset.at_css("[data-testid='relation-verb-example']").text.squish)
        .to eq("In “Set up SynthService for the lookups.”, the fact's entity is SynthStep and the entity it names is SynthService.")
    end
  end

  it "keeps the two directions apart when both ends have the same class, with the shape as the hint" do
    work = RelationVerb.create!(verb: "unblock", shape: "knowledge_knowledge", status: "candidate", uses: 4, holders: 3,
                                type_pairs: { "Step > Task" => 2, "Task > Step" => 2 }, example_observation_ids: [ fact.id ])

    get system_edit_relation_verb_path(work)

    labels = html.css("[data-testid='relation-verb-edit'] fieldset").first.css("label").map { |label| label.text.squish }
    expect(labels).to eq([ "the fact's entity → the entity it names (knowledge → knowledge)",
                           "the entity it names → the fact's entity (knowledge → knowledge)" ])
    expect(labels.uniq.size).to eq(2)
    expect(html.at_css("[data-testid='relation-verb-example']").text.squish).to eq("In “Set up SynthService for the lookups.”, the fact's entity is SynthStep.")
  end

  it "creates a new type with its gloss, then lists the unmapped types spelled near it with Map here" do
    near = MemoryRelation.create!(from_entity: step, to_entity: MemoryEntity.create!(name: "SynthService", entity_type: "Service"),
                                  relation_type: "synth_placeholder")
    near.update_column(:relation_type, "synth_set_up")

    patch system_relation_verb_path(candidate), params: { new_type: "Synth Sets Up", gloss: "a work item sets up code", direction: "from" }

    expect(response).to redirect_to(system_relation_types_path(created: "synth_sets_up", anchor: "map-here"))
    expect(RelationVocabulary.learned).to include("synth_sets_up" => "a work item sets up code")
    expect(candidate.reload.relation_type).to eq("synth_sets_up")
    follow_redirect!
    map_here = html.at_css("[data-testid='map-here']")
    expect(map_here.text).to include("New type: synth_sets_up", "a work item sets up code")
    expect(map_here.at_css("[data-testid='map-here-type'][data-type='synth_set_up']")).to be_present

    post system_map_relation_type_path, params: { type: "synth_set_up", canonical_type: "synth_sets_up", created: "synth_sets_up" }

    expect(response).to redirect_to(system_relation_types_path(created: "synth_sets_up"))
    expect(RelationTypeMapping.find_by(variant: "synth_set_up").canonical_type).to eq("synth_sets_up")
  end

  it "refuses part_of, relates_to and their variants as a verb's relation (answer 31)" do
    candidate.update!(suggested_type: "part_of")
    post system_confirm_relation_verb_path(candidate)
    follow_redirect!
    expect(toast("alert")).to include("A verb can't map to part_of")

    patch system_relation_verb_path(candidate), params: { relation_type: "child_of", direction: "from" }
    expect(response).to redirect_to(system_edit_relation_verb_path(candidate))
    follow_redirect!
    expect(toast("alert")).to include("A verb can't map to child_of")
    expect(candidate.reload).to have_attributes(status: "candidate", relation_type: nil)
  end

  it "sends a refused new type back to Change… with the reason" do
    patch system_relation_verb_path(candidate), params: { new_type: "relates_to", gloss: "anything", direction: "from" }

    expect(response).to redirect_to(system_edit_relation_verb_path(candidate))
    follow_redirect!
    expect(toast("alert")).to include("A verb can't map to relates_to")
    patch system_relation_verb_path(candidate), params: { new_type: "synth_new", gloss: "", direction: "from" }
    follow_redirect!
    expect(toast("alert")).to include("Say what synth_new means in one sentence")
    expect(candidate.reload).to have_attributes(status: "candidate", relation_type: nil)
  end

  it "counts the waiting verbs on the Background jobs card and on Home" do
    RelationVerb.create!(verb: "add", shape: "knowledge_code", status: "suspended", relation_type: "implements", direction: "to")

    get system_jobs_path
    card = html.at_css("[data-testid='relation-types-card']")
    expect(card.at_css("[data-testid='relation-types-verbs']").text.squish).to eq("1 verb to confirm · 1 suspended")
    expect(card.text).to include("Relation vocabulary")

    get home_section_path(:digest)
    line = html.at_css("[data-testid='home-relation-verbs']")
    expect(line.text.squish).to eq("Relation vocabulary: 1 verb to confirm · 1 suspended")
    expect(line.at_css("a")["href"]).to eq(system_relation_types_path(anchor: "relation-verbs"))

    candidate.update!(status: "ignored")
    RelationVerb.where(status: "suspended").delete_all
    get home_section_path(:digest)
    expect(html.at_css("[data-testid='home-relation-verbs']")).to be_nil
  end

  it "answers a guest with 403 on every verb action and changes nothing" do
    enable_guest!
    sign_in_guest

    [ [ :get, system_edit_relation_verb_path(candidate) ], [ :patch, system_relation_verb_path(candidate) ],
      *%w[confirm ignore suspend resume].map { |action| [ :post, send(:"system_#{action}_relation_verb_path", candidate) ] } ].each do |verb, path|
      send(verb, path, params: { relation_type: "solves", direction: "from" })
      expect(response).to have_http_status(:forbidden), path
    end
    expect(candidate.reload.status).to eq("candidate")
  end
end
