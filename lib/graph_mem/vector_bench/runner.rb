# frozen_string_literal: true

module GraphMem
  module VectorBench
    # `graph_mem:vector_bench`, step 1 of docs/plans/done/mariadb-vector-search-plan.md: seeds the
    # synthetic Fixture into the scratch database (Sandbox) and measures, as Markdown for a PR body:
    # - search latency, p50/p95 per channel: the exact queries (the real VectorSearchStrategy and
    #   EntityMergeEvidence calls, and suggest_merges' per-entity query), step 2's deferred ANN path
    #   (GraphMem::VectorAnn) and the raw index shape (`ORDER BY VEC_DISTANCE_COSINE(...) LIMIT n`),
    #   with whether EXPLAIN shows the index;
    # - recall@k of the raw index shape against exact, recall of the ANN path against the exact
    #   search, and the rows a one-type filter keeps;
    # - write cost: single-row inserts and embedding writes (EmbeddingService#store_vector's UPDATE),
    #   rows/s and p50/p95, with the VECTOR KEYs and again after EmbeddingIndexManager.drop_indexes!;
    # - row loading (1.98.0, step 4): typical loads with every column, as 1.97.0 read them, and with the
    #   default select that leaves the vector out (RowLoad);
    # - suggest_merges (1.98.0, step 3): SuggestMergesScan's exact and ann paths, per entity and per call
    #   (the default limit, and every entity under the time budget), and the ann candidates' share of the
    #   exact ones.
    # The VECTOR KEYs and triggers are installed by EmbeddingIndexManager (embeddings:add_indexes), at
    # the server's default M, or rebuilt at INDEX_M= to compare.
    #
    #   GraphMem::VectorBench::Runner.new(Runner::Options.from_env(ENV)).call # => "## Vector bench …"
    class Runner
      # The run's knobs, from ENV (see the rake task's description).
      Options = Struct.new(:rows, :observations, :clusters, :probes, :writes, :k, :seed, :target, :keep_db, :index_m, keyword_init: true) do
        # @param env [Hash{String => String}]
        # @return [Options]
        # @raise [ArgumentError] a value that isn't a positive integer
        def self.from_env(env)
          number = ->(key, default) { Integer(env.fetch(key, default)).tap { |value| raise ArgumentError, "#{key} must be positive" unless value.positive? } }
          rows = number.call("ROWS", 10_000)
          new(rows: rows, observations: number.call("OBSERVATIONS", rows), clusters: number.call("CLUSTERS", 50),
              probes: number.call("PROBES", 20), writes: number.call("WRITES", 500), k: number.call("K", 10),
              seed: number.call("SEED", 1), target: env["DB"], keep_db: env["KEEP_DB"] == "1",
              index_m: (number.call("INDEX_M", nil) if env["INDEX_M"].present?))
        end
      end

      # Every embedding call answers the probe vector (VectorSearchStrategy's embedding_service).
      ProbeEmbedding = Struct.new(:vector) do
        # @return [Array<Float>]
        def embed(_text) = vector
      end

      TABLES = %w[memory_entities memory_observations].freeze
      SEARCH_LIMIT = 40 # HybridSearchStrategy runs each channel at limit * 2 (search's default 20)
      MERGE_THRESHOLD = 0.3 # suggest_merges' default
      MERGE_BUDGET = 30 # suggest_merges_time_budget_seconds' default
      MERGE_RECALL_PROBES = 100
      STAMP = "'2026-01-02 00:00:00.000000'"

      # @param options [Options]
      # @param log [IO] progress lines
      def initialize(options, log: $stderr)
        @options = options
        @log = log
      end

      # @return [String] the Markdown report
      # @raise [Sandbox::Refused]
      def call
        started = clock
        Sandbox.new(target: @options.target, keep_db: @options.keep_db).run do |sandbox|
          progress("scratch database #{sandbox.target}: installing the VECTOR KEYs (EmbeddingIndexManager)")
          install_indexes!
          @server = server_settings
          seed!
          progress("writes with the VECTOR KEYs")
          @writes = { with: write_cost }
          progress("search latency, recall")
          @merge_k = SuggestMergesScan.ann_k
          @latency = latency
          @recall = recall
          @path_recall = path_recall
          @hazard = hazard
          progress("suggest_merges calls, exact and ann (up to #{MERGE_BUDGET} s each)")
          @merges = merges
          progress("row loading, with every column and with the default select")
          @loads = RowLoad.new(connection, probes: @options.probes).call
          progress("embeddings:drop_indexes, then writes without the VECTOR KEYs")
          @drop_ms = timed { EmbeddingIndexManager.drop_indexes! }
          @writes[:without] = write_cost
        end
        @elapsed = clock - started
        Report.new(self).to_markdown
      end

      # @return [Hash] what Report prints (after #call)
      def results
        { options: @options, server: @server, seed_ms: @seed_ms, latency: @latency, recall: @recall, path_recall: @path_recall, hazard: @hazard,
          loads: @loads, writes: @writes, drop_ms: @drop_ms, elapsed: @elapsed, merge_scan: @fixture.entity_ids.size, merges: @merges }
      end

      private

      def connection = ActiveRecord::Base.connection

      def install_indexes!
        EmbeddingIndexManager.drop_indexes!
        result = EmbeddingIndexManager.add_indexes!
        raise Sandbox::Refused, "the VECTOR KEYs didn't converge: #{result[:message]}" unless result[:converged]
        return unless @options.index_m

        EmbeddingIndexStatus::INDEX_NAMES.each do |table, index|
          connection.execute("ALTER TABLE #{table} DROP INDEX #{index}, ADD VECTOR INDEX #{index} (embedding) M=#{Integer(@options.index_m)} DISTANCE=cosine")
        end
      end

      def seed!
        @fixture = Fixture.new(entities: @options.rows, observations: @options.observations, clusters: @options.clusters, seed: @options.seed)
        progress("seeding #{@options.rows} entities and #{@options.observations} observations")
        @seed_ms = timed { @fixture.insert!(connection) }
        @probes = Array.new(@options.probes) { |index| @fixture.probe(index) }
        ids = @fixture.entity_ids
        @anchors = MemoryEntity.where(id: Array.new(@options.probes) { |index| ids[index * ids.size / @options.probes] }).to_a
      end

      def server_settings
        variables = connection.select_rows("SHOW VARIABLES LIKE 'mhnsw%'").to_h
        # The M the bench built with, else the one SHOW CREATE TABLE names (11.8 minors print it as
        # `M`='8' or M=8), else the server's default.
        index_m = @options.index_m || GraphMem::VectorRecall.index_m_in(connection.select_rows("SHOW CREATE TABLE memory_entities").first.last)
        { version: connection.select_value("SELECT VERSION()"), m: variables["mhnsw_default_m"], index_m: index_m || variables["mhnsw_default_m"],
          ef_search: variables["mhnsw_ef_search"], cache: variables["mhnsw_max_cache_size"].to_i }
      end

      # One timed run per probe (after one untimed warm-up), and whether its statements use the index.
      def latency
        channels.transform_values do |run|
          statements = capture { run.call(0) }
          { ms: Array.new(@options.probes) { |index| timed { run.call(index) } }, index: index_used?(statements) }
        end
      end

      def channels
        search = ->(index) { VectorSearchStrategy.new(embedding_service: ProbeEmbedding.new(@probes[index])) }
        {
          entity_exact: ->(index) { search.call(index).search("SynthQuery", limit: SEARCH_LIMIT) },
          entity_typed: ->(index) { search.call(index).search("SynthQuery", limit: SEARCH_LIMIT, entity_type: Fixture::TYPES[index % 10]) },
          entity_search_ann: ->(index) { VectorAnn.entity_ids(VectorQuery.literal(@probes[index]), SEARCH_LIMIT) },
          entity_ann: ->(index) { connection.select_rows(ann_sql("memory_entities", @probes[index], SEARCH_LIMIT)) },
          entity_ann_binary: ->(index) { connection.select_rows(ann_sql("memory_entities", @probes[index], SEARCH_LIMIT, binary: true)) },
          observation_exact: ->(index) { search.call(index).search_observations("SynthQuery", limit: SEARCH_LIMIT) },
          observation_search_ann: ->(index) { VectorAnn.observation_owner_ids(VectorQuery.literal(@probes[index]), SEARCH_LIMIT) },
          observation_ann: ->(index) { connection.select_rows(ann_sql("memory_observations", @probes[index], SEARCH_LIMIT)) },
          merge_exact: ->(index) { merge_candidates(anchor(index), exact: true) },
          merge_ann: ->(index) { merge_candidates(anchor(index), exact: false) },
          merge_evidence: ->(index) { EntityMergeEvidence.candidates_for(anchor(index)) }
        }
      end

      # An embedded entity, spread over the id range (the per-entity queries scan `id > ?`).
      def anchor(index) = @anchors[index % @anchors.size]

      # suggest_merges' per-entity query (SuggestMergesScan.candidates, the MCP tool's same-type shape), as
      # the scan runs it for each entity: its stored vector read, then the exact or the ann path.
      def merge_candidates(entity, exact:)
        SuggestMergesScan.candidates(entity, MemoryEntity.stored_vector(entity.id), threshold: MERGE_THRESHOLD, exact: exact,
                                                                                    ann_k: (@merge_k unless exact))
      end

      # Two suggest_merges calls per path: the default limit, and one past every pair, so the scan runs
      # over every entity or until the time budget stops it. Then the ann candidates' share of the exact
      # ones, on up to MERGE_RECALL_PROBES entities spread over the id range that have an exact candidate.
      def merges
        paths = { exact: true, ann: false }.to_h do |path, exact|
          calls = { default: SuggestMergesTool::DEFAULT_LIMIT, every: 10_000_000 }.transform_values do |limit|
            result = nil
            ms = timed { result = SuggestMergesScan.new(threshold: MERGE_THRESHOLD, limit: limit, exact: exact, budget_seconds: MERGE_BUDGET).call }
            { ms: ms, pairs: result.suggestions.size, checked: result.checked, total: @fixture.entity_ids.size, stopped: result.stopped }
          end
          [ path, calls ]
        end
        paths.merge(k: @merge_k, recall: merge_recall)
      end

      def merge_recall
        ids = @fixture.entity_ids
        step = [ ids.size / MERGE_RECALL_PROBES, 1 ].max
        MemoryEntity.where(id: ids.each_slice(step).map(&:first)).select(:id, :entity_type).filter_map do |entity|
          exact = merge_candidates(entity, exact: true).map(&:id)
          (exact & merge_candidates(entity, exact: false).map(&:id)).size / exact.size.to_f if exact.any?
        end
      end

      # The raw index shape, as step 2 plans it: the distance selected as `d`, the vector as the app
      # sends it (VEC_FromText of the text literal), or as a binary literal.
      def ann_sql(table, vector, limit, binary: false)
        literal = binary ? Fixture.binary_sql(vector) : "VEC_FromText(#{connection.quote(Fixture.text(vector))})"
        "SELECT id, VEC_DISTANCE_COSINE(embedding, #{literal}) AS d FROM #{table} ORDER BY d LIMIT #{limit}"
      end

      def recall
        TABLES.index_with do |table|
          @probes.map do |probe|
            ann = connection.select_values(Fixture.nearest_sql(table, probe, k: @options.k))
            exact = connection.select_values(Fixture.nearest_sql(table, probe, k: @options.k, exact: true))
            (ann & exact).size / @options.k.to_f
          end
        end
      end

      # The deferred ANN path (GraphMem::VectorAnn) against the exact search, per channel, at the
      # recall K and at the search channels' limit: the share of the exact results it finds.
      def path_recall
        [ @options.k, SEARCH_LIMIT ].uniq.product(%i[search search_observations]).to_h do |limit, method|
          values = @probes.map do |probe|
            exact = VectorSearchStrategy.new(embedding_service: ProbeEmbedding.new(probe)).public_send(method, "SynthQuery", limit: limit)
            exact = exact.map { |result| result.entity.id } if method == :search
            literal = VectorQuery.literal(probe)
            ann = method == :search ? VectorAnn.entity_ids(literal, limit) : VectorAnn.observation_owner_ids(literal, limit)
            exact.empty? ? 1.0 : (exact & ann).size / exact.size.to_f
          end
          [ [ method, limit ], values ]
        end
      end

      # The rows a one-type filter keeps: exact, the index with the WHERE (and how many of those are
      # in the exact top k), and the index's top k filtered afterwards.
      def hazard
        @probes.each_with_index.each_with_object(Hash.new(0)) do |(probe, index), rows|
          filter = "entity_type = #{connection.quote(Fixture::TYPES[index % 10])}"
          exact = connection.select_values(Fixture.nearest_sql("memory_entities", probe, k: @options.k, where: filter, exact: true))
          forced = connection.select_values(Fixture.nearest_sql("memory_entities", probe, k: @options.k, where: filter, force: true))
          rows[:exact] += exact.size
          rows[:index] += forced.size
          rows[:index_exact] += (forced & exact).size
          rows[:outside] += connection.select_values(Fixture.nearest_sql("memory_entities", probe, k: @options.k, outside: filter)).size
        end
      end

      # Single-row writes as the app makes them: an INSERT that leaves the vector column out (since 1.98.0,
      # EmbeddingColumn; the column's default, the zero vector, or NULL without the index), then
      # store_vector's compare-and-set UPDATE. Removed after.
      def write_cost
        owner = @fixture.entity_ids.first
        TABLES.to_h do |table|
          inserts = []
          embeds = []
          ids = Array.new(@options.writes) do |index|
            text = connection.quote(Fixture.text(@fixture.probe(index)))
            id = nil
            inserts << timed { id = connection.insert(insert_sql(table, index, owner)) }
            embeds << timed { connection.update("UPDATE #{table} SET embedding = VEC_FromText(#{text}), embedded_at = UTC_TIMESTAMP(6) WHERE id = #{id} AND updated_at = #{STAMP}") }
            id
          end
          (table == "memory_entities" ? MemoryEntity : MemoryObservation).where(id: ids).delete_all
          [ table, { insert: inserts, embed: embeds } ]
        end
      end

      def insert_sql(table, index, owner)
        if table == "memory_entities"
          "INSERT INTO memory_entities (name, entity_type, created_at, updated_at) VALUES ('SynthWrite#{index}', 'SynthType0', #{STAMP}, #{STAMP})"
        else
          "INSERT INTO memory_observations (content, memory_entity_id, created_at, updated_at) VALUES ('SynthWrite#{index}', #{owner}, #{STAMP}, #{STAMP})"
        end
      end

      def capture(&block)
        statements = []
        callback = ->(*, payload) { statements << payload[:sql].to_s if payload[:sql].to_s.match?(/VEC_DISTANCE/i) }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
        statements
      end

      def index_used?(statements) = Fixture.index_keys(connection, statements.uniq.first(3)).any?

      def timed
        started = clock
        yield
        (clock - started) * 1000
      end

      def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def progress(line)
        @log.puts("[vector_bench] #{line}")
      end
    end
  end
end
