# frozen_string_literal: true

# Strategy for semantic vector search on MemoryEntity records.
# Uses MariaDB's native VECTOR search with cosine distance.
# Falls back gracefully when embeddings are unavailable.
#
# Two query shapes (step 2 of docs/plans/mariadb-vector-search-plan.md):
# - exact (the default, and always with a filter): every embedded row is compared, so a WHERE
#   loses no recall;
# - ann, only when the operator set `vector_search_mode` to ann (AppSettings.vector_search_ann?),
#   the call has no filter, and the table has its VECTOR KEY: an inner query reads the k nearest
#   rows from the HNSW index (VectorQuery.nearest_sql), and the outer query applies `embedded_at`,
#   the distance threshold (or the observations' status and grouping) and the limit to them. It is
#   approximate: it can miss a close row the index doesn't reach.
#
#   strategy = VectorSearchStrategy.new
#   strategy.search("deploy pipeline", limit: 40)   # => [SearchResult(entity:, distance:), ...]
#   strategy.search_observations("deploy pipeline") # => [entity_id, ...]
class VectorSearchStrategy
  SearchResult = Struct.new(:entity, :distance, keyword_init: true)

  # Filter out vector results with cosine distance above this threshold.
  # Cosine distance range: 0 (identical) to 2 (opposite).
  # 0.85 removes weak semantic matches that introduce cross-project noise.
  MAX_COSINE_DISTANCE = 0.85

  def initialize(embedding_service: EmbeddingService.instance)
    @embedding_service = embedding_service
    @logger = Rails.logger
  end

  # Semantic search: embed the query, then find nearest entities.
  # @param query [String] Natural language query
  # @param limit [Integer] Max results
  # @param entity_type [String, nil] When provided, restrict results to this entity_type (exact scan)
  # @param scope [ActiveRecord::Relation, nil] MemoryEntity relation to search within
  #   (SearchFilter#entity_scope); a WHERE on the exact scan, so no recall is lost
  # @return [Array<SearchResult>] Ordered by cosine distance (smallest = most similar)
  def search(query, limit: 20, entity_type: nil, scope: nil)
    return [] unless EmbeddingService.vector_enabled?

    query_vector = @embedding_service.embed(query)
    return [] unless query_vector

    literal = VectorQuery.literal(query_vector)
    entities = if entity_type.blank? && scope.nil? && ann?(:memory_entities)
      nearest_entities(literal, limit)
    else
      exact_entities(literal, limit, entity_type, scope)
    end

    entities.map { |e| SearchResult.new(entity: e, distance: e[:vec_distance].to_f) }
  rescue StandardError => e
    @logger.error "VectorSearchStrategy: #{e.message}"
    []
  end

  # Search observations semantically.
  # @param perspective [String, nil] only observations of this perspective (exact scan)
  # @param scope [ActiveRecord::Relation, nil] MemoryEntity relation the observations' entities
  #   must belong to (SearchFilter#entity_scope), joined into the exact scan
  # @return [Array<Integer>] Entity IDs whose observations match
  def search_observations(query, limit: 50, perspective: nil, scope: nil)
    return [] unless EmbeddingService.vector_enabled?

    query_vector = @embedding_service.embed(query)
    return [] unless query_vector

    literal = VectorQuery.literal(query_vector)
    return nearest_observation_owners(literal, limit) if perspective.blank? && scope.nil? && ann?(:memory_observations)

    exact_observation_owners(literal, limit, perspective, scope)
  rescue StandardError => e
    @logger.error "VectorSearchStrategy#search_observations: #{e.message}"
    []
  end

  private

  # Checked only for unfiltered calls: a filtered search stays exact whatever the setting says.
  def ann?(table)
    AppSettings.vector_search_ann? && VectorQuery.index_ready?(table)
  end

  # The exact scan, as before 1.98.0 but for the literal (same rows, same order).
  def exact_entities(literal, limit, entity_type, scope)
    # Untyped searches must not filter `entity_type IS NULL` (matches nothing).
    entities = MemoryEntity.with_embedding
    entities = entities.and(scope) if scope
    entities = entities.where(entity_type: entity_type) if entity_type.present?
    entities
      .select("memory_entities.*", Arel.sql("VEC_DISTANCE_COSINE(embedding, #{literal}) AS vec_distance"))
      .having("vec_distance < ?", MAX_COSINE_DISTANCE)
      .order(Arel.sql("(vec_distance + 0) ASC"))
      .limit(limit)
  end

  # The ann shape: the index's k nearest rows, then `embedded_at`, the threshold and the limit.
  # Unembedded rows (NaN distance) fail the threshold too, but they can use up k: k grows by
  # their count.
  def nearest_entities(literal, limit)
    k = VectorQuery.ann_k(limit, dropped: VectorQuery.capped_count(MemoryEntity.missing_embedding))
    MemoryEntity.with_embedding
                .joins(nearest_join(:memory_entities, literal, k))
                .select("memory_entities.*", "nearest.vec_distance")
                .where("nearest.vec_distance < ?", MAX_COSINE_DISTANCE)
                .order(Arel.sql("nearest.vec_distance ASC"))
                .limit(limit)
  end

  def exact_observation_owners(literal, limit, perspective, scope)
    # ORDER BY must repeat the distance expression: pluck rewrites SELECT,
    # so ordering on the `vec_distance` alias raises "Unknown column".
    distance = "MIN(VEC_DISTANCE_COSINE(memory_observations.embedding, #{literal}))"

    observations = MemoryObservation
                   .active
                   .with_embedding
    observations = observations.where(perspective: perspective) if perspective.present?
    observations = observations.joins(:memory_entity).merge(scope) if scope
    observations
      .select(:memory_entity_id, Arel.sql("#{distance} AS vec_distance"))
      .group(:memory_entity_id)
      .order(Arel.sql("#{distance} ASC"))
      .limit(limit)
      .pluck(:memory_entity_id)
  end

  # The ann shape: the index's k nearest observations, then the active, embedded ones grouped by
  # entity. k grows by the rows that outer filter drops (unembedded or not active).
  def nearest_observation_owners(literal, limit)
    dropped = VectorQuery.capped_count(MemoryObservation.missing_embedding) +
              VectorQuery.capped_count(MemoryObservation.where.not(status: MemoryObservation::ACTIVE_STATUS))
    k = VectorQuery.ann_k(limit, dropped: dropped)
    MemoryObservation.active
                     .with_embedding
                     .joins(nearest_join(:memory_observations, literal, k))
                     .group(:memory_entity_id)
                     .order(Arel.sql("MIN(nearest.vec_distance) ASC"))
                     .limit(limit)
                     .pluck(:memory_entity_id)
  end

  # The inner query as a derived table `nearest`, joined to its own table by id. Trusted SQL: the
  # literal is hex digits (VectorQuery.literal), k an Integer and the table one of the two with a
  # VECTOR KEY (VectorQuery.nearest_sql refuses any other).
  def nearest_join(table, literal, k)
    Arel.sql("INNER JOIN (#{VectorQuery.nearest_sql(table, literal, k: k)}) nearest ON nearest.id = #{table}.id")
  end
end
