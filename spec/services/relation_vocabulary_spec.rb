# frozen_string_literal: true

require "rails_helper"

# Dream State R3-2, plan item 4: the runtime vocabulary is the code constant plus the accepted rows,
# and a new type needs a gloss and a name no known type, part_of or relates_to takes.
RSpec.describe RelationVocabulary do
  it "lists the code types, then each accepted type with its gloss; a mapped variant isn't a type" do
    RelationTypeDecision.accept("synth_links", description: "an item links another")
    RelationTypeDecision.accept("synth_plain")
    RelationTypeDecision.map("synth_needs", "depends_on")

    expect(described_class.types.first(GraphVocabulary::RELATION_TYPES.size)).to eq(GraphVocabulary::RELATION_TYPES)
    expect(described_class.types.last(2)).to eq(%w[synth_links synth_plain])
    expect(described_class.learned).to eq("synth_links" => "an item links another", "synth_plain" => nil)
    expect(described_class).to include("synth_links")
    expect(described_class).not_to include("synth_needs")
    expect(described_class.glosses["synth_links"]).to eq([ "an item links another", :any, :any ])
    expect(described_class.glosses).not_to have_key("synth_plain")
  end

  it "creates a type folded, with its gloss, and refuses what the plan refuses" do
    result = described_class.create_type("Synth Touches", gloss: "  a work item touches code  ")

    expect(result).to have_attributes(ok: true, key: :accepted, type: "synth_touches")
    expect(RelationTypeMapping.find_by(variant: "synth_touches")).to have_attributes(canonical_type: "synth_touches", description: "a work item touches code")
    expect(described_class.create_type("synth_touches", gloss: "again").key).to eq(:already_mapped)
    expect(described_class.create_type("depends_on", gloss: "a dependency").key).to eq(:canonical)
    expect(described_class.create_type("part_of", gloss: "ownership").key).to eq(:refused_type)
    expect(described_class.create_type("Relates To", gloss: "anything").key).to eq(:refused_type)
    variant = GraphVocabulary::RELATION_TYPE_MAPPINGS.fetch("part_of").first
    expect(described_class.create_type(variant, gloss: "ownership").key).to eq(:refused_type)
    expect(described_class.create_type("synth_other", gloss: " ").key).to eq(:gloss_required)
    expect(described_class.create_type("synth_other", gloss: "x" * 501).key).to eq(:gloss_required)
    expect(described_class.create_type(" ", gloss: "a gloss").key).to eq(:blank)
  end

  it "refuses part_of, relates_to and their variants for a verb (answer 31), a mapping row's too" do
    RelationTypeDecision.map("synth_owned_by", "part_of")

    refused = [ "part_of", "Part Of", *GraphVocabulary::RELATION_TYPE_MAPPINGS.fetch("part_of"), "relates_to",
                *GraphVocabulary::RELATION_TYPE_MAPPINGS.fetch("relates_to"), "synth_owned_by" ]
    expect(refused.reject { |type| described_class.refused?(type) }).to be_empty
    expect(%w[depends_on implements synth_links].select { |type| described_class.refused?(type) }).to be_empty
    expect(described_class.refused?(nil)).to be(false)
    expect(described_class.verb_types).to eq(described_class.types - %w[part_of relates_to])
    expect(described_class.glosses.keys).not_to include("part_of", "relates_to")
  end

  it "reads a gloss's direction in a shape, nil when its ends don't fit" do
    expect(described_class.direction("implements", "knowledge_code")).to eq("to")
    expect(described_class.direction("solves", "knowledge_issue")).to eq("from")
    expect(described_class.direction("caused_by", "issue_code")).to eq("from")
    expect(described_class.direction("depends_on", "issue_knowledge")).to eq("from")
    expect(described_class.direction("solves", "knowledge_code")).to be_nil
    expect(described_class.direction("implements", "issue_issue")).to be_nil
  end

  it "lets the type decision map a variant onto a learned type, and the applier's check accept one" do
    described_class.create_type("synth_touches", gloss: "a work item touches code")

    expect(RelationTypeDecision.map("synth_touched", "synth_touches")).to have_attributes(ok: true, key: :mapped)
    expect(RelationTypeDecision.map("synth_reached", "synth_nothing").key).to eq(:not_canonical)
  end
end
