# frozen_string_literal: true

require "rails_helper"

# Step 6a of docs/plans/done/mariadb-vector-search-plan.md (1.98.0): each channel's reciprocal rank fusion
# contribution is multiplied by its setting (AppSettings.search_weights). At 1.0 the ranking is the
# unweighted one; a channel at 0 counts for nothing but still runs.
#
# The channels' own results are fixed (stubbed), so the fused scores can be computed by hand:
#
#   text      [T, W]   (both at the top text score)
#   entity    [V]      vector
#   observ.   [W, O]   vector
#   temporal  [W, T]
#
# All entities are Tasks that the query doesn't name, so no boost applies and a result's score is
# its fused score.
RSpec.describe HybridSearchStrategy, "channel weights" do
  let(:window) { TemporalWindow.new(occurred_after: "2026-10-01", occurred_before: "2026-10-31") }
  let!(:t) { MemoryEntity.create!(name: "SynthEntityT", entity_type: "Task") }
  let!(:w) { MemoryEntity.create!(name: "SynthEntityW", entity_type: "Task") }
  let!(:v) { MemoryEntity.create!(name: "SynthEntityV", entity_type: "Task") }
  let!(:o) { MemoryEntity.create!(name: "SynthEntityO", entity_type: "Task") }

  before do
    AppSettings.clear_cache
    text = [ t, w ].map { |entity| EntitySearchStrategy::SearchResult.new(entity, 10.0, [ "name" ]) }
    allow_any_instance_of(EntitySearchStrategy).to receive(:search).and_return(text)
    allow_any_instance_of(VectorSearchStrategy).to receive(:search)
      .and_return([ VectorSearchStrategy::SearchResult.new(entity: v, distance: 0.1) ])
    allow_any_instance_of(VectorSearchStrategy).to receive(:search_observations).and_return([ w.id, o.id ])
    allow_any_instance_of(TemporalSearchStrategy).to receive(:search).and_return([ w.id, t.id ])
  end

  after do
    AppSettings.where(var: AppSettings::SEARCH_WEIGHT_CHANNELS.map { |channel| "search_weight_#{channel}" }).delete_all
    AppSettings.clear_cache
  end

  def weigh(**weights)
    weights.each { |channel, value| AppSettings.public_send(:"search_weight_#{channel}=", value) }
  end

  def search = described_class.new.search("synthquery", temporal_window: window)

  def scores = search.to_h { |result| [ result.entity.name.delete_prefix("SynthEntity"), result.score ] }

  def names = search.map { |result| result.entity.name.delete_prefix("SynthEntity") }

  # The fused scores computed by hand, from the weights (the rank-0 term is 1/61, the rank-1 term 1/62).
  def fused(text: 1.0, entity_vector: 1.0, observation_vector: 1.0, temporal: 1.0)
    {
      "T" => text * 2 * (1.0 / 61) + temporal * (1.0 / 62),
      "W" => text * 2 * (1.0 / 62) + observation_vector * (1.0 / 61) + temporal * (1.0 / 61),
      "V" => entity_vector * (1.0 / 61),
      "O" => observation_vector * (1.0 / 62)
    }
  end

  describe "with every weight at 1.0 (the default)" do
    # Captured from the unweighted code (1.97.0), on a set where all four channels contribute: the same
    # results, in the same order, at the same scores, with the same matched fields.
    let(:golden) do
      { "A" => [ 0.06453291699193339, %w[name semantic temporal] ],
        "B" => [ 0.05621199101004759, %w[name semantic observation_semantic] ],
        "C" => [ 0.05236374472228518, %w[name observation_semantic temporal] ],
        "E" => [ 0.03252247488101534, %w[observation_semantic temporal] ],
        "D" => [ 0.03200204813108039, %w[semantic observation_semantic] ] }
    end

    def golden_search
      ents = %w[A B C D E].to_h { |letter| [ letter, MemoryEntity.create!(name: "SynthGolden#{letter}", entity_type: "Task") ] }
      text = [ [ "A", 20.0 ], [ "B", 10.0 ], [ "C", 5.0 ] ].map do |letter, score|
        EntitySearchStrategy::SearchResult.new(ents[letter], score, [ "name" ])
      end
      allow_any_instance_of(EntitySearchStrategy).to receive(:search).and_return(text)
      allow_any_instance_of(VectorSearchStrategy).to receive(:search)
        .and_return(%w[B D A].map { |letter| VectorSearchStrategy::SearchResult.new(entity: ents[letter], distance: 0.1) })
      allow_any_instance_of(VectorSearchStrategy).to receive(:search_observations)
        .and_return(%w[E C D B].map { |letter| ents[letter].id })
      allow_any_instance_of(TemporalSearchStrategy).to receive(:search).and_return(%w[C E A].map { |letter| ents[letter].id })
      described_class.new.search("synthquery", temporal_window: window)
    end

    def summarize(results)
      results.map { |result| [ result.entity.name.delete_prefix("SynthGolden"), [ result.score, result.matched_fields ] ] }
    end

    it "returns the unweighted results, order, scores and matched fields when nothing is set" do
      expect(summarize(golden_search)).to eq(golden.to_a)
    end

    it "returns the same when every weight is stored as 1.0" do
      weigh(text: 1.0, entity_vector: 1.0, observation_vector: 1.0, temporal: 1.0)

      expect(summarize(golden_search)).to eq(golden.to_a)
    end

    it "fuses the hand-computed scores" do
      expect(scores).to eq(fused)
      expect(names).to eq(%w[W T V O])
    end
  end

  describe "a raised weight" do
    it "lifts the entity-vector channel's result above the text hit it trailed" do
      weigh(entity_vector: 3.0)

      expect(scores).to eq(fused(entity_vector: 3.0))
      expect(names).to eq(%w[W V T O])
    end

    it "lifts the observation-vector channel's result above the entity-vector one" do
      weigh(observation_vector: 3.0)

      expect(scores).to eq(fused(observation_vector: 3.0))
      expect(names).to eq(%w[W T O V])
    end

    it "counts the text channel's own score term, times its weight" do
      weigh(text: 2.5)

      expect(scores).to eq(fused(text: 2.5))
      expect(scores["T"]).to be > fused["T"]
    end

    it "counts the temporal channel's rank term, times its weight" do
      weigh(temporal: 3.0)

      expect(scores).to eq(fused(temporal: 3.0))
      expect(scores["W"]).to be > fused["W"]
    end
  end

  # Steve, 2026-12-03: 0 means the channel counts for nothing, not that it is switched off. It still runs
  # and still finds its candidates (and labels them), but adds nothing to their score.
  describe "a weight of 0" do
    def labels = search.to_h { |result| [ result.entity.name.delete_prefix("SynthEntity"), result.matched_fields ] }

    it "adds nothing to the text channel's results' scores, and keeps the hits only it found" do
      weigh(text: 0.0)

      expect(scores).to eq(fused(text: 0.0))
      expect(labels["T"]).to include("name")
    end

    it "adds nothing for the entity-vector channel; its own hit stays, ranked last" do
      weigh(entity_vector: 0.0)

      expect(scores).to eq(fused(entity_vector: 0.0))
      expect(scores["V"]).to eq(0.0)
      expect(names).to eq(%w[W T O V])
      expect(labels["V"]).to include("semantic")
    end

    it "adds nothing for the observation-vector channel; its own hit stays, ranked last" do
      weigh(observation_vector: 0.0)

      expect(scores).to eq(fused(observation_vector: 0.0))
      expect(scores["O"]).to eq(0.0)
      expect(names).to eq(%w[T W V O])
      expect(labels["O"]).to include("observation_semantic")
    end

    it "adds nothing for the temporal channel; the same candidates, still labelled" do
      weigh(temporal: 0.0)

      expect(scores).to eq(fused(temporal: 0.0))
      expect(labels["W"]).to include("temporal")
    end

    it "keeps every channel's candidates and labels" do
      weigh(text: 0.0, entity_vector: 0.0, observation_vector: 0.0, temporal: 0.0)

      results = search

      expect(results.map(&:score)).to all(eq(0.0))
      expect(results.map { |result| result.entity.name.delete_prefix("SynthEntity") }).to contain_exactly("T", "W", "V", "O")
      expect(results.flat_map(&:matched_fields).uniq).to contain_exactly("name", "semantic", "observation_semantic", "temporal")
    end

    it "still lists a purely temporal query's in-window entities when the temporal weight is 0" do
      weigh(temporal: 0.0)
      results = described_class.new.search("", temporal_window: window, temporal_only: true)

      expect(results.map { |result| result.entity.name.delete_prefix("SynthEntity") }).to contain_exactly("W", "T")
      expect(results.map(&:score)).to all(eq(0.0))
      expect(results.flat_map(&:matched_fields)).to all(eq("temporal"))
    end
  end

  # Graphy's probe on #224: with a channel at 0 its results tie at their boosts, `sort_by` isn't stable,
  # and `first(limit)` could keep the wrong half.
  describe "a channel at 0 with more results than the limit" do
    let!(:in_window) { Array.new(100) { |i| MemoryEntity.create!(name: "SynthWindow#{format('%03d', i)}", entity_type: "Task") } }

    before { allow_any_instance_of(TemporalSearchStrategy).to receive(:search).and_return(in_window.map(&:id)) }

    # A few entities with a relation each, as in Graphy's probe: the structural boost lifts them above the
    # tied rest, which must then keep the channel's order.
    let(:lifted) { [ 95, 91, 90, 60 ] }

    before do
      anchor = MemoryEntity.create!(name: "SynthAnchor", entity_type: "Task")
      lifted.each { |i| MemoryRelation.create!(from_entity: in_window[i], to_entity: anchor, relation_type: "relates_to") }
    end

    it "keeps the channel's own top ranks, in order, after what the boosts lifted" do
      weigh(temporal: 0.0)
      results = described_class.new.search("", limit: 50, temporal_window: window, temporal_only: true)
      rest = in_window.each_index.reject { |i| lifted.include?(i) }

      expect(results.map { |result| result.entity.id }).to eq((lifted.sort + rest.first(46)).map { |i| in_window[i].id })
    end

    it "keeps the observation channel's ranks in order, below what the vector channel found" do
      weigh(observation_vector: 0.0)
      allow_any_instance_of(EntitySearchStrategy).to receive(:search).and_return([])
      allow_any_instance_of(VectorSearchStrategy).to receive(:search_observations).and_return(in_window.map(&:id))
      results = described_class.new.search("synthquery", limit: 50)

      expect(results.map { |result| result.entity.id }).to eq([ v.id ] + (lifted.sort + in_window.each_index.reject { |i| lifted.include?(i) }.first(45)).map { |i| in_window[i].id })
    end
  end

  it "reads the weights once per search (with the FULLTEXT switch, in one settings query)" do
    expect(AppSettings).to receive(:search_settings).once.and_call_original

    search
  end

  it "leaves the ranking as it was when the weights can't be read" do
    allow(AppSettings.connection).to receive(:select_rows).and_raise(ActiveRecord::StatementInvalid)

    expect(scores).to eq(fused)
  end
end
