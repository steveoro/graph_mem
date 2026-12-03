# frozen_string_literal: true

module GraphMem
  # `graph_mem:vector_recall`: a read-only check of how well the HNSW index (the VECTOR KEYs) finds
  # this database's own nearest neighbours, so an operator can judge an ANN search mode on real data
  # (step 2 of docs/plans/mariadb-vector-search-plan.md, deferred on 2026-12-02 after the same
  # reading on a live graph).
  #
  # For memory_entities and memory_observations it picks PROBES random embedded rows (seeded) and,
  # for each probe vector, compares the exact top 10 (every embedded row, `+ 0` keeps the index out)
  # with the index's inner `ORDER BY VEC_DISTANCE_COSINE(...) LIMIT K` (VectorQuery.nearest_sql), whose
  # outer query drops unembedded rows and the probe itself. For observations it also compares the
  # entity channel search uses: entities ranked by their closest active fact.
  #
  # It runs inside ActiveRecord::Base.while_preventing_writes, with the SQL log off, reads ids,
  # vectors and distances only, and prints counts: rows, the index M, and per channel and K the
  # average and lowest recall@10, the probes below 0.5 and the perfect probes. Never a name or a text.
  #
  #   options = GraphMem::VectorRecall::Options.from_env("PROBES" => "50", "K" => "40,100,160")
  #   puts GraphMem::VectorRecall.new(options).call # => "## Vector index recall …"
  class VectorRecall
    # Raised when the check can't run: the VECTOR KEYs are missing.
    class Refused < StandardError; end

    # @!attribute probes [Integer] probe rows per table
    # @!attribute seed [Integer] the random seed that picks them
    # @!attribute ks [Array<Integer>] the inner LIMITs compared
    Options = Struct.new(:probes, :seed, :ks, keyword_init: true) do
      # @param env [Hash{String => String}] PROBES (default 50), SEED (default 1), K (default 100; a
      #   comma-separated list)
      # @return [Options]
      # @raise [ArgumentError] a value that isn't a positive integer (SEED may be 0)
      def self.from_env(env)
        positive = ->(key, raw) { Integer(raw.to_s.strip).tap { |value| raise ArgumentError, "#{key} must be positive" unless value.positive? } }
        new(probes: positive.call("PROBES", env.fetch("PROBES", 50)), seed: Integer(env.fetch("SEED", 1)),
            ks: env.fetch("K", "100").to_s.split(",").map { |raw| positive.call("K", raw) }.uniq)
      end
    end

    TOP = 10
    TABLES = VectorQuery::TABLES
    # The rows of the report: a table's own rows, and observations' entity channel.
    CHANNELS = {
      "memory_entities" => "memory_entities",
      "memory_observations" => "memory_observations",
      "entities_by_closest_fact" => "entities by their closest fact (observations)"
    }.freeze

    # @param options [Options]
    # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter]
    def initialize(options, connection: ActiveRecord::Base.connection)
      @options = options
      @connection = connection
    end

    # @return [String] the Markdown report
    # @raise [Refused] the VECTOR KEYs are missing
    def call
      logger = ActiveRecord::Base.logger
      ActiveRecord::Base.logger = nil
      ActiveRecord::Base.while_preventing_writes do
        missing = EmbeddingIndexStatus::INDEX_NAMES.reject { |table, index| EmbeddingIndexStatus.index_exists?(table.to_s, index) }.values
        raise Refused, "the VECTOR KEYs are missing (#{missing.join(', ')}); run embeddings:add_indexes first" if missing.any?

        report(measure)
      end
    ensure
      ActiveRecord::Base.logger = logger
    end

    private

    def measure
      recall = Hash.new { |hash, key| hash[key] = Hash.new { |by_k, k| by_k[k] = [] } }
      TABLES.each do |table|
        probe_ids(table).each do |id|
          literal = VectorQuery.literal(@connection.select_value("SELECT embedding FROM #{table} WHERE id = #{Integer(id)}").to_s.unpack("e*"))
          channels = { table => [ exact_rows(table, literal, id), ->(k) { nearest_rows(table, literal, id, k) } ] }
          if table == "memory_observations"
            channels["entities_by_closest_fact"] = [ exact_owners(literal, id), ->(k) { nearest_owners(literal, id, k) } ]
          end
          channels.each do |channel, (exact, nearest)|
            next if exact.empty?

            @options.ks.each { |k| recall[channel][k] << ((exact & nearest.call(k)).size / exact.size.to_f) }
          end
        end
      end
      recall
    end

    def probe_ids(table)
      ids = @connection.select_values("SELECT id FROM #{table} WHERE embedded_at IS NOT NULL ORDER BY id").map(&:to_i)
      ids.sample(@options.probes, random: Random.new(@options.seed))
    end

    def exact_rows(table, literal, probe)
      @connection.select_values("SELECT id FROM #{table} WHERE embedded_at IS NOT NULL AND id <> #{probe} " \
                                "ORDER BY (VEC_DISTANCE_COSINE(embedding, #{literal}) + 0) LIMIT #{TOP}").map(&:to_i)
    end

    def nearest_rows(table, literal, probe, k)
      @connection.select_values("SELECT nearest.id FROM (#{VectorQuery.nearest_sql(table, literal, k: k)}) nearest " \
                                "INNER JOIN #{table} ON #{table}.id = nearest.id " \
                                "WHERE #{table}.embedded_at IS NOT NULL AND nearest.id <> #{probe} " \
                                "ORDER BY nearest.vec_distance LIMIT #{TOP}").map(&:to_i)
    end

    def exact_owners(literal, probe)
      @connection.select_values("SELECT memory_entity_id FROM memory_observations WHERE #{active_fact_sql('memory_observations', probe)} " \
                                "GROUP BY memory_entity_id ORDER BY MIN(VEC_DISTANCE_COSINE(embedding, #{literal})) LIMIT #{TOP}").map(&:to_i)
    end

    def nearest_owners(literal, probe, k)
      @connection.select_values("SELECT memory_observations.memory_entity_id FROM (#{VectorQuery.nearest_sql('memory_observations', literal, k: k)}) nearest " \
                                "INNER JOIN memory_observations ON memory_observations.id = nearest.id " \
                                "WHERE #{active_fact_sql('memory_observations', probe)} " \
                                "GROUP BY memory_observations.memory_entity_id ORDER BY MIN(nearest.vec_distance) LIMIT #{TOP}").map(&:to_i)
    end

    def active_fact_sql(table, probe)
      "#{table}.status = #{@connection.quote(MemoryObservation::ACTIVE_STATUS)} AND #{table}.embedded_at IS NOT NULL AND #{table}.id <> #{probe}"
    end

    def report(recall)
      variables = @connection.select_rows("SHOW VARIABLES LIKE 'mhnsw%'").to_h
      <<~MD
        ## Vector index recall (`graph_mem:vector_recall`)

        Read-only: ran inside `ActiveRecord::Base.while_preventing_writes`; it read ids, vectors and distances and prints counts only.
        MariaDB #{@connection.select_value('SELECT VERSION()')}; VECTOR KEYs built with #{index_m(variables)}; `mhnsw_ef_search` #{variables['mhnsw_ef_search']}, `mhnsw_max_cache_size` #{variables['mhnsw_max_cache_size'].to_i / 1.megabyte} MiB. Up to #{@options.probes} probes per table (random embedded rows, seed #{@options.seed}): recall@#{TOP} of the index's inner `LIMIT K` against exact, the probe itself left out.

        | Table | Rows | Embedded |
        |---|---:|---:|
        #{TABLES.map { |table| "| #{table} | #{count(table)} | #{count(table, 'embedded_at IS NOT NULL')} |" }.join("\n")}

        | Channel | K | Probes | Average | Lowest probe | Probes below 0.5 | Perfect probes |
        |---|---:|---:|---:|---:|---:|---:|
        #{rows(recall).join("\n")}

        Decision 4's bar for an ANN search (docs/plans/mariadb-vector-search-plan.md): average >= 0.8 and no probe below 0.5, per channel.
      MD
    end

    def rows(recall)
      CHANNELS.flat_map do |channel, label|
        @options.ks.map do |k|
          values = recall.dig(channel, k) || []
          next "| #{label} | #{k} | 0 | – | – | – | – |" if values.empty?

          "| #{label} | #{k} | #{values.size} | #{(values.sum / values.size).round(3)} | #{values.min.round(2)} | " \
            "#{values.count { |value| value < 0.5 }} | #{values.count { |value| value == 1.0 }} |"
        end
      end
    end

    def count(table, condition = nil)
      @connection.select_value("SELECT COUNT(*) FROM #{table}#{" WHERE #{condition}" if condition}").to_i
    end

    # The M a VECTOR KEY was built with, as SHOW CREATE TABLE prints it: 11.8 minors print `M`='8' or
    # M=8, and nothing when the key uses the server's default.
    # @param create_table [String] a SHOW CREATE TABLE statement
    # @return [String, nil] the M, or nil when the statement names none
    def self.index_m_in(create_table)
      create_table[/VECTOR KEY[^\n]*?\s`?M`?\s*=\s*'?(\d+)/, 1]
    end

    def index_m(variables)
      built = TABLES.to_h do |table|
        m = self.class.index_m_in(@connection.select_rows("SHOW CREATE TABLE #{table}").first.last)
        [ table, "M=#{m || "#{variables['mhnsw_default_m']} (the server's default)"}" ]
      end
      return "#{built.values.first} on both tables" if built.values.uniq.one?

      built.map { |table, m| "#{m} on #{table}" }.join(" and ")
    end
  end
end
