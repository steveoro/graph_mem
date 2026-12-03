# frozen_string_literal: true

require "rails_helper"

# Step 6a of docs/plans/mariadb-vector-search-plan.md (1.98.0): each channel's reciprocal rank fusion
# contribution is multiplied by its setting (AppSettings.search_weights). At 1.0 the ranking is the
# unweighted one; a channel at 0 is off.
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

  describe "a weight of 0" do
    it "turns the text channel off: no text hit unless another channel finds it, and no label" do
      weigh(text: 0.0)
      results = search.index_by { |result| result.entity.name.delete_prefix("SynthEntity") }

      expect(results.keys).to contain_exactly("W", "V", "O")
      expect(results["W"].score).to eq(fused(text: 0.0)["W"])
      expect(results.values.flat_map(&:matched_fields)).not_to include("name")
    end

    it "turns the entity-vector channel off, and never asks the vector index" do
      weigh(entity_vector: 0.0)
      expect_any_instance_of(VectorSearchStrategy).not_to receive(:search)

      expect(names).to eq(%w[W T O])
      expect(scores).to eq(fused(entity_vector: 0.0).except("V"))
      expect(search.flat_map(&:matched_fields)).not_to include("semantic")
    end

    it "turns the observation-vector channel off, and never asks for observation hits" do
      weigh(observation_vector: 0.0)
      expect_any_instance_of(VectorSearchStrategy).not_to receive(:search_observations)

      expect(scores).to eq(fused(observation_vector: 0.0).except("O"))
      expect(search.flat_map(&:matched_fields)).not_to include("observation_semantic")
    end

    it "turns the temporal channel off: the same candidates, without its terms or its label" do
      weigh(temporal: 0.0)
      expect_any_instance_of(TemporalSearchStrategy).not_to receive(:search)

      expect(scores).to eq(fused(temporal: 0.0))
      expect(search.flat_map(&:matched_fields)).not_to include("temporal")
    end

    it "leaves a purely temporal query with no candidates when the temporal channel is off" do
      weigh(temporal: 0.0)

      expect(described_class.new.search("", temporal_window: window, temporal_only: true)).to eq([])
    end
  end

  it "reads the weights once per search" do
    expect(AppSettings).to receive(:search_weights).once.and_call_original

    search
  end

  it "leaves the ranking as it was when the weights can't be read" do
    allow(AppSettings.connection).to receive(:select_rows).and_raise(ActiveRecord::StatementInvalid)

    expect(scores).to eq(fused)
  end
end
