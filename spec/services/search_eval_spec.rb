# frozen_string_literal: true

require "rails_helper"

# Step 6 of docs/plans/done/mariadb-vector-search-plan.md, "The gate": the fixed synthetic query set each FULLTEXT
# PR measures its before/after on (spec/support/search_eval.rb). These examples pin what the set relies on;
# `SEARCH_EVAL_REPORT=1` prints the numbers (recall@10, MRR, latency; each switch off and on; both modes).
RSpec.describe "Search eval: the fixed synthetic query set" do
  # InnoDB FULLTEXT sees committed rows only: no wrapping transaction, explicit cleanup.
  self.use_transactional_tests = false

  before(:all) do
    SearchEval.cleanup!
    SearchEval.seed!
  end

  after(:all) { SearchEval.cleanup! }

  def ids(names) = MemoryEntity.where(name: names).pluck(:id)

  it "is synthetic, seeded the same each time, with an answer for every query and every kind" do
    names = SearchEval.entity_specs.map { |spec| spec[:name] }

    expect(names).to all(match(/\Asynth/i))
    expect(names.uniq.size).to eq(names.size)
    expect(MemoryEntity.where(name: names).count).to eq(names.size)
    expect(SearchEval.queries.flat_map(&:relevant) - names).to be_empty
    expect(SearchEval.queries.map(&:kind).tally.keys).to match_array(SearchEval::KINDS)
    expect(MemoryObservation.where(memory_entity_id: ids(names)).active.count).to eq(SearchEval.entity_specs.sum { |spec| spec[:facts].size })
    expect(SearchEval.entity_specs).to all(satisfy { |spec| spec[:facts].any? || spec[:name].start_with?("Synth ") })
  end

  it "has FULLTEXT find the answer of every query it should help with" do
    SearchEval.queries.select { |query| query.kind == "helps" }.each do |query|
      expect(FulltextSearchStrategy.new.search(query.query, limit: SearchEval::DEPTH)).to include(*ids(query.relevant)), query.query
    end
  end

  it "has FULLTEXT miss the answer of every query it can't help with (CamelCase, _-joined, 1-2 letters, mid-word)" do
    SearchEval.queries.select { |query| query.kind == "cant_help" }.each do |query|
      expect(FulltextSearchStrategy.new.search(query.query, limit: SearchEval::DEPTH) & ids(query.relevant)).to be_empty, query.query
    end
  end

  # PR I: the facts' queries find their answers only through the facts (but the one mixing a name word in).
  it "has no name, type or alias match for a fact query's answer, so only the facts find it" do
    SearchEval.queries.select { |query| query.kind.start_with?("fact_") && !query.note.start_with?("name") }.each do |query|
      text = EntitySearchStrategy.new.search(query.query, limit: 1_000).map { |result| result.entity.id }
      expect(text & ids(query.relevant)).to be_empty, query.query
      expect(FulltextSearchStrategy.new.search(query.query, limit: 1_000) & ids(query.relevant)).to be_empty, query.query
    end
  end

  it "has the facts' FULLTEXT find the answer of every fact query it should help with" do
    SearchEval.queries.select { |query| query.kind == "fact_helps" }.each do |query|
      expect(ObservationFulltextSearchStrategy.new.search(query.query, limit: SearchEval::DEPTH)).to include(*ids(query.relevant)), query.query
    end
  end

  it "has the facts' FULLTEXT miss the answer of every fact query it can't help with (CamelCase, _-joined, 1-2 letters, mid-word)" do
    SearchEval.queries.select { |query| query.kind == "fact_cant_help" }.each do |query|
      expect(ObservationFulltextSearchStrategy.new.search(query.query, limit: SearchEval::DEPTH) & ids(query.relevant)).to be_empty, query.query
    end
  end

  it "prints the before/after", if: ENV["SEARCH_EVAL_REPORT"] == "1" do
    report = SearchEval.report
    puts "", report
    expect(report).to include("| summary | off | off |", "| subgraph | on | on |")
  end
end
