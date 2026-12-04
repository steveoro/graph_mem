# frozen_string_literal: true

require "rails_helper"

# Step 6c of docs/plans/done/mariadb-vector-search-plan.md (PR I): with `search_fulltext_observations_enabled` on, the
# facts' FULLTEXT channel is a sixth RRF channel, right after the observation-vector one, weighted by
# `search_weight_observation_fulltext`; off, it isn't run (spec/services/search_fulltext_off_identity_spec.rb pins
# that nothing changes).
#
# The channels' results are fixed (stubbed), so the fused scores can be computed by hand:
#
#   text          [T, W]    (both at the top text score)
#   entity        [V]       vector
#   observ.       [W, V, O] vector
#   observ. FT    [O, W, X] the facts' FULLTEXT
#   temporal      [W, T]
#
# All entities are Tasks the query doesn't name, so no boost applies and a result's score is its fused score.
RSpec.describe HybridSearchStrategy, "facts' FULLTEXT channel" do
  let(:window) { TemporalWindow.new(occurred_after: "2026-10-01", occurred_before: "2026-10-31") }
  let!(:t) { MemoryEntity.create!(name: "SynthEntityT", entity_type: "Task") }
  let!(:w) { MemoryEntity.create!(name: "SynthEntityW", entity_type: "Task") }
  let!(:v) { MemoryEntity.create!(name: "SynthEntityV", entity_type: "Task") }
  let!(:o) { MemoryEntity.create!(name: "SynthEntityO", entity_type: "Task") }
  let!(:x) { MemoryEntity.create!(name: "SynthEntityX", entity_type: "Task") }

  before do
    AppSettings.clear_cache
    text = [ t, w ].map { |entity| EntitySearchStrategy::SearchResult.new(entity, 10.0, [ "name" ]) }
    allow_any_instance_of(EntitySearchStrategy).to receive(:search).and_return(text)
    allow_any_instance_of(VectorSearchStrategy).to receive(:search)
      .and_return([ VectorSearchStrategy::SearchResult.new(entity: v, distance: 0.1) ])
    allow_any_instance_of(VectorSearchStrategy).to receive(:search_observations).and_return([ w.id, v.id, o.id ])
    allow_any_instance_of(ObservationFulltextSearchStrategy).to receive(:search).and_return([ o.id, w.id, x.id ])
    allow_any_instance_of(TemporalSearchStrategy).to receive(:search).and_return([ w.id, t.id ])
  end

  after do
    AppSettings.where(var: %w[search_fulltext_observations_enabled search_weight_observation_fulltext search_fulltext_enabled]).delete_all
    AppSettings.clear_cache
  end

  def switch_on(weight: nil)
    AppSettings.search_fulltext_observations_enabled = true
    AppSettings.search_weight_observation_fulltext = weight if weight
  end

  def search(query = "synthquery", **options) = described_class.new.search(query, temporal_window: window, **options)

  def letter(result) = result.entity.name.delete_prefix("SynthEntity")

  def scores(**options) = search(**options).to_h { |result| [ letter(result), result.score ] }

  def names(**options) = search(**options).map { |result| letter(result) }

  def labels = search.to_h { |result| [ letter(result), result.matched_fields ] }

  # The fused scores computed by hand (the rank-0 term is 1/61, rank 1 1/62, rank 2 1/63), at the facts' FULLTEXT
  # weight's default, 0.05, unless given.
  def fused(facts: 0.05)
    {
      "W" => 2 * (1.0 / 62) + (1.0 / 61) + facts * (1.0 / 62) + (1.0 / 61),
      "T" => 2 * (1.0 / 61) + (1.0 / 62),
      "V" => (1.0 / 61) + (1.0 / 62),
      "O" => (1.0 / 63) + facts * (1.0 / 61),
      "X" => facts * (1.0 / 63)
    }
  end

  it "isn't run while the switch is off (the default), whatever its weight" do
    AppSettings.search_weight_observation_fulltext = 3.0
    expect_any_instance_of(ObservationFulltextSearchStrategy).not_to receive(:search)

    expect(names).to eq(%w[W T V O])
    expect(scores).to eq(fused(facts: 0.0).except("X"))
  end

  it "adds its RRF term after the observation-vector channel's when on, at its default weight 0.05, labelled observation_fulltext" do
    switch_on

    expect(AppSettings.search_weights[:observation_fulltext]).to eq(0.05)
    expect(scores).to eq(fused)
    expect(names).to eq(%w[W T V O X])
    expect(labels).to include("W" => %w[name observation_semantic observation_fulltext temporal],
                              "O" => %w[observation_semantic observation_fulltext], "X" => %w[observation_fulltext])
  end

  it "multiplies its term by its weight" do
    switch_on(weight: 1.0)

    expect(scores).to eq(fused(facts: 1.0))
    expect(names).to eq(%w[W T V O X])

    switch_on(weight: 3.0)

    expect(scores).to eq(fused(facts: 3.0))
    expect(names).to eq(%w[W O T X V])
  end

  it "at weight 0 still lists its own hit, labelled, scored 0 and ranked last" do
    switch_on(weight: 0.0)

    expect(scores).to eq(fused(facts: 0.0))
    expect(names).to eq(%w[W T V O X])
    expect(labels["X"]).to eq(%w[observation_fulltext])
  end

  it "runs next to the names' FULLTEXT channel, each with its own switch and weight" do
    switch_on
    AppSettings.search_fulltext_enabled = true
    allow_any_instance_of(FulltextSearchStrategy).to receive(:search).and_return([ x.id ])

    expect(labels["X"]).to eq(%w[fulltext observation_fulltext])
    expect(scores["X"]).to eq(0.25 * (1.0 / 61) + 0.05 * (1.0 / 63))
  end

  it "passes its hits to the temporal channel as candidates, like the other channels' hits" do
    switch_on
    expect_any_instance_of(TemporalSearchStrategy).to receive(:search)
      .with(window, hash_including(entity_ids: contain_exactly(t.id, w.id, v.id, o.id, x.id))).and_return([ w.id, t.id ])

    search
  end

  it "asks for twice the limit with the observation-vector channel's perspective and scope, and keeps to the scope's ids" do
    switch_on
    filter = SearchFilter.build(entity_types: [ "Task" ])
    expect_any_instance_of(ObservationFulltextSearchStrategy).to receive(:search)
      .with("synthquery", limit: 14, perspective: "world", scope: kind_of(ActiveRecord::Relation)).and_return([ o.id, x.id ])

    expect(names(limit: 7, filter: filter, perspective: "world", scope_entity_ids: [ t.id, w.id, o.id ])).not_to include("X")
  end

  it "runs in text mode (no vectors), being a lexical channel" do
    switch_on

    expect(names(semantic: false)).to include("O", "X")
  end

  it "isn't run without the text channel, for a purely temporal query, or when observations are left out" do
    switch_on
    expect_any_instance_of(ObservationFulltextSearchStrategy).not_to receive(:search)
    search(text: false)
    described_class.new.search("", temporal_window: window, temporal_only: true)
    search(filter: SearchFilter.build(search_in_observations: false))
  end

  it "reads its switch once per search, with the other settings (one settings query)" do
    expect(AppSettings).to receive(:search_settings).once.and_call_original

    search
  end
end
