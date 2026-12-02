# frozen_string_literal: true

module GraphMem
  # Step 2's ANN search path (docs/plans/mariadb-vector-search-plan.md), deferred by Steve on
  # 2026-12-02 and kept as tooling only: `graph_mem:vector_bench` times it next to the exact search,
  # and `graph_mem:vector_recall` measures the index's recall on the configured database. The app
  # never calls it: searches stay exact (VectorSearchStrategy).
  #
  # The shape: an inner `ORDER BY VEC_DISTANCE_COSINE(embedding, <literal>) LIMIT k` over a whole
  # table, the one MariaDB serves from the HNSW index (a WHERE, a HAVING or `+ 0` keeps the index
  # out), then the filters in an outer query. Unembedded placeholders hold the zero vector (NaN
  # distance), so the outer query tests `embedded_at`, and k grows by the rows it drops.
  #
  #   literal = VectorQuery.literal(query_vector)
  #   GraphMem::VectorAnn.entity_ids(literal, 40)          # => [12, 7, ...] (nearest first)
  #   GraphMem::VectorAnn.observation_owner_ids(literal, 40)
  #   GraphMem::VectorAnn.nearest_sql("memory_entities", literal, k: 100)
  module VectorAnn
    # k = max(limit × K_FACTOR, MIN_K) + the rows the outer filter drops, at most MAX_K (or the limit).
    K_FACTOR = 4
    MIN_K = 100
    MAX_K = 1_000
    TABLES = EmbeddingIndexStatus::INDEX_NAMES.keys.map(&:to_s).freeze

    module_function

    # @param table [String, Symbol] memory_entities or memory_observations
    # @param literal [String] VectorQuery.literal's output (hex digits only)
    # @param k [Integer] the LIMIT
    # @return [String] `SELECT id, … AS vec_distance FROM <table> ORDER BY vec_distance LIMIT k`
    # @raise [ArgumentError] a table without a VECTOR KEY
    def nearest_sql(table, literal, k:)
      table = TABLES.find { |name| name == table.to_s } || raise(ArgumentError, "no vector index on #{table}")
      "SELECT id, VEC_DISTANCE_COSINE(embedding, #{literal}) AS vec_distance FROM #{table} ORDER BY vec_distance LIMIT #{Integer(k)}"
    end

    # @param limit [Integer] the rows the outer query returns
    # @param dropped [Integer] the rows the outer filter may drop
    # @return [Integer] the inner LIMIT
    def k(limit, dropped: 0)
      ([ limit * K_FACTOR, MIN_K ].max + dropped).clamp(..[ MAX_K, limit ].max)
    end

    # The entity channel: the index's k nearest entities, then `embedded_at`, the search's distance
    # threshold and the limit.
    #
    # @param literal [String]
    # @param limit [Integer]
    # @return [Array<Integer>] entity ids, nearest first
    def entity_ids(literal, limit)
      k = k(limit, dropped: MemoryEntity.missing_embedding.limit(MAX_K).count)
      MemoryEntity.with_embedding.joins(nearest_join("memory_entities", literal, k))
                  .where("nearest.vec_distance < ?", VectorSearchStrategy::MAX_COSINE_DISTANCE)
                  .order(Arel.sql("nearest.vec_distance ASC")).limit(limit).pluck(:id)
    end

    # The observation channel: the index's k nearest observations, then the active, embedded ones
    # grouped by entity, ranked by their closest fact.
    #
    # @param literal [String]
    # @param limit [Integer]
    # @return [Array<Integer>] entity ids, nearest first
    def observation_owner_ids(literal, limit)
      dropped = MemoryObservation.missing_embedding.limit(MAX_K).count +
                MemoryObservation.where.not(status: MemoryObservation::ACTIVE_STATUS).limit(MAX_K).count
      MemoryObservation.active.with_embedding.joins(nearest_join("memory_observations", literal, k(limit, dropped: dropped)))
                       .group(:memory_entity_id).order(Arel.sql("MIN(nearest.vec_distance) ASC")).limit(limit).pluck(:memory_entity_id)
    end

    # The inner query as the derived table `nearest`, joined to its own table by id.
    def nearest_join(table, literal, k)
      Arel.sql("INNER JOIN (#{nearest_sql(table, literal, k: k)}) nearest ON nearest.id = #{table}.id")
    end
  end
end
