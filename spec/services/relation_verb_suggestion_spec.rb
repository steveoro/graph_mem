# frozen_string_literal: true

require "rails_helper"

# Dream State R3-2, plan item 3: the suggestion compares short role-word phrases, never a name or a
# fact: first with the confirmed verbs of the shape (the early path), then with the glosses; with no
# embeddings, the spelling-nearest type.
RSpec.describe RelationVerbSuggestion do
  let(:add) do
    RelationVerb.create!(verb: "add", shape: "knowledge_code", status: "confirmed", source: "seed", relation_type: "implements", direction: "to")
  end

  # Two-dimensional vectors stand in for the model's, at EmbeddingService's HTTP boundary.
  def stub_vectors(vectors)
    texts = []
    allow(EmbeddingService.instance).to receive(:embed_with_retries) do |text, **|
      texts << text
      vectors.fetch(text) { [ 0.0, 1.0 ] }
    end
    texts
  end

  describe "with embeddings", :with_test_embeddings do
    it "suggests a confirmed verb's mapping at 0.85 or more, as its variant" do
      texts = stub_vectors("add code" => [ 1.0, 0.0 ], "set up code" => [ 0.95, 0.31 ])
      row = RelationVerb.create!(verb: "set up", shape: "knowledge_code", uses: 3, holders: 2)

      found = described_class.new.call(row, confirmed: [ add ])

      expect(found).to have_attributes(relation_type: "implements", direction: "to", from_verb: "add")
      expect(found.similarity).to be_within(0.001).of(0.951)
      expect(texts).to include("set up code", "add code")
      expect(texts.join(" ")).not_to match(/Synth/)
    end

    it "falls back to the nearest gloss that fits the shape, with the direction it reads" do
      gloss = RelationVocabulary::GLOSSES.fetch("solves").first
      stub_vectors("patch an issue" => [ 1.0, 0.2 ], gloss => [ 1.0, 0.25 ], "add an issue" => [ 0.2, 1.0 ])
      row = RelationVerb.create!(verb: "patch", shape: "knowledge_issue")

      found = described_class.new.call(row, confirmed: [ add ])

      expect(found).to have_attributes(relation_type: "solves", direction: "from", from_verb: nil)
      expect(described_class.new.ordered_types(row).first).to eq("solves")
      expect(described_class.new.ordered_types(row)).to match_array(RelationVocabulary.verb_types)
    end

    it "reads a learned type's gloss too" do
      RelationVocabulary.create_type("synth_touches", gloss: "a work item touches code")
      stub_vectors("graze code" => [ 1.0, 0.0 ], "a work item touches code" => [ 1.0, 0.01 ])
      row = RelationVerb.create!(verb: "graze", shape: "knowledge_code")

      expect(described_class.new.call(row, confirmed: [])).to have_attributes(relation_type: "synth_touches", direction: "from")
    end

    it "embeds each text once, cached by model and text" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      texts = stub_vectors("add code" => [ 1.0, 0.0 ], "set up code" => [ 0.95, 0.31 ])
      row = RelationVerb.create!(verb: "set up", shape: "knowledge_code")

      2.times { described_class.new.call(row, confirmed: [ add ]) }

      expect(texts.tally.values.uniq).to eq([ 1 ])
    end

    it "falls back to spelling when the endpoint answers nothing" do
      allow(EmbeddingService.instance).to receive(:embed_with_retries).and_return(nil)
      row = RelationVerb.create!(verb: "replace", shape: "knowledge_code")

      expect(described_class.new.call(row, confirmed: [ add ])).to have_attributes(relation_type: "replaces", direction: "from", similarity: nil)
    end
  end

  it "suggests the spelling-nearest type with no embeddings, and never a variant" do
    row = RelationVerb.create!(verb: "replace", shape: "knowledge_code", uses: 9, holders: 9)
    expect(EmbeddingService.instance).not_to receive(:embed)

    expect(described_class.new.call(row, confirmed: [ add ])).to have_attributes(relation_type: "replaces", direction: "from", from_verb: nil)
    expect(described_class.new.call(RelationVerb.new(verb: "zzz", shape: "issue_issue"), confirmed: [])).to be_nil
  end

  # Answer 31: no path suggests part_of or relates_to.
  describe "never part_of or relates_to" do
    it "has no gloss for either, and Change… doesn't list them" do
      expect(RelationVocabulary.glosses.keys).not_to include("part_of", "relates_to")
      row = RelationVerb.create!(verb: "part of", shape: "knowledge_knowledge")

      expect(described_class.new.ordered_types(row)).not_to include("part_of", "relates_to")
      expect(described_class.new.ordered_types(row)).to match_array(RelationVocabulary.verb_types)
    end

    it "doesn't spell its way to either" do
      [ "part of", "relate to", "child of" ].each do |name|
        RelationVerb::SHAPES.each do |shape|
          found = described_class.new.call(RelationVerb.new(verb: name, shape: shape), confirmed: [])
          expect(found&.relation_type).not_to be_in(%w[part_of relates_to]), "#{name} #{shape}"
        end
      end
    end

    it "takes no confirmed verb mapped to either as a variant's model, and ranks no gloss of theirs", :with_test_embeddings do
      allow(EmbeddingService.instance).to receive(:embed_with_retries).and_return([ 1.0, 0.0 ])
      owner = RelationVerb.create!(verb: "own", shape: "knowledge_knowledge", status: "confirmed", relation_type: "part_of", direction: "to")
      row = RelationVerb.create!(verb: "part of", shape: "knowledge_knowledge")

      found = described_class.new.call(row, confirmed: [ owner ])

      expect(found).to have_attributes(from_verb: nil)
      expect(found.relation_type).not_to be_in(%w[part_of relates_to])
    end
  end

  it "phrases a (verb, shape) with the mentioned end's role words" do
    expect(described_class.phrase("cause by", "issue_code")).to eq("cause by code")
    expect(described_class.phrase("need", "issue_knowledge")).to eq("need a work item")
    expect(described_class.phrase("fix", "knowledge_issue")).to eq("fix an issue")
  end
end
