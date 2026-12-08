# frozen_string_literal: true

require "rails_helper"

# Dream State R3-2, plan item 3: the bar (3 uses, 3 holders, 70%, every bound inclusive) in the main
# shape, the early path, and the statuses only a person changes.
RSpec.describe RelationVerbAdoption do
  def verb(name, shape, uses, holders, **attributes)
    RelationVerb.create!(verb: name, shape: shape, uses: uses, holders: holders, **attributes)
  end

  it "makes a candidate at exactly the bar, out of the verb's counted uses in every shape" do
    main = verb("synth", "knowledge_code", 7, 3)
    other = verb("synth", "issue_code", 3, 3)
    below = verb("lesser", "knowledge_code", 6, 3)
    verb("lesser", "issue_code", 4, 3)
    few = verb("thin", "knowledge_code", 3, 2)

    expect(described_class.call).to eq(candidates: 1, counting: 4)
    expect(main.reload.status).to eq("candidate")
    expect([ other, below, few ].map { |row| row.reload.status }).to all(eq("counting"))
  end

  it "picks the main shape by uses, then holders, then the fixed order" do
    AppSettings.relation_verb_min_consistency = 50
    first = verb("tied", "issue_code", 4, 3)
    held = verb("tied", "knowledge_issue", 4, 4)
    order_a = verb("even", "issue_code", 3, 3)
    order_b = verb("even", "knowledge_code", 3, 3)

    described_class.call

    expect([ first, held, order_a, order_b ].map { |row| row.reload.status }).to eq(%w[counting candidate counting candidate])
  end

  it "sends a candidate below the bar back to counting with its suggestion, and leaves decisions alone" do
    dropped = verb("synth", "knowledge_code", 2, 2, status: "candidate", suggested_type: "implements", suggested_direction: "to")
    kept = %w[confirmed suspended ignored].map do |status|
      verb("kept #{status}".first(24), "knowledge_code", 0, 0, status: status, relation_type: ("implements" unless status == "ignored"))
    end

    described_class.call

    expect(dropped.reload).to have_attributes(status: "counting", suggested_type: "implements")
    expect(kept.map { |row| row.reload.status }).to eq(%w[confirmed suspended ignored])
  end

  it "suggests a mapping for a candidate, by spelling with no embeddings, and no early path" do
    row = verb("replace", "knowledge_code", 3, 3)
    early = verb("set up", "knowledge_code", 3, 2)
    verb("add", "knowledge_code", 0, 0, status: "confirmed", source: "seed", relation_type: "implements", direction: "to")

    described_class.call

    expect(row.reload).to have_attributes(status: "candidate", suggested_type: "replaces", suggested_direction: "from", suggested_similarity: nil)
    expect(early.reload.status).to eq("counting")
  end

  it "takes a verb near a confirmed one below the count from 3 uses and 2 holders", :with_test_embeddings do
    allow(EmbeddingService.instance).to receive(:embed_with_retries) do |text, **|
      { "add code" => [ 1.0, 0.0 ], "set up code" => [ 0.95, 0.31 ] }.fetch(text) { [ 0.0, 1.0 ] }
    end
    verb("add", "knowledge_code", 0, 0, status: "confirmed", source: "seed", relation_type: "implements", direction: "to")
    early = verb("set up", "knowledge_code", 3, 2)
    alone = verb("set up", "issue_code", 3, 1)

    described_class.call

    expect(early.reload).to have_attributes(status: "candidate", suggested_type: "implements", suggested_from_verb: "add")
    expect(alone.reload).to have_attributes(status: "counting", suggested_type: nil)
  end

  # Adoption runs in RelationDiscoveryFinishJob, right after phase 5: a failing endpoint costs one call
  # (with EmbeddingService's own retries), then the rest of the pass reads spelling only.
  it "stops calling the embedding endpoint after its first failure", :with_test_embeddings do
    calls = 0
    allow(EmbeddingService.instance).to receive(:embed_with_retries) { calls += 1 and nil }
    verb("add", "knowledge_code", 0, 0, status: "confirmed", source: "seed", relation_type: "implements", direction: "to")
    rows = [ verb("replace", "knowledge_code", 3, 3), verb("set up", "issue_code", 3, 2), verb("patch", "knowledge_issue", 4, 3) ]

    described_class.call

    expect(calls).to eq(1)
    expect(rows.first.reload).to have_attributes(status: "candidate", suggested_type: "replaces", suggested_similarity: nil)
  end

  it "keeps an earlier embedding suggestion when a run has no embeddings" do
    row = verb("patch", "knowledge_issue", 3, 3, suggested_type: "solves", suggested_direction: "from", suggested_similarity: 0.9)

    described_class.call

    expect(row.reload).to have_attributes(status: "candidate", suggested_type: "solves", suggested_similarity: 0.9)
  end
end
