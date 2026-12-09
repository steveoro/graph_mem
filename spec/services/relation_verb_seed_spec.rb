# frozen_string_literal: true

require "rails_helper"

# Dream State R3-2, plan item 3 (answers 13 and 29): 48 confirmed seed rows, `modifies` first.
RSpec.describe RelationVerbSeed do
  it "writes the 48 rows once, after creating modifies with its gloss" do
    expect(described_class.ensure!).to eq(48)

    rows = RelationVerb.where(source: "seed")
    expect(rows.count).to eq(48)
    expect(rows.distinct.pluck(:status)).to eq(%w[confirmed])
    expect(rows.group(:relation_type).count).to eq("implements" => 12, "solves" => 4, "caused_by" => 4, "depends_on" => 24, "modifies" => 4)
    expect(rows.where(relation_type: "modifies").pluck(:shape).uniq).to eq(%w[knowledge_code])
    expect(rows.find_by(verb: "add", shape: "issue_code")).to have_attributes(relation_type: "implements", direction: "to", confirmed_by: "seed")
    expect(rows.find_by(verb: "block by", shape: "issue_issue")).to have_attributes(relation_type: "depends_on", direction: "from")
    expect(RelationVocabulary.learned).to eq("modifies" => RelationVerbSeed::MODIFIES_GLOSS)
    expect(described_class.ensure!).to eq(0)
    expect(RelationVerb.count).to eq(48)
  end

  it "turns an undecided learned row into the seed's and leaves an operator's decision alone" do
    counting = RelationVerb.create!(verb: "fix", shape: "knowledge_issue", uses: 4, holders: 2)
    ignored = RelationVerb.create!(verb: "add", shape: "issue_code", status: "ignored")

    expect(described_class.ensure!).to eq(47)
    expect(counting.reload).to have_attributes(source: "seed", status: "confirmed", relation_type: "solves", uses: 4)
    expect(ignored.reload).to have_attributes(source: "learned", status: "ignored", relation_type: nil)
  end

  it "waits with the change rows when modifies can't be created" do
    RelationTypeDecision.map("modifies", "depends_on")

    expect(described_class.ensure!).to eq(44)
    expect(RelationVerb.where(verb: %w[refactor update touch change])).to be_empty
    expect(RelationVocabulary.learned).to be_empty
  end
end
