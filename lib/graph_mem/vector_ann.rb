# frozen_string_literal: true

module GraphMem
  # Step 2's ANN search path (docs/plans/done/mariadb-vector-search-plan.md), deferred by Steve on
  # 2026-12-02 and kept as tooling only: `graph_mem:vector_bench` times it next to the exact search.
  # The app never calls it: searches stay exact (VectorSearchStrategy).
  #
  # The shape is VectorQuery's ann shape (since 1.98.0's step 3, which `suggest_merges` uses in its
  # `ann` mode): an inner `ORDER BY VEC_DISTANCE_COSINE(embedding, <literal>) LIMIT k` over a whole
  # table (VectorQuery.nearest_sql), the one MariaDB serves from the HNSW index, then the filters in
  # an outer query. Unembedded placeholders hold the zero vector (NaN distance), so the outer query
  # tests `embedded_at`, and k grows by the rows it drops (VectorQuery.ann_k).
  #
  #   literal = VectorQuery.literal(query_vector)
  #   GraphMem::VectorAnn.entity_ids(literal, 40)          # => [12, 7, ...] (nearest first)
  #   GraphMem::VectorAnn.observation_owner_ids(literal, 40)
  module VectorAnn
    module_function

    # The entity channel: the index's k nearest entities, then `embedded_at`, the search's distance
    # threshold and the limit.
    #
    # @param literal [String]
    # @param limit [Integer]
    # @return [Array<Integer>] entity ids, nearest first
    def entity_ids(literal, limit)
      k = VectorQuery.ann_k(limit, dropped: VectorQuery.capped_count(MemoryEntity.missing_embedding))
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
      dropped = VectorQuery.capped_count(MemoryObservation.missing_embedding) +
                VectorQuery.capped_count(MemoryObservation.where.not(status: MemoryObservation::ACTIVE_STATUS))
      MemoryObservation.active.with_embedding.joins(nearest_join("memory_observations", literal, VectorQuery.ann_k(limit, dropped: dropped)))
                       .group(:memory_entity_id).order(Arel.sql("MIN(nearest.vec_distance) ASC")).limit(limit).pluck(:memory_entity_id)
    end

    # The inner query as the derived table `nearest`, joined to its own table by id.
    def nearest_join(table, literal, k)
      Arel.sql("INNER JOIN (#{VectorQuery.nearest_sql(table, literal, k: k)}) nearest ON nearest.id = #{table}.id")
    end
  end
end
