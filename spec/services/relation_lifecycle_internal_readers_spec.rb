# frozen_string_literal: true

require "rails_helper"

# R2-2 (docs/plans/done/relation-lifecycle-plan.md, item 4): the readers that answer "what is connected now"
# read active edges only. An ended edge no longer boosts ranking, widens the contradiction pool, says
# an issue is addressed, or queues a removal row.
RSpec.describe "Ended relations in the internal readers" do
  let!(:app_root) { fs_project!("SynthApp") }
  let!(:lib) { MemoryEntity.create!(name: "SynthLib", entity_type: "Library") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Library") }
  let!(:ended_edge) { MemoryRelation.create!(from_entity: app_root, to_entity: lib, relation_type: "depends_on") }
  let!(:active_edge) { MemoryRelation.create!(from_entity: app_root, to_entity: parser, relation_type: "depends_on") }

  before { RelationLifecycle.end!(ended_edge, reason: "SynthLib was removed") }

  it "counts active edges only in the structural boosts and the review priority's degree" do
    one_edge = Math.log2(2) * SearchRelevanceBooster::STRUCTURAL_BOOST_FACTOR
    booster_scores = { app_root.id => 0.0, lib.id => 0.0 }
    hybrid_scores = booster_scores.dup

    SearchRelevanceBooster.apply_structural_boost(booster_scores, booster_scores.keys)
    HybridSearchStrategy.new.send(:apply_structural_boost, hybrid_scores, [])

    expect(booster_scores).to eq(app_root.id => one_edge, lib.id => 0.0)
    expect(hybrid_scores).to eq(app_root.id => one_edge, lib.id => 0.0)
    expect(ReviewRowClassifier.new.send(:degree, app_root.id)).to eq(1)
  end

  it "leaves an ended edge's far end out of the contradiction pool" do
    expect(ContradictionDetector.send(:related_entity_ids, app_root.id)).to eq([ parser.id ])
  end

  it "no longer calls an issue addressed by an ended solves" do
    issue = MemoryEntity.create!(name: "SynthParser crash", entity_type: "Issue")
    fact = MemoryObservation.create!(memory_entity: issue, content: "SynthParser crashes on an empty manifest; still open.")
    fix = MemoryRelation.create!(from_entity: parser, to_entity: issue, relation_type: "solves")
    fix.update_columns(created_at: fact.created_at + 1.minute)

    flagged = -> { StaleMemoryScanner.still_flagged_ids(entity_id: issue.id, signal: "addressed_by_newer_edge", observation_ids: [ fact.id ]) }
    expect(flagged.call).to eq([ fact.id ])

    RelationLifecycle.end!(fix, reason: "the fix was reverted")
    expect(flagged.call).to be_empty
  end

  it "queues no removal row on an ended depends_on" do
    edges = RemovalEvidence.edges(after_id: 0, limit: 10, types: DependencyLikeTypes.current)

    expect(edges).to eq([ active_edge ])
  end
end
