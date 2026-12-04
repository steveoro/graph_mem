# frozen_string_literal: true

require "rails_helper"

# Step 6b of docs/plans/done/mariadb-vector-search-plan.md (PR H): with `search_fulltext_enabled` on, the FULLTEXT
# channel is a fifth RRF channel, right after the text one, weighted by `search_weight_fulltext`; off, it
# isn't run (spec/services/search_fulltext_off_identity_spec.rb pins that nothing changes).
#
# The channels' results are fixed (stubbed), so the fused scores can be computed by hand:
#
#   text      [T, W]   (both at the top text score)
#   fulltext  [W, F]
#   entity    [V]      vector
#   observ.   [W, V, O] vector
#   temporal  [W, T]
#
# All entities are Tasks the query doesn't name, so no boost applies and a result's score is its fused score.
RSpec.describe HybridSearchStrategy, "FULLTEXT channel" do
  let(:window) { TemporalWindow.new(occurred_after: "2026-10-01", occurred_before: "2026-10-31") }
  let!(:t) { MemoryEntity.create!(name: "SynthEntityT", entity_type: "Task") }
  let!(:w) { MemoryEntity.create!(name: "SynthEntityW", entity_type: "Task") }
  let!(:v) { MemoryEntity.create!(name: "SynthEntityV", entity_type: "Task") }
  let!(:o) { MemoryEntity.create!(name: "SynthEntityO", entity_type: "Task") }
  let!(:f) { MemoryEntity.create!(name: "SynthEntityF", entity_type: "Task") }

  before do
    AppSettings.clear_cache
    text = [ t, w ].map { |entity| EntitySearchStrategy::SearchResult.new(entity, 10.0, [ "name" ]) }
    allow_any_instance_of(EntitySearchStrategy).to receive(:search).and_return(text)
    allow_any_instance_of(FulltextSearchStrategy).to receive(:search).and_return([ w.id, f.id ])
    allow_any_instance_of(VectorSearchStrategy).to receive(:search)
      .and_return([ VectorSearchStrategy::SearchResult.new(entity: v, distance: 0.1) ])
    allow_any_instance_of(VectorSearchStrategy).to receive(:search_observations).and_return([ w.id, v.id, o.id ])
    allow_any_instance_of(TemporalSearchStrategy).to receive(:search).and_return([ w.id, t.id ])
  end

  after do
    AppSettings.where(var: %w[search_fulltext_enabled search_weight_fulltext]).delete_all
    AppSettings.clear_cache
  end

  def switch_on(weight: nil)
    AppSettings.search_fulltext_enabled = true
    AppSettings.search_weight_fulltext = weight if weight
  end

  def search(query = "synthquery", **options) = described_class.new.search(query, temporal_window: window, **options)

  def letter(result) = result.entity.name.delete_prefix("SynthEntity")

  def scores(**options) = search(**options).to_h { |result| [ letter(result), result.score ] }

  def names(**options) = search(**options).map { |result| letter(result) }

  def labels = search.to_h { |result| [ letter(result), result.matched_fields ] }

  # The fused scores computed by hand (the rank-0 term is 1/61, rank 1 1/62, rank 2 1/63), at the FULLTEXT
  # weight's default, 0.25, unless given.
  def fused(fulltext: 0.25)
    {
      "W" => 2 * (1.0 / 62) + fulltext * (1.0 / 61) + (1.0 / 61) + (1.0 / 61),
      "T" => 2 * (1.0 / 61) + (1.0 / 62),
      "V" => (1.0 / 61) + (1.0 / 62),
      "F" => fulltext * (1.0 / 62),
      "O" => 1.0 / 63
    }
  end

  it "isn't run while the switch is off (the default), whatever its weight" do
    AppSettings.search_weight_fulltext = 3.0
    expect_any_instance_of(FulltextSearchStrategy).not_to receive(:search)

    expect(names).to eq(%w[W T V O])
    expect(scores).to eq(fused.except("F").merge("W" => 2 * (1.0 / 62) + (1.0 / 61) + (1.0 / 61)))
  end

  it "adds its RRF term after the text channel's when on, at its default weight 0.25, labelled fulltext" do
    switch_on

    expect(AppSettings.search_weights[:fulltext]).to eq(0.25)
    expect(scores).to eq(fused)
    expect(names).to eq(%w[W T V O F])
    expect(labels).to include("W" => %w[name fulltext observation_semantic temporal], "F" => %w[fulltext])
  end

  it "multiplies its term by its weight" do
    switch_on(weight: 1.0)

    expect(scores).to eq(fused(fulltext: 1.0))
    expect(names).to eq(%w[W T V F O])

    switch_on(weight: 3.0)

    expect(scores).to eq(fused(fulltext: 3.0))
    expect(names).to eq(%w[W T F V O])
  end

  it "at weight 0 still lists its own hit, labelled, scored 0 and ranked last" do
    switch_on(weight: 0.0)

    expect(scores).to eq(fused(fulltext: 0.0))
    expect(names).to eq(%w[W T V O F])
    expect(labels["F"]).to eq(%w[fulltext])
  end

  it "passes its hits to the temporal channel as candidates, like the other channels' hits" do
    switch_on
    expect_any_instance_of(TemporalSearchStrategy).to receive(:search)
      .with(window, hash_including(entity_ids: contain_exactly(t.id, w.id, f.id, v.id, o.id))).and_return([ w.id, t.id ])

    search
  end

  it "asks for twice the limit, as the text channel does, with the filter's scope" do
    switch_on
    filter = SearchFilter.build(entity_types: [ "Task" ])
    expect_any_instance_of(FulltextSearchStrategy).to receive(:search)
      .with("synthquery", limit: 14, scope: kind_of(ActiveRecord::Relation)).and_return([])

    search(limit: 7, filter: filter)
  end

  it "isn't run without the text channel, for a purely temporal query, or when the filter leaves out name or aliases" do
    switch_on
    expect_any_instance_of(FulltextSearchStrategy).not_to receive(:search)

    search(text: false)
    described_class.new.search("", temporal_window: window, temporal_only: true)
    search(filter: SearchFilter.build(search_in_aliases: false))
    search(filter: SearchFilter.build(search_in_name: false))
  end

  it "runs with a filter that keeps both name and aliases" do
    switch_on
    expect_any_instance_of(FulltextSearchStrategy).to receive(:search).and_return([ f.id ])

    expect(search(filter: SearchFilter.build(search_in_type: false, search_in_observations: false)).map { |result| letter(result) }).to include("F")
  end

  it "reads the switch once per search, with the weights (one settings query)" do
    expect(AppSettings).to receive(:search_settings).once.and_call_original

    search
  end
end
