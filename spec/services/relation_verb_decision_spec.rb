# frozen_string_literal: true

require "rails_helper"

# Dream State R3-2, plan item 3: the operator's answers for a verb; none writes an edge.
RSpec.describe RelationVerbDecision do
  let(:candidate) do
    RelationVerb.create!(verb: "set up", shape: "knowledge_code", status: "candidate", uses: 4, holders: 3, suggested_type: "implements",
                         suggested_direction: "to")
  end

  around do |example|
    RelationTypeMapping.reset_canonicalize_cache!
    example.run
  ensure
    RelationTypeMapping.reset_canonicalize_cache!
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

  # 1.100.2: a confirmed or suspended verb can be taken back. Ignoring clears its mapping (only confirmed and
  # suspended rows carry one), so a learned type created for it can be removed from Mappings again; the type
  # itself and the edges the verb already wrote stay.
  it "ignores a confirmed or a suspended learned verb: its mapping goes, its learned type and its edges stay" do
    step = MemoryEntity.create!(name: "SynthStep", entity_type: "Step")
    service = MemoryEntity.create!(name: "SynthService", entity_type: "Service")
    described_class.change(candidate, relation_type: nil, direction: "from", new_type: "synth_sets", gloss: "a work item sets up code")
    edge = MemoryRelation.create!(from_entity: step, to_entity: service, relation_type: "synth_sets",
                                  properties: { source: "relation_discovery", verb: "set up", shape: "knowledge_code" })
    mapping = RelationTypeMapping.find_by!(variant: "synth_sets")
    expect(RelationTypeDecision.remove(mapping.id).key).to eq(:in_use)

    expect(described_class.ignore(candidate.reload)).to have_attributes(ok: true, key: :ignored)

    expect(candidate.reload).to have_attributes(status: "ignored", relation_type: nil, direction: nil)
    expect(MemoryRelation.find(edge.id).relation_type).to eq("synth_sets")
    expect(RelationVocabulary.learned).to include("synth_sets")
    suspended = RelationVerb.create!(verb: "wire", shape: "knowledge_code", status: "suspended", relation_type: "implements", direction: "to")
    expect(described_class.ignore(suspended)).to have_attributes(ok: true, key: :ignored)
    expect(suspended.reload).to have_attributes(status: "ignored", relation_type: nil)
    expect(RelationTypeDecision.remove(mapping.id).key).to eq(:removed)
  end

  it "never ignores a seed verb: it keeps Suspend" do
    RelationVerbSeed.ensure!
    seed = RelationVerb.find_by!(verb: "add", shape: "knowledge_code")

    expect(described_class.ignore(seed)).to have_attributes(ok: false, key: :seed_verb)
    described_class.suspend(seed)
    expect(described_class.ignore(seed.reload).key).to eq(:seed_verb)
    expect(seed.reload).to have_attributes(status: "suspended", relation_type: "implements")
  end

  it "brings an ignored verb back with Change…: confirmed with the new mapping, its counts restarting now" do
    described_class.confirm(candidate)
    described_class.ignore(candidate.reload)

    result = Current.set(actor: "operator:synth") { described_class.change(candidate.reload, relation_type: "depends_on", direction: "from") }

    expect(result).to have_attributes(ok: true, key: :confirmed)
    expect(candidate.reload).to have_attributes(status: "confirmed", relation_type: "depends_on", direction: "from", confirmed_by: "operator:synth",
                                                resumed_at: be_within(5.seconds).of(Time.current))
  end
end
