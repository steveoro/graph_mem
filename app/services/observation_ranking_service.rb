# frozen_string_literal: true

# Shared observation ordering for read tools: by trust, or by relevance to a query and then trust. The newest first
# between equals, and by relevance also between two facts about the same thing (ObservationRecency, 1.103.0).
#
#   ObservationRankingService.rank(entity.active_memory_observations, query: "alpha latency", limit: 5)
#   ObservationRankingService.rank(observations, mode: "trust")
class ObservationRankingService
  DEFAULT_LIMIT = nil

  class << self
    # @param observations [Enumerable<MemoryObservation>]
    # @param query [String, nil] ranks by relevance to it unless `mode` says otherwise
    # @param mode [String, nil] "relevance" or "trust"; any other value keeps the given order
    # @param limit [Integer, nil] at most this many, after ranking
    # @return [Array<MemoryObservation>]
    def rank(observations, query: nil, mode: nil, limit: DEFAULT_LIMIT)
      observations = Array(observations)
      mode = normalize_mode(mode, query)

      ranked = case mode
      when "relevance"
        rank_by_relevance(observations, query)
      when "trust"
        rank_by_trust(observations)
      else
        observations
      end

      limit.present? && limit.to_i.positive? ? ranked.first(limit.to_i) : ranked
    end

    def normalize_mode(mode, query)
      return mode.to_s if mode.present?

      query.to_s.strip.present? ? "relevance" : "trust"
    end

    private

    def rank_by_trust(observations)
      observations.sort_by do |observation|
        [ -observation.trust_score.to_f, -observation.confidence.to_f, *ObservationRecency.order_key(observation) ]
      end
    end

    def rank_by_relevance(observations, query)
      scores = observations.map(&:id).zip(ObservationRelevanceRanker.new(query).score_batch(observations).map(&:to_f)).to_h
      ranked = rank_by_trust(observations).sort_by.with_index { |observation, index| [ -scores[observation.id], index ] }
      ObservationRecency.prefer_newer(ranked, scores)
    end
  end
end
