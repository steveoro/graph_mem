# frozen_string_literal: true

require "rails_helper"

# Dream State R3-2, plan item 3: the operator's answers for a verb; none writes an edge.
RSpec.describe RelationVerbDecision do
  let(:candidate) do
    RelationVerb.create!(verb: "set up", shape: "knowledge_code", status: "candidate", uses: 4, holders: 3, suggested_type: "implements",
                         suggested_direction: "to")
  end

  it "confirms a candidate with its suggestion and stamps who did it" do
    result = Current.set(actor: "operator:synth") { described_class.confirm(candidate) }

    expect(result).to have_attributes(ok: true, key: :confirmed)
    expect(candidate.reload).to have_attributes(status: "confirmed", relation_type: "implements", direction: "to", confirmed_by: "operator:synth")
    expect(described_class.confirm(candidate).key).to eq(:wrong_status)
  end

  it "changes the mapping, to a new type with its gloss too, and keeps a confirmed verb's status" do
    expect(described_class.change(candidate, relation_type: "depends_on", direction: "from")).to have_attributes(ok: true, key: :confirmed)
    expect(described_class.change(candidate, relation_type: nil, direction: "from", new_type: "Synth Sets", gloss: "a work item sets up code"))
      .to have_attributes(ok: true, key: :changed)
    expect(candidate.reload).to have_attributes(status: "confirmed", relation_type: "synth_sets", direction: "from")
    expect(described_class.change(candidate, relation_type: nil, direction: "from", new_type: "part_of", gloss: "owns").key).to eq(:refused_type)
    expect(described_class.change(candidate, relation_type: "synth_nothing", direction: "from").key).to eq(:unknown_type)
    expect(described_class.change(candidate, relation_type: "solves", direction: "sideways").key).to eq(:bad_direction)
    expect(candidate.reload.relation_type).to eq("synth_sets")
  end

  # Answer 31: ownership stays with agents, the scan and the orphan phase; relates_to isn't a relation.
  it "refuses part_of, a variant of it and relates_to, by confirm and by change" do
    RelationTypeDecision.map("synth_owned_by", "part_of")
    refused = [ "part_of", GraphVocabulary::RELATION_TYPE_MAPPINGS.fetch("part_of").first, "relates_to", "Related To", "synth_owned_by" ]

    refused.each do |type|
      expect(described_class.confirm(candidate, relation_type: type, direction: "from").key).to eq(:refused_type), type
      expect(described_class.change(candidate, relation_type: type, direction: "from").key).to eq(:refused_type), type
    end
    candidate.update!(suggested_type: "part_of")
    expect(described_class.confirm(candidate).key).to eq(:refused_type)
    expect(described_class.change(candidate, relation_type: nil, direction: "from", new_type: "child_of", gloss: "owns").key).to eq(:refused_type)
    expect(candidate.reload).to have_attributes(status: "candidate", relation_type: nil)
  end

  it "ignores a candidate, suspends a confirmed verb and resumes it from now" do
    expect(described_class.ignore(candidate).key).to eq(:ignored)
    confirmed = RelationVerb.create!(verb: "add", shape: "knowledge_code", status: "confirmed", relation_type: "implements", direction: "to")

    expect(described_class.suspend(confirmed).key).to eq(:suspended)
    expect(described_class.suspend(confirmed).key).to eq(:wrong_status)
    expect(described_class.resume(confirmed).key).to eq(:resumed)
    expect(confirmed.reload).to have_attributes(status: "confirmed", resumed_at: be_within(5.seconds).of(Time.current))
    expect(described_class.confirm(RelationVerb.create!(verb: "bare", shape: "knowledge_code", status: "candidate")).key).to eq(:no_type)
  end
end
