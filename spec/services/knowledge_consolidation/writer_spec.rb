# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1a: what one batch's answer writes, in one transaction: the pass's own assignments, the kind and
# the state row.
RSpec.describe KnowledgeConsolidation::Writer do
  let(:app) { fs_project!("SynthApp") }
  let(:billing) { fs_member!(app, "SynthBilling") }
  let(:match) { TopicLabelMatch.new(project_id: app.id, cloud_capable: false) }
  let(:labeller) { KnowledgeConsolidation::Labeller.new(app, match) }
  let(:writer) { described_class.new(project_id: app.id, match: match) }

  before { TopicLabelSeed.ensure! }

  def write(batch, entries)
    answer = KnowledgeConsolidation::Answer.parse(entries.transform_keys(&:to_s).to_json, batch.ids, facts: batch.facts)
    answer.resolve!(name_keys: labeller.name_keys, match: match) if batch.facts
    writer.write!(batch, answer)
  end

  it "stores the answer's labels and kind, a new theme as a counting learned label of the project" do
    fact = fs_observe!(billing, "Failed charges retry three times.")

    counts = write(labeller.fact_batches.sole, fact.id => { aspects: [ "implementation" ], themes: [ "retry policy", "background jobs" ], kind: "rule" })

    expect(kc_labels(fact)).to eq([ "background job", "implementation", "retry policy" ])
    expect(TopicLabel.find_by!(key: "retry policy")).to have_attributes(status: "counting", source: "learned", own_project_ids: [ app.id ])
    expect(ConsolidationFact.find_by!(memory_observation: fact)).to have_attributes(kind: "rule", attempts: 0, content_sha: KnowledgeConsolidation.sha(fact.content))
    expect(counts).to include("facts" => 1, "assignments" => 3, "new_labels" => 1)
  end

  it "gives the fact the row an agent's write made for a theme while the answer was asked, and counts it as no new label" do
    fact = fs_observe!(billing, "Failed charges retry three times.")
    batch = labeller.fact_batches.sole
    made = TopicLabel.create!(label: "retry policy", label_group: "theme", status: "counting", source: "agent", own_project_ids: [ app.id ])

    counts = write(batch, fact.id => { aspects: [ "implementation" ], themes: [ "retry policies" ], kind: "rule" })

    expect(kc_labels(fact)).to eq([ "implementation", "retry policy" ])
    expect(made.reload).to have_attributes(source: "agent", status: "counting")
    expect(counts).to include("assignments" => 2).and exclude("new_labels")
  end

  it "makes an experience fact a work log, and the fix side of an agent's or operator's link a fix, whatever the answer says" do
    issue = fs_observe!(billing, "Invoices skipped a number.")
    logged = fs_observe!(billing, "Moved the numbering after the charge.", perspective: "experience")
    by_agent = fs_observe!(billing, "Numbering now follows the charge.")
    by_pass = fs_observe!(billing, "A failed charge takes no number.")
    FactResolution.create!(issue_observation: issue, fix_observation: logged, source: "operator")
    FactResolution.create!(issue_observation: issue, fix_observation: by_agent, source: "agent")
    FactResolution.create!(issue_observation: issue, fix_observation: by_pass, source: "pass")

    write(labeller.fact_batches.sole, [ issue, logged, by_agent, by_pass ].to_h { |fact| [ fact.id, { aspects: [ "implementation" ], kind: "rule" } ] })

    kinds = ConsolidationFact.where(memory_observation_id: [ issue, logged, by_agent, by_pass ].map(&:id)).pluck(:memory_observation_id, :kind).to_h
    expect(kinds).to eq(issue.id => "rule", logged.id => "work_log", by_agent.id => "fix", by_pass.id => "rule")
  end

  it "asks a changed text again: replaces its pass labels, keeps the operator's and agents', and clears resolutions_checked_at" do
    fact = fs_observe!(billing, "Invoices are numbered per year.")
    write(labeller.fact_batches.sole, fact.id => { aspects: [ "implementation" ], themes: [ "invoice numbering" ], kind: "rule" })
    kc_assign!(fact, "ledger", source: "operator")
    kc_assign!(fact, "audit trail", source: "agent")
    ConsolidationFact.find_by!(memory_observation: fact).update!(resolutions_checked_at: Time.current)

    fact.update!(content: "Invoices are numbered per year and per series.")
    fresh = KnowledgeConsolidation::Labeller.new(app, match.reload!)
    batch = fresh.fact_batches.sole
    expect(batch.retried).to be(false)
    write(batch, fact.id => { aspects: [ "data model" ], themes: [ "ledger", "invoice series" ], kind: "decision" })

    expect(TopicAssignment.where(memory_observation: fact).includes(:topic_label).map { |row| [ row.topic_label.label, row.source ] })
      .to contain_exactly([ "data model", "pass" ], [ "invoice series", "pass" ], [ "ledger", "operator" ], [ "audit trail", "agent" ])
    expect(ConsolidationFact.find_by!(memory_observation: fact)).to have_attributes(kind: "decision", resolutions_checked_at: nil)
  end

  it "counts an attempt for a fact the answer left out, and stamps it with no labels after 3" do
    asked = fs_observe!(billing, "Invoices are numbered per year.")
    left = fs_observe!(billing, "The ledger closes monthly.")
    kc_assign!(left, "ledger close", source: "pass")
    ConsolidationFact.create!(memory_observation: left, content_sha: KnowledgeConsolidation.sha("An older text."), classified_at: 1.day.ago)

    write(labeller.fact_batches.sole, asked.id => { aspects: [ "implementation" ], kind: "rule" })
    expect(ConsolidationFact.find_by!(memory_observation: left)).to have_attributes(attempts: 1, classified_at: nil)

    2.times do
      batch = KnowledgeConsolidation::Labeller.new(app, match).fact_batches.sole
      expect(batch).to have_attributes(ids: [ left.id ], retried: true)
      writer.attempt!(batch)
    end
    expect(ConsolidationFact.find_by!(memory_observation: left)).to have_attributes(attempts: 3, kind: nil, classified_at: be_present)
    expect(kc_labels(left)).to eq([])
    expect(KnowledgeConsolidation::Labeller.new(app, match).fact_batches).to eq([])
  end

  it "writes no second row for a label the operator or an agent already gave" do
    fact = fs_observe!(billing, "Specs build records with randomized factories.")
    kc_assign!(fact, "testing", source: "operator")
    kc_assign!(fact, "factory", source: "agent")

    write(labeller.fact_batches.sole, fact.id => { aspects: [ "testing" ], themes: [ "factories" ], kind: "rule" })

    expect(TopicAssignment.where(memory_observation: fact).pluck(:source)).to contain_exactly("operator", "agent")
  end

  it "skips a fact deleted or edited between the prompt and the write" do
    edited = fs_observe!(billing, "Invoices are numbered per year.")
    deleted = fs_observe!(billing, "The ledger closes monthly.")
    batch = labeller.fact_batches.sole
    edited.update!(content: "Invoices are numbered per series.")
    MemoryObservation.where(id: deleted.id).delete_all

    counts = write(batch, edited.id => { aspects: [ "implementation" ], kind: "rule" }, deleted.id => { aspects: [ "implementation" ], kind: "rule" })

    expect(counts).to include("changed" => 2)
    expect(TopicAssignment.count).to eq(0)
    expect(ConsolidationFact.count).to eq(0)
  end

  it "stores an entity's aspects only, and never a neighbour's label" do
    billing
    controller = fs_member!(app, "SynthController")
    layout = fs_member!(app, "SynthLayout")
    MemoryRelation.create!(from_entity: controller, to_entity: layout, relation_type: "governs")
    kc_assign!(controller, "view", source: "operator")
    batch = labeller.entity_batches.sole
    expect(labeller.prompt(batch).to_s).to include("\"labels\":[\"view\"]")

    write(batch, layout.id => { aspects: [ "implementation" ], themes: [ "view" ] }, billing.id => { aspects: [] })

    expect(kc_labels(layout)).to eq([ "implementation" ])
    expect(kc_labels(billing)).to eq([])
    expect(ConsolidationEntity.where(memory_entity_id: [ layout.id, billing.id ]).where.not(classified_at: nil).count).to eq(2)
  end
end
