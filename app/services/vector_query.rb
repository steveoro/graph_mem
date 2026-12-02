# frozen_string_literal: true

# The pieces of a vector-distance query that the search channels share (step 2 of
# docs/plans/mariadb-vector-search-plan.md):
#
# - the query vector as a binary literal (packed float32, as MariaDB stores it). A
#   `VEC_FromText('<text>')` that no HAVING references is parsed again for every row the query
#   reads (about 40-130 µs a row for 768 floats); the binary literal is parsed once, and it is the
#   same float32 vector VEC_FromText would build from the same floats, so the distances are the same;
# - the inner `ORDER BY distance LIMIT k` over a whole table, the one shape MariaDB serves from the
#   HNSW index (the VECTOR KEY). Any WHERE, HAVING or `+ 0` keeps the index out, so the caller
#   applies its filters to these k rows in an outer query;
# - k: generous, because the index is approximate and the outer filters drop rows.
#
#   literal = VectorQuery.literal(query_vector)        # => "x'cdcc4c3e…'"
#   k = VectorQuery.ann_k(40, dropped: 12)             # => 172
#   VectorQuery.nearest_sql(:memory_entities, literal, k: k)
#   # => "SELECT id, VEC_DISTANCE_COSINE(embedding, x'…') AS vec_distance FROM memory_entities ORDER BY vec_distance LIMIT 172"
module VectorQuery
  # k = max(limit × K_FACTOR, MIN_K) + the rows the outer filters drop, at most MAX_K (or limit when
  # a caller asks for more). Tuned in PR C: with the VECTOR KEYs built at
  # EmbeddingIndexManager::INDEX_M, this k clears Decision 4's recall bar on the clustered fixture
  # (spec/db/vector_index_recall_spec.rb); `mhnsw_ef_search` (20) is below every k, and MariaDB
  # searches at least LIMIT candidates, so the session value is left alone.
  K_FACTOR = 4
  MIN_K = 100
  MAX_K = 1_000

  module_function

  # @param vector [Array<Numeric>] the query vector
  # @return [String] an SQL hex literal of the packed float32 vector, "x'…'" (hex digits only)
  # @raise [TypeError] an element that isn't a number
  def literal(vector)
    "x'#{vector.pack('e*').unpack1('H*')}'"
  end

  # @param limit [Integer] the rows the outer query returns
  # @param dropped [Integer] the rows the outer filters may drop (see #capped_count)
  # @return [Integer] the inner LIMIT
  def ann_k(limit, dropped: 0)
    ([ limit * K_FACTOR, MIN_K ].max + dropped).clamp(..[ MAX_K, limit ].max)
  end

  # Counts a relation's rows up to MAX_K (more can't change #ann_k), through its index.
  #
  # @param relation [ActiveRecord::Relation]
  # @return [Integer]
  def capped_count(relation)
    relation.limit(MAX_K).count
  end

  # The inner query: the k rows nearest to the vector, unfiltered, so MariaDB reads them from the
  # table's VECTOR KEY. Rows are `id` and `vec_distance`; unembedded placeholders hold the zero
  # vector, whose distance is NaN, so the caller's outer query must test `embedded_at`.
  #
  # @param table [Symbol, String] memory_entities or memory_observations
  # @param literal [String] #literal's output
  # @param k [Integer] the LIMIT
  # @return [String]
  def nearest_sql(table, literal, k:)
    table = EmbeddingIndexStatus::INDEX_NAMES.keys.find { |name| name.to_s == table.to_s } || raise(ArgumentError, "no vector index on #{table}")
    "SELECT id, VEC_DISTANCE_COSINE(embedding, #{literal}) AS vec_distance FROM #{table} " \
      "ORDER BY vec_distance LIMIT #{Integer(k)}"
  end

  # @param table [Symbol, String] memory_entities or memory_observations
  # @return [Boolean] true when the table has its VECTOR KEY
  def index_ready?(table)
    index = EmbeddingIndexStatus::INDEX_NAMES[table.to_sym]
    index.present? && EmbeddingIndexStatus.index_exists?(table.to_s, index)
  end
end
