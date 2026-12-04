# frozen_string_literal: true

module GraphMem
  # `graph_mem:vector_recall`: a read-only check of how well the HNSW index (the VECTOR KEYs) finds
  # this database's own nearest neighbours, so an operator can judge an ANN search mode on real data
  # (step 2 of docs/plans/done/mariadb-vector-search-plan.md, deferred on 2026-12-02 after the same
  # reading on a live graph).
  #
  # For memory_entities and memory_observations it picks PROBES random embedded rows (seeded) and,
  # for each probe vector, compares the exact top 10 (every embedded row, `+ 0` keeps the index out)
  # with the index's inner `ORDER BY VEC_DISTANCE_COSINE(...) LIMIT K` (VectorQuery.nearest_sql), whose
  # outer query drops unembedded rows and the probe itself. For observations it also compares the
  # entity channel search uses: entities ranked by their closest active fact.
  #
  # With MERGE=1 (1.98.0, "Decisions (Dec 3, 2026)") it checks `suggest_merges`' ann path instead, the
  # reading an operator takes before setting `suggest_merges_mode` to ann: per probe entity (a random
  # embedded entity with at least one exact candidate), the candidates SuggestMergesScan's ann path finds
  # (the index's inner LIMIT K, then the same type, `id > ?`, `embedded_at` and the THRESHOLD outside)
  # against its exact path's (up to 3 each), as the share of the exact ones found. K defaults to the
  # app's own (SuggestMergesScan.ann_k).
  #
  # It runs inside ActiveRecord::Base.while_preventing_writes, with the SQL log off, reads ids, types,
  # vectors and distances only, and prints counts: rows, the index M, and per channel and K the
  # average and lowest recall, the probes below 0.5 and the perfect probes. Never a name or a text.
  #
  #   options = GraphMem::VectorRecall::Options.from_env("PROBES" => "50", "K" => "40,100,160")
  #   puts GraphMem::VectorRecall.new(options).call # => "## Vector index recall …"
  #   puts GraphMem::VectorRecall.new(GraphMem::VectorRecall::Options.from_env("MERGE" => "1")).call
  #   # => "## suggest_merges' ann path against exact …"
  class VectorRecall
    # Raised when the check can't run: the VECTOR KEYs are missing.
    class Refused < StandardError; end

    # @!attribute probes [Integer] probe rows per table (MERGE: probe entities with an exact candidate)
    # @!attribute seed [Integer] the random seed that picks them
    # @!attribute ks [Array<Integer>, nil] the inner LIMITs compared (nil with MERGE: the app's)
    # @!attribute merge [Boolean] check suggest_merges' ann path instead of the search channels
    # @!attribute threshold [Float] MERGE: suggest_merges' threshold
    Options = Struct.new(:probes, :seed, :ks, :merge, :threshold, keyword_init: true) do
      # @param env [Hash{String => String}] PROBES (default 50), SEED (default 1), K (default 100, with
      #   MERGE the app's; a comma-separated list), MERGE (1: suggest_merges' ann path), THRESHOLD (with
      #   MERGE; default 0.3, suggest_merges' default; above 0, at most 1)
      # @return [Options]
      # @raise [ArgumentError] a value that isn't a positive integer (SEED may be 0), or a THRESHOLD out of range
      def self.from_env(env)
        positive = ->(key, raw) { Integer(raw.to_s.strip).tap { |value| raise ArgumentError, "#{key} must be positive" unless value.positive? } }
        merge = env["MERGE"].to_s.strip == "1"
        threshold = Float(env.fetch("THRESHOLD", SuggestMergesTool::DEFAULT_THRESHOLD))
        raise ArgumentError, "THRESHOLD must be above 0 and at most 1" unless threshold.positive? && threshold <= 1

        ks = env["K"].present? || !merge ? env.fetch("K", "100").to_s.split(",").map { |raw| positive.call("K", raw) }.uniq : nil
        new(probes: positive.call("PROBES", env.fetch("PROBES", 50)), seed: Integer(env.fetch("SEED", 1)), ks: ks, merge: merge, threshold: threshold)
      end
    end

    TOP = 10
    # MERGE: at most PROBES × MERGE_TRIES entities are tried for probes with an exact candidate.
    MERGE_TRIES = 20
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

        @options.merge ? merge_report(*measure_merge) : report(measure)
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

        Decision 4's bar for an ANN search (docs/plans/done/mariadb-vector-search-plan.md): average >= 0.8 and no probe below 0.5, per channel.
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

    # MERGE: walks the embedded entities in a seeded random order, keeps those with an exact candidate as
    # probes, and records per K the share of the exact candidates the ann path finds.
    # @return [Array(Hash{Integer => Array<Float>}, Integer, Array<Integer>)] recall per K, entities tried, the Ks
    def measure_merge
      ks = @options.ks || [ SuggestMergesScan.ann_k ]
      recall = Hash.new { |hash, k| hash[k] = [] }
      tried = 0
      probes = 0
      merge_probe_order.each do |id|
        break if probes >= @options.probes || tried >= @options.probes * MERGE_TRIES

        tried += 1
        anchor, vector, exact = merge_exact(id)
        next if exact.empty?

        probes += 1
        ks.each { |k| recall[k] << ((exact & merge_ann(anchor, vector, k)).size / exact.size.to_f) }
      end
      [ recall, tried, ks ]
    end

    def merge_probe_order
      @connection.select_values("SELECT id FROM memory_entities WHERE embedded_at IS NOT NULL ORDER BY id").map(&:to_i)
                 .shuffle(random: Random.new(@options.seed))
    end

    # @return [Array(MemoryEntity, Array<Float>, Array<Integer>)] the probe (id and type), its vector and
    #   the exact path's candidate ids
    def merge_exact(id)
      anchor = MemoryEntity.select(:id, :entity_type).find(id)
      vector = MemoryEntity.stored_vector(id)
      [ anchor, vector, SuggestMergesScan.candidates(anchor, vector, threshold: @options.threshold, exact: true).map(&:id) ]
    end

    def merge_ann(anchor, vector, k)
      SuggestMergesScan.candidates(anchor, vector, threshold: @options.threshold, exact: false, ann_k: k).map(&:id)
    end

    def merge_report(recall, tried, ks)
      variables = @connection.select_rows("SHOW VARIABLES LIKE 'mhnsw%'").to_h
      probes = recall.values.first&.size.to_i
      app_k = SuggestMergesScan.ann_k
      rows = ks.map do |k|
        label = k == app_k ? "#{k} (the app's)" : k.to_s
        values = recall[k]
        next "| #{label} | 0 | – | – | – | – |" if values.empty?

        "| #{label} | #{values.size} | #{(values.sum / values.size).round(3)} | #{values.min.round(2)} | " \
          "#{values.count { |value| value < 0.5 }} | #{values.count { |value| value == 1.0 }} |"
      end
      <<~MD
        ## suggest_merges' ann path against exact (`graph_mem:vector_recall MERGE=1`)

        Read-only: ran inside `ActiveRecord::Base.while_preventing_writes`; it read ids, types, vectors and distances and prints counts only.
        MariaDB #{@connection.select_value('SELECT VERSION()')}; VECTOR KEYs built with #{index_m(variables)}; `mhnsw_ef_search` #{variables['mhnsw_ef_search']}, `mhnsw_max_cache_size` #{variables['mhnsw_max_cache_size'].to_i / 1.megabyte} MiB. Per probe entity, `suggest_merges`' candidates (up to #{SuggestMergesScan::CANDIDATES_PER_ENTITY}: same type, higher id, embedded, cosine distance below #{@options.threshold}) on the `ann` path (the index's inner `LIMIT K`, the filters outside) against the `exact` path: the share of the exact candidates found. Probes: random embedded entities with at least one exact candidate (seed #{@options.seed}); #{tried} tried, #{probes} had one.

        | Table | Rows | Embedded |
        |---|---:|---:|
        | memory_entities | #{count('memory_entities')} | #{count('memory_entities', 'embedded_at IS NOT NULL')} |

        | K | Probes | Average | Lowest probe | Probes below 0.5 | Perfect probes |
        |---|---:|---:|---:|---:|---:|
        #{rows.join("\n")}

        Decision 4's bar before setting `suggest_merges_mode` to ann (docs/plans/done/mariadb-vector-search-plan.md, "Decisions (Dec 3, 2026)"): average >= 0.8 and no probe below 0.5. Few probes make a weak reading: raise PROBES, or THRESHOLD.
      MD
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
