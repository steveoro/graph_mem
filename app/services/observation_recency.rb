# frozen_string_literal: true

# The newest fact first (1.103.0, docs/plans/done/ranking-undo-and-ui-plan.md, item 2): the two rules every ranked read
# of facts shares. Relevance, trust and confidence decide before either.
#
# 1. Between two facts that rank the same, the newer comes first (.order_key, the end of a sort key).
# 2. By relevance two facts hardly ever rank the same, so there the newer of a close pair moves in front of the older
#    when it matches almost as well (.prefer_newer): two wordings of one subject, the later one written when it changed.
#
#   facts.sort_by { |fact| [ -fact.trust_score.to_f, *ObservationRecency.order_key(fact) ] }
#   ObservationRecency.prefer_newer(ranked, scores) # => the same facts, the newer of each close pair first
module ObservationRecency
  # Cosine distance up to which two facts of one entity are about the same thing.
  MAX_DISTANCE = 0.15
  # Written closer together they are parts of one note, not a fact and its update.
  MIN_AGE_GAP = 1.day
  # How much less relevant the newer may be. In production the pairs a query is about differ by 0.045 at most; without
  # a limit, pairs it isn't about moved past matches 0.47 better.
  MAX_SCORE_GAP = 0.05
  # Only this many facts of a ranking are compared with each other (187 take 38 ms).
  MAX_FACTS = 500

  module_function

  # @param observation [MemoryObservation]
  # @return [Array<Numeric>] sorts the newest first, by id when two were written at the same moment
  def order_key(observation) = [ -observation.created_at.to_f, -observation.id ]

  # @param ranked [Array<MemoryObservation>] best first
  # @param scores [Hash{Integer => Float}] each fact's relevance by id
  # @return [Array<MemoryObservation>] the same facts; one is moved only in front of an older one it is close to, with
  #   no less trust, and never past a fact more than MAX_SCORE_GAP more relevant
  def prefer_newer(ranked, scores)
    position = ranked.each_with_index.to_h { |fact, index| [ fact.id, index ] }
    newer = close_pairs(ranked.first(MAX_FACTS).map(&:id)).select do |old_id, new_id|
      position[new_id] > position[old_id] && scores[old_id] - scores[new_id] <= MAX_SCORE_GAP
    end
    return ranked if newer.empty?

    by_id = ranked.index_by(&:id)
    versions = newer.group_by(&:first).transform_values { |pairs| pairs.map { |_, id| by_id[id] }.sort_by { |fact| order_key(fact) } }
    ranked.each_with_object({}) { |fact, placed| place(fact, versions, placed, scores, scores[fact.id] - MAX_SCORE_GAP) }.values
  end

  # Places a fact after its newer versions, each after its own. One placed already stays where it is, and one less
  # relevant than `floor` waits for its own turn, so a chain of versions can't add up to a longer move.
  def place(fact, versions, placed, scores, floor)
    return if placed.key?(fact.id) || scores[fact.id] < floor

    versions.fetch(fact.id, []).each { |version| place(version, versions, placed, scores, floor) }
    placed[fact.id] = fact
  end

  # @param ids [Array<Integer>]
  # @return [Array<Array(Integer, Integer)>] [older, newer] ids of the close pairs, both on one entity; none where the
  #   database has no vectors
  def close_pairs(ids)
    return [] if ids.size < 2 || !EmbeddingService.vector_enabled?

    MemoryObservation.with_embedding.where(id: ids)
                     .joins("INNER JOIN memory_observations newer ON newer.memory_entity_id = memory_observations.memory_entity_id")
                     .where("newer.id IN (?) AND newer.embedded_at IS NOT NULL", ids)
                     .where("newer.created_at >= memory_observations.created_at + INTERVAL ? SECOND", MIN_AGE_GAP.to_i)
                     .where("newer.trust_score >= memory_observations.trust_score")
                     .where("VEC_DISTANCE_COSINE(memory_observations.embedding, newer.embedding) <= ?", MAX_DISTANCE)
                     .pluck("memory_observations.id", "newer.id")
  end

  private_class_method :place, :close_pairs
end
