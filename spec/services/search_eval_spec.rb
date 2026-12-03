# frozen_string_literal: true

require "rails_helper"

# Step 6 of docs/plans/mariadb-vector-search-plan.md, "The gate": the fixed synthetic query set each FULLTEXT
# PR measures its before/after on (spec/support/search_eval.rb). These examples pin what the set relies on;
# `SEARCH_EVAL_REPORT=1` prints the numbers (recall@10, MRR, latency; off and on; both modes).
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
    expect(SearchEval.queries.map(&:kind).tally.keys).to contain_exactly("helps", "cant_help", "neutral")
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

  it "prints the before/after", if: ENV["SEARCH_EVAL_REPORT"] == "1" do
    report = SearchEval.report
    puts "", report
    expect(report).to include("| summary | off |", "| subgraph | on |")
  end
end
