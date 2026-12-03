# frozen_string_literal: true

# The live duplicate scan behind `suggest_merges` (the MCP tool) and GET /api/v1/maintenance/suggest_merges
# (step 3 of docs/plans/mariadb-vector-search-plan.md, 1.98.0). It walks the embedded entities in id
# batches (ids, names and types only: never the vector), reads each one's stored vector, and asks
# VectorQuery.nearest for its 3 nearest higher-id, embedded entities under the threshold: an exact query
# by default, or the HNSW index's inner query when `suggest_merges_mode` is "ann" (approximate: it can
# miss a close pair). Pairs a review suppression covers are skipped.
#
# It stops at `limit` pairs, or when the wall-clock budget (`suggest_merges_time_budget_seconds`) runs
# out; both settings are read once, when the scan starts. A stop on the budget is reported by #note.
#
#   result = SuggestMergesScan.new(threshold: 0.3, limit: 20).call
#   result.suggestions # => [{ entity_a: { entity_id: 1, name: "…", entity_type: "Task" }, entity_b: {…},
#                      #      cosine_distance: 0.0812, recommendation: "high_confidence_merge" }]
#   result.note        # => nil, or "Scan stopped after the time budget: 812 of 5000 entities checked."
class SuggestMergesScan
  CANDIDATES_PER_ENTITY = 3
  HIGH_CONFIDENCE_DISTANCE = 0.15
  BATCH_SIZE = 500

  # @!attribute suggestions [Array<Hash>] the pairs, in scan order (anchor id, then distance)
  # @!attribute checked [Integer] the entities whose candidates were looked up
  # @!attribute total [Integer, nil] the entities the scan covers (counted only when the budget stopped it)
  # @!attribute stopped [Boolean] the budget ran out before the scan finished
  # @!attribute mode [Symbol] :exact or :ann, as the scan ran
  Result = Data.define(:suggestions, :checked, :total, :stopped, :mode) do
    # @return [String, nil] the line for the scan's text output, when the budget stopped it
    def note
      "Scan stopped after the time budget: #{checked} of #{total} entities checked." if stopped
    end
  end

  # The candidates of one entity, as either path finds them.
  #
  # @param anchor [MemoryEntity] an embedded entity (id and entity_type are read)
  # @param vector [Array<Float>] its stored vector
  # @param threshold [Float] keep candidates strictly nearer
  # @param exact [Boolean] see VectorQuery.nearest
  # @param same_type [Boolean] only entities of the anchor's type
  # @param ann_k [Integer, nil] the ann shape's inner LIMIT (default: VectorQuery's)
  # @return [Array<MemoryEntity>] up to CANDIDATES_PER_ENTITY rows (id, name, entity_type, vec_distance), nearest first
  def self.candidates(anchor, vector, threshold:, exact:, same_type: true, ann_k: nil)
    relation = MemoryEntity.with_embedding.where(MemoryEntity.arel_table[:id].gt(anchor.id)).select(:id, :name, :entity_type)
    relation = relation.where(entity_type: anchor.entity_type) if same_type
    VectorQuery.nearest(relation, vector, k: CANDIDATES_PER_ENTITY, exact: exact, max_distance: threshold, ann_k: ann_k).to_a
  end

  # The inner LIMIT of the ann path: VectorQuery.ann_k of the 3 candidates, plus the unembedded rows the
  # outer query drops (counted up to VectorQuery::MAX_K, where it stops).
  #
  # @return [Integer]
  def self.ann_k
    VectorQuery.ann_k(CANDIDATES_PER_ENTITY, dropped: VectorQuery.capped_count(MemoryEntity.missing_embedding))
  end

  # @param threshold [Float] the largest cosine distance (exclusive) of a pair
  # @param limit [Integer] the most pairs returned
  # @param entity_type [String, nil] scan only entities of this type
  # @param same_type [Boolean] pair an entity only with entities of its own type (the MCP tool); the REST
  #   copy has always paired across types
  # @param exact [Boolean, nil] nil: read `suggest_merges_mode` (exact unless "ann" and the VECTOR KEY exists)
  # @param budget_seconds [Numeric, nil] nil: read `suggest_merges_time_budget_seconds`
  # @param clock [#call] monotonic seconds
  def initialize(threshold:, limit:, entity_type: nil, same_type: true, exact: nil, budget_seconds: nil,
                 clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    @threshold = threshold
    @limit = limit.to_i
    @entity_type = entity_type.presence
    @same_type = same_type
    @exact = exact
    @budget_seconds = budget_seconds
    @clock = clock
  end

  # @return [Result]
  def call
    exact = @exact.nil? ? !(AppSettings.suggest_merges_ann? && VectorQuery.index_ready?(:memory_entities)) : @exact
    ann_k = self.class.ann_k unless exact
    deadline = @clock.call + (@budget_seconds || AppSettings.suggest_merges_budget_seconds)
    suggestions = []
    checked = 0
    stopped = false

    anchors.select(:id, :name, :entity_type).find_each(batch_size: BATCH_SIZE) do |entity|
      break if suggestions.length >= @limit

      if @clock.call >= deadline
        stopped = true
        break
      end

      checked += 1
      vector = MemoryEntity.stored_vector(entity.id)
      next unless vector&.any?(&:nonzero?)

      self.class.candidates(entity, vector, threshold: @threshold, exact: exact, same_type: @same_type, ann_k: ann_k).each do |candidate|
        proposal = proposal(entity, candidate)
        next if CompactionReviewService.suppressed?("entity_merge", proposal)

        suggestions << proposal
        break if suggestions.length >= @limit
      end
    end

    result = Result.new(suggestions: suggestions, checked: checked, total: (anchors.count if stopped), stopped: stopped, mode: exact ? :exact : :ann)
    Rails.logger.info("[suggest_merges] #{result.note}") if stopped
    result
  end

  private

  def anchors
    @entity_type ? MemoryEntity.with_embedding.where(entity_type: @entity_type) : MemoryEntity.with_embedding
  end

  def proposal(entity, candidate)
    distance = candidate[:vec_distance].to_f
    {
      entity_a: { entity_id: entity.id, name: entity.name, entity_type: entity.entity_type },
      entity_b: { entity_id: candidate.id, name: candidate.name, entity_type: candidate.entity_type },
      cosine_distance: distance.round(4),
      recommendation: distance < HIGH_CONFIDENCE_DISTANCE ? "high_confidence_merge" : "review_manually"
    }
  end
end
