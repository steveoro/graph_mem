# frozen_string_literal: true

require "rails_helper"

# 1.103.0: the newest fact first (docs/plans/done/ranking-undo-and-ui-plan.md, item 2).
RSpec.describe ObservationRecency do
  let!(:service) { MemoryEntity.create!(name: "SynthService", entity_type: "Service") }

  # Two facts are close when the angles of their vectors differ little (0.55 radians is a distance of 0.15).
  def fact(content, age, angle: nil, trust: 0.5, confidence: nil, owner: service)
    record = MemoryObservation.create!(memory_entity: owner, content: content, confidence: confidence, created_at: age.ago)
    record.update_columns(trust_score: trust)
    EmbeddingService.instance.send(:store_vector, record, kc_vector(angle)) if angle
    record.reload
  end

  describe "the tie-break of ranked reads" do
    let!(:old) { fact("SynthService listens on port 4001.", 30.days) }
    let!(:new) { fact("SynthService listens on port 4002.", 2.days) }
    let!(:sure) { fact("SynthService listens on port 4003.", 60.days, confidence: 0.9) }
    let!(:trusted) { fact("SynthService listens on port 4004.", 90.days, trust: 0.8) }
    let(:newest_first) { [ trusted, sure, new, old ] }

    it "puts the newer of two equal facts first by trust and by relevance, after trust and confidence" do
      expect(ObservationRankingService.rank([ old, new, sure, trusted ], mode: "trust")).to eq(newest_first)
      expect(ObservationRankingService.rank([ old, new, sure, trusted ], query: "SynthService listens port")).to eq(newest_first)
      expect(ObservationRankingService.rank([ old, new, sure, trusted ], mode: "trust", limit: 3)).to eq(newest_first.first(3))
    end

    it "decides by id between two facts of the same moment" do
      twin = fact("SynthService listens on port 4005.", 2.days)
      [ new, twin ].each { |record| record.update_columns(created_at: 2.days.ago.beginning_of_day) }

      expect(ObservationRankingService.rank([ new.reload, twin.reload ], mode: "trust")).to eq([ twin, new ])
    end

    it "is the Search page's too, for its two snippets" do
      expect(GraphSearch::Snippets.call([ service.id ], query: "listens port")).to eq(service.id => [ trusted, new ])
    end

    it "is the MemoryEntities resource's with include_ranked, and only then" do
      read = lambda do |**options|
        params = { id: service.id.to_s, include_observations: "true", **options }
        JSON.parse(MemoryEntityResource.new(params).content).dig("entities", 0, "observations").map { |row| row["id"] }
      end

      expect(read.call(include_ranked: "true")).to eq(newest_first.map(&:id))
      expect(read.call).to eq([ old, new, sure, trusted ].map(&:id))
    end

    it "leaves an unranked read in id order" do
      result = EntitiesFetchService.new(entity_ids: [ service.id ]).call
      expect(result[:entities].sole[:observations].map { |row| row[:observation_id] }).to eq([ old, new, sure, trusted ].map(&:id))
    end
  end

  describe ".prefer_newer", :with_test_embeddings do
    def order(*ranked, scores) = described_class.prefer_newer(ranked, ranked.zip(scores).to_h { |record, score| [ record.id, score ] })

    let!(:old) { fact("SynthService listens on port 4001.", 30.days, angle: 0.5) }
    let!(:new) { fact("SynthService now listens on port 4002.", 2.days, angle: 0.55) }
    let!(:between) { fact("SynthService restarts nightly.", 10.days, angle: 2.0) }

    it "moves the newer of a close pair in front of the older when it matches almost as well" do
      expect(order(old, between, new, [ 0.80, 0.78, 0.76 ])).to eq([ new, old, between ])
    end

    it "leaves the order when the newer matches clearly less" do
      expect(order(old, between, new, [ 0.80, 0.78, 0.74 ])).to eq([ old, between, new ])
    end

    it "leaves two facts that aren't close, whatever their age" do
      expect(order(between, old, [ 0.80, 0.80 ])).to eq([ between, old ])
      expect(order(old, between, [ 0.80, 0.80 ])).to eq([ old, between ])
    end

    it "leaves a newer fact with less trust, and one written the same day" do
      doubtful = fact("SynthService may listen on port 4003.", 1.day, angle: 0.5, trust: 0.3)
      sibling = fact("SynthService listens on port 4001 at night.", 29.5.days, angle: 0.5)

      expect(order(old, doubtful, sibling, [ 0.80, 0.80, 0.80 ])).to eq([ old, doubtful, sibling ])
    end

    it "orders several versions of one fact newest first" do
      newest = fact("SynthService finally listens on port 4005.", 1.hour, angle: 0.6)

      expect(order(old, new, between, newest, [ 0.80, 0.79, 0.78, 0.77 ])).to eq([ newest, new, old, between ])
    end

    it "leaves the order where the database has no vectors" do
      allow(EmbeddingService).to receive(:vector_enabled?).and_return(false)

      expect(order(old, new, [ 0.80, 0.80 ])).to eq([ old, new ])
    end

    it "doesn't let a chain of versions pass a much better match" do
      newest = fact("SynthService finally listens on port 4005.", 1.hour, angle: 0.6)

      expect(order(old, new, between, newest, [ 0.80, 0.76, 0.75, 0.72 ])).to eq([ new, old, between, newest ])
    end

    it "leaves a fact without a vector where it is" do
      pending_fact = fact("SynthService listens on port 4009.", 1.hour)

      expect(order(old, pending_fact, [ 0.80, 0.80 ])).to eq([ old, pending_fact ])
    end
  end

  # The set of queries the plan asks for: the same facts, only reordered, and never past a better match.
  it "returns the same facts for every query, with the newer of each close pair first", :aggregate_failures, :with_test_embeddings do
    topics = %w[ports queues backups logins]
    pairs = topics.each_with_index.map do |topic, index|
      [ fact("SynthService keeps #{topic} on host one.", 40.days, angle: 0.4 + index),
        fact("SynthService now keeps #{topic} on host two.", 5.days, angle: 0.42 + index) ]
    end
    6.times { |n| fact("SynthService note #{n} about lunches.", (n + 1).days, angle: 5.0 + (n * 0.2)) }
    all = service.active_memory_observations.to_a

    topics.each_with_index do |topic, index|
      ranked = ObservationRankingService.rank(all, query: "SynthService keeps #{topic} host")
      expect(ranked).to match_array(all)
      expect(ranked.first(2)).to eq(pairs[index].reverse)
    end
  end
end
