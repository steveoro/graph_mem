# frozen_string_literal: true

# Strategy for semantic vector search on MemoryEntity records.
# Uses MariaDB's native VECTOR search with cosine distance.
# Falls back gracefully when embeddings are unavailable.
#
# Both queries are exact scans: every embedded row is compared, so a WHERE (a type, a scope, a
# perspective) loses no recall. The query vector goes in as a binary literal (VectorQuery.literal,
# 1.98.0): a VEC_FromText('<text>') that no HAVING references is parsed again for every row read.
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
  # @param entity_type [String, nil] When provided, restrict results to this entity_type
  # @param scope [ActiveRecord::Relation, nil] MemoryEntity relation to search within
  #   (SearchFilter#entity_scope); a WHERE on the exact scan, so no recall is lost
  # @return [Array<SearchResult>] Ordered by cosine distance (smallest = most similar)
  def search(query, limit: 20, entity_type: nil, scope: nil)
    return [] unless EmbeddingService.vector_enabled?

    query_vector = @embedding_service.embed(query)
    return [] unless query_vector

    distance_sql = "VEC_DISTANCE_COSINE(embedding, #{VectorQuery.literal(query_vector)}) AS vec_distance"

    # Untyped searches must not filter `entity_type IS NULL` (matches nothing).
    entities = MemoryEntity.with_embedding
    entities = entities.and(scope) if scope
    entities = entities.where(entity_type: entity_type) if entity_type.present?
    entities = entities
      .select("memory_entities.*", Arel.sql(distance_sql))
      .having("vec_distance < ?", MAX_COSINE_DISTANCE)
      .order(Arel.sql("(vec_distance + 0) ASC"))
      .limit(limit)

    entities.map { |e| SearchResult.new(entity: e, distance: e[:vec_distance].to_f) }
  rescue StandardError => e
    @logger.error "VectorSearchStrategy: #{e.message}"
    []
  end

  # Search observations semantically.
  # @param scope [ActiveRecord::Relation, nil] MemoryEntity relation the observations' entities
  #   must belong to (SearchFilter#entity_scope), joined into the exact scan
  # @param facts [ActiveRecord::Relation, nil] MemoryObservation relation the facts must be in (SearchFilter#fact_scope)
  # @return [Array<Integer>] Entity IDs whose observations match
  def search_observations(query, limit: 50, perspective: nil, scope: nil, facts: nil)
    return [] unless EmbeddingService.vector_enabled?

    query_vector = @embedding_service.embed(query)
    return [] unless query_vector

    distance = "MIN(VEC_DISTANCE_COSINE(memory_observations.embedding, #{VectorQuery.literal(query_vector)}))"
    distance_sql = "#{distance} AS vec_distance"
    # ORDER BY must repeat the distance expression: pluck rewrites SELECT,
    # so ordering on the `vec_distance` alias raises "Unknown column".
    order_sql = "#{distance} ASC"

    observations = MemoryObservation
                   .active
                   .with_embedding
    observations = observations.where(perspective: perspective) if perspective.present?
    observations = observations.joins(:memory_entity).merge(scope) if scope
    observations = observations.where(id: facts.select(:id)) if facts
    observations
      .select(:memory_entity_id, Arel.sql(distance_sql))
      .group(:memory_entity_id)
      .order(Arel.sql(order_sql))
      .limit(limit)
      .pluck(:memory_entity_id)
  rescue StandardError => e
    @logger.error "VectorSearchStrategy#search_observations: #{e.message}"
    []
  end
end
