# frozen_string_literal: true

# The vector-distance queries the app runs (steps 2 and 3 of docs/plans/mariadb-vector-search-plan.md).
#
# - #literal: the query vector as a binary literal of the packed float32 vector, as MariaDB stores it. A
#   `VEC_FromText('<text>')` that no HAVING references is parsed again for every row the query reads
#   (about 40-130 µs a row for 768 floats); the binary literal is parsed once, and it is the same float32
#   vector VEC_FromText builds from the same floats, so the distances are the same
#   (spec/db/vector_search_exact_identity_spec.rb).
# - #nearest: the rows of a relation nearest a vector, in one of two shapes. The caller passes `exact:`
#   from its own switch; this module reads no setting. The scoped checks (merge evidence,
#   contradictions, supersede, the summarizer's partners) always pass `exact: true`; `suggest_merges`
#   passes its `suggest_merges_mode`.
#   - exact: every row of the relation, with its distance, in an inner query; the threshold, the order
#     and the limit in an outer one. `(vec_distance + 0)` keeps the VECTOR KEY out (MariaDB may serve a
#     plain `ORDER BY <distance> LIMIT n` from the index, which is approximate and applies the WHERE
#     after its LIMIT).
#   - ann: the index's `ann_k` nearest rows of the whole table (#nearest_sql, the one shape MariaDB
#     serves from the HNSW index), then the relation's filters, the threshold, the order and the limit
#     outside. Approximate: a row the index misses, or one the filters keep that lies beyond its
#     `ann_k` nearest, is not returned.
# - #within: the rows of a relation within a distance, unordered (exact).
#
#   VectorQuery.literal([1.0, -2.5, 0]) # => "x'0000803f000020c000000000'"
#   VectorQuery.nearest(MemoryEntity.with_embedding.where(entity_type: "Task").select(:id, :name), vector,
#                       k: 3, exact: true, max_distance: 0.3).map { |row| [row.id, row[:vec_distance]] }
#   VectorQuery.nearest(relation, vector, k: 3, exact: false, max_distance: 0.3, ann_k: VectorQuery.ann_k(3))
module VectorQuery
  # ann_k = max(limit × K_FACTOR, MIN_K) + the rows the outer query drops, at most MAX_K (or the limit
  # when it is larger). PR C's k (GraphMem::VectorAnn, step 2's deferred search path).
  K_FACTOR = 4
  MIN_K = 100
  MAX_K = 1_000
  # The tables with a VECTOR KEY on `embedding`.
  TABLES = EmbeddingIndexStatus::INDEX_NAMES.keys.map(&:to_s).freeze
  # The column every row of #nearest and #within carries: `row[:vec_distance]`.
  DISTANCE = "vec_distance"

  module_function

  # @param vector [Array<Numeric>] the query vector
  # @return [String] an SQL hex literal of the packed float32 vector, "x'…'" (hex digits only)
  # @raise [TypeError] an element that isn't a number
  def literal(vector)
    "x'#{vector.pack('e*').unpack1('H*')}'"
  end

  # The rows of +relation+ nearest +vector+, nearest first.
  #
  # @param relation [ActiveRecord::Relation] MemoryEntity or MemoryObservation rows, with the caller's
  #   filters and, optionally, its select list (default: the model's columns, the vector left out).
  #   Conditions that name a column must qualify it with the table (hash conditions and Arel do).
  # @param vector [Array<Numeric>] the query vector (an embedded row's: a zero vector's distances are
  #   NaN, which no threshold keeps)
  # @param k [Integer] the most rows returned
  # @param exact [Boolean] true: rank every row of +relation+ (exact); false: only the index's +ann_k+
  #   nearest rows of the whole table (approximate)
  # @param max_distance [Float, nil] keep the rows strictly nearer than this (nil: no threshold)
  # @param ann_k [Integer, nil] the inner LIMIT of the ann shape (default: #ann_k of +k+ plus the
  #   table's unembedded rows); ignored when +exact+
  # @return [ActiveRecord::Relation] rows with a `vec_distance` attribute (Float), nearest first; the
  #   ann shape's rows carry only the selected columns too
  # @raise [ArgumentError] a model whose table has no VECTOR KEY
  def nearest(relation, vector, k:, exact:, max_distance: nil, ann_k: nil)
    table = table_of(relation)
    if exact
      scored(relation, literal(vector), max_distance).order(Arel.sql("(#{table}.#{DISTANCE} + 0) ASC")).limit(Integer(k))
    else
      ann_k ||= VectorQuery.ann_k(k, dropped: capped_count(relation.model.missing_embedding))
      approximate(relation, literal(vector), max_distance, Integer(ann_k)).limit(Integer(k))
    end
  end

  # The rows of +relation+ within +max_distance+ of +vector+, in no particular order (exact).
  #
  # @param relation (see #nearest)
  # @param vector (see #nearest)
  # @param max_distance [Float]
  # @return [ActiveRecord::Relation] rows with a `vec_distance` attribute
  def within(relation, vector, max_distance:)
    scored(relation, literal(vector), max_distance)
  end

  # @param limit [Integer] the rows the outer query returns
  # @param dropped [Integer] the rows the outer query may drop (see #capped_count)
  # @return [Integer] the inner LIMIT of the ann shape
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

  # The inner query of the ann shape: the k rows nearest the vector, unfiltered, so MariaDB reads them
  # from the table's VECTOR KEY. Rows are `id` and `vec_distance`; unembedded placeholders hold the zero
  # vector, whose distance is NaN, so the outer query must test `embedded_at`.
  #
  # @param table [String, Symbol] memory_entities or memory_observations
  # @param literal [String] #literal's output (hex digits only)
  # @param k [Integer] the LIMIT
  # @return [String]
  # @raise [ArgumentError] a table without a VECTOR KEY
  def nearest_sql(table, literal, k:)
    table = TABLES.find { |name| name == table.to_s } || raise(ArgumentError, "no vector index on #{table}")
    "SELECT id, VEC_DISTANCE_COSINE(embedding, #{literal}) AS #{DISTANCE} FROM #{table} ORDER BY #{DISTANCE} LIMIT #{Integer(k)}"
  end

  # @param table [String, Symbol] memory_entities or memory_observations
  # @return [Boolean] true when the table has its VECTOR KEY
  def index_ready?(table)
    index = EmbeddingIndexStatus::INDEX_NAMES[table.to_sym]
    index.present? && EmbeddingIndexStatus.index_exists?(table.to_s, index)
  end

  # The relation's rows with their distance (inner), under the threshold (outer). The outer query reads
  # the inner one as a table of the model's own name, so its rows load as the model.
  def scored(relation, literal, max_distance)
    table = table_of(relation)
    inner = relation.except(:order, :limit, :offset)
                    .select(*columns_of(relation), Arel.sql("VEC_DISTANCE_COSINE(#{table}.embedding, #{literal}) AS #{DISTANCE}"))
    outer = relation.model.unscoped.from(Arel.sql("(#{inner.to_sql}) #{table}")).select(Arel.sql("#{table}.*"))
    max_distance.nil? ? outer : outer.where("#{table}.#{DISTANCE} < ?", max_distance)
  end

  def approximate(relation, literal, max_distance, ann_k)
    table = table_of(relation)
    rows = relation.except(:order, :limit, :offset)
                   .select(*columns_of(relation), Arel.sql("nearest.#{DISTANCE} AS #{DISTANCE}"))
                   .joins(Arel.sql("INNER JOIN (#{nearest_sql(table, literal, k: ann_k)}) nearest ON nearest.id = #{table}.id"))
                   .order(Arel.sql("nearest.#{DISTANCE} ASC"))
    max_distance.nil? ? rows : rows.where("nearest.#{DISTANCE} < ?", max_distance)
  end

  # The caller's select list, else the model's columns (EmbeddingColumn leaves the vector out).
  def columns_of(relation)
    return [] if relation.select_values.any?

    relation.model.column_names.map { |name| relation.model.arel_table[name] }
  end

  def table_of(relation)
    TABLES.find { |name| name == relation.model.table_name } || raise(ArgumentError, "no vector index on #{relation.model.table_name}")
  end

  private_class_method :scored, :approximate, :columns_of, :table_of
end
