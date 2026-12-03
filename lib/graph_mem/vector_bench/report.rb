# frozen_string_literal: true

module GraphMem
  module VectorBench
    # The Markdown of a `graph_mem:vector_bench` run (Runner#results), for a PR body.
    #
    #   Report.new(runner).to_markdown # => "## Vector bench: 10,000 entities, …"
    class Report
      CHANNELS = {
        entity_exact: [ "Entity search", "`VectorSearchStrategy#search`, limit %<limit>d (exact)" ],
        entity_typed: [ "Entity search, one type", "`#search(entity_type:)`, limit %<limit>d (exact)" ],
        entity_search_ann: [ "Entity search", "deferred ANN path (`GraphMem::VectorAnn`), limit %<limit>d" ],
        entity_ann: [ "Entity search", "raw index shape, `ORDER BY d LIMIT %<limit>d`" ],
        entity_ann_binary: [ "Entity search", "the same, the vector as a binary literal" ],
        observation_exact: [ "Observation search", "`#search_observations`, limit %<limit>d (exact)" ],
        observation_search_ann: [ "Observation search", "deferred ANN path (`GraphMem::VectorAnn`), limit %<limit>d" ],
        observation_ann: [ "Observation search", "raw index shape, `ORDER BY d LIMIT %<limit>d`" ],
        merge_exact: [ "`suggest_merges`, one entity", "`SuggestMergesScan`, exact (the default)" ],
        merge_ann: [ "`suggest_merges`, one entity", "`SuggestMergesScan`, ann path (`suggest_merges_mode` ann)" ],
        merge_evidence: [ "Merge evidence, one entity", "`EntityMergeEvidence.candidates_for` (exact)" ]
      }.freeze
      LOADS = {
        project_entities: "One project's entities, `where(project_id:).to_a`",
        project_with_observations: "The same with their observations, `includes(:memory_observations)`",
        entity_with_observations: "The entity with the most observations, with them",
        embedded_entities: "Every embedded entity, `with_embedding.to_a` (`suggest_merges`' scan)"
      }.freeze
      SELECTS = { every_column: "every column (1.97.0)", default: "default, no vector (1.98.0)" }.freeze

      # @param runner [Runner] a runner after #call
      def initialize(runner)
        @results = runner.results
        @options = @results[:options]
      end

      # @return [String]
      def to_markdown
        [ header, latency, recall, merges, writes, row_loading ].join("\n\n") << "\n"
      end

      private

      def header
        server = @results[:server]
        seeded = @options.rows + @options.observations
        <<~MD.chomp
          ## Vector bench: #{number(@options.rows)} entities, #{number(@options.observations)} observations

          MariaDB #{server[:version]}; VECTOR KEYs built with M=#{server[:index_m]} (`mhnsw_default_m` #{server[:m]}), `mhnsw_ef_search` #{server[:ef_search]}, `mhnsw_max_cache_size` #{server[:cache] / 1.megabyte} MiB. Synthetic rows (`GraphMem::VectorBench::Fixture`): #{@options.clusters} clusters, 5% zero-vector placeholders, 10 types, seed #{@options.seed}; #{@options.probes} probes per channel; the run took #{duration(@results[:elapsed])}. Seeding with the VECTOR KEYs (multi-row INSERTs of #{Fixture::BATCH}): #{number(seeded)} rows in #{duration(@results[:seed_ms] / 1000)}, #{number(seeded / (@results[:seed_ms] / 1000))} rows/s.
        MD
      end

      def latency
        rows = CHANNELS.map do |key, (channel, query)|
          sample = @results[:latency].fetch(key)
          "| #{channel} | #{format(query, limit: Runner::SEARCH_LIMIT)} | #{sample[:index] ? 'yes' : 'no'} | #{ms(percentile(sample[:ms], 0.5))} | #{ms(percentile(sample[:ms], 0.95))} |"
        end
        per_entity = percentile(@results[:latency][:merge_exact][:ms], 0.5)
        <<~MD.chomp
          ### Search latency

          | Channel | Query | Index | p50 ms | p95 ms |
          |---|---|---|---:|---:|
          #{rows.join("\n")}

          One `suggest_merges` call that finds fewer than `limit` pairs runs the per-entity query for each of the #{number(@results[:merge_scan])} embedded entities: about #{duration(@results[:merge_scan] * per_entity / 1000)} at the p50.
        MD
      end

      def recall
        rows = @results[:recall].map do |table, values|
          "| #{table} | #{(values.sum / values.size).round(3)} | #{values.min.round(2)} | #{values.count { |value| value < 0.5 }} of #{values.size} |"
        end
        hazard = @results[:hazard]
        <<~MD.chomp
          ### Recall@#{@options.k} of the raw index shape against exact

          | Table | Average | Lowest probe | Probes below 0.5 |
          |---|---:|---:|---:|
          #{rows.join("\n")}

          Step 2's deferred ANN path (`GraphMem::VectorAnn`: the index's k nearest rows, then the search's filters outside, k = max(limit × 4, 100) plus the rows they drop) against the exact search, the share of the exact results it finds:

          | Channel | Limit | Average | Lowest probe | Probes below 0.5 |
          |---|---:|---:|---:|---:|
          #{path_rows.join("\n")}

          Decision 4's bar: average >= 0.8 and no probe below 0.5. With a one-type filter (one of 10 types, top #{@options.k}, #{@options.probes} probes) exact returns #{hazard[:exact]} rows, the index with the WHERE (FORCE INDEX) #{hazard[:index]} (#{hazard[:index_exact]} of them in the exact top #{@options.k}), and the index's top #{@options.k} filtered afterwards #{hazard[:outside]}.
        MD
      end

      def path_rows
        @results[:path_recall].map do |(method, limit), values|
          "| `##{method}` | #{limit} | #{(values.sum / values.size).round(3)} | #{values.min.round(2)} | #{values.count { |value| value < 0.5 }} of #{values.size} |"
        end
      end

      # suggest_merges' two paths (1.98.0, step 3), per entity and per call, and the ann path's share.
      def merges
        merges = @results[:merges]
        exact_ms = @results[:latency][:merge_exact][:ms]
        ann_ms = @results[:latency][:merge_ann][:ms]
        recall = merges[:recall]
        <<~MD.chomp
          ### `suggest_merges` (`SuggestMergesScan`, threshold #{Runner::MERGE_THRESHOLD})

          | | exact (the default) | ann (`suggest_merges_mode` ann, inner `LIMIT #{merges[:k]}`) |
          |---|---:|---:|
          | One entity's candidates, p50 / p95 | #{ms(percentile(exact_ms, 0.5))} / #{ms(percentile(exact_ms, 0.95))} ms | #{ms(percentile(ann_ms, 0.5))} / #{ms(percentile(ann_ms, 0.95))} ms |
          | One call, limit #{SuggestMergesTool::DEFAULT_LIMIT} (the default) | #{merge_call(merges[:exact][:default])} | #{merge_call(merges[:ann][:default])} |
          | One call past every pair, #{Runner::MERGE_BUDGET} s budget | #{merge_call(merges[:exact][:every])} | #{merge_call(merges[:ann][:every])} |
          | Every entity, estimated (entities × p50) | #{duration(@results[:merge_scan] * percentile(exact_ms, 0.5) / 1000)} | #{duration(@results[:merge_scan] * percentile(ann_ms, 0.5) / 1000)} |

          The ann path's candidates against the exact path's, on #{recall.size} entities spread over the id range that have an exact candidate (synthetic data: the share of the exact candidates found): average #{recall.empty? ? '–' : (recall.sum / recall.size).round(3)}, lowest #{recall.min&.round(2) || '–'}, #{recall.count { |value| value < 0.5 }} below 0.5, #{recall.count { |value| value == 1.0 }} perfect. On a live graph, `bin/rails graph_mem:vector_recall MERGE=1` gives the reading that decides ann (Decision 4's bar: average >= 0.8, no probe below 0.5).
        MD
      end

      def merge_call(call)
        stop = call[:stopped] ? ", stopped by the budget" : ""
        time = call[:ms] < 1000 ? "#{ms(call[:ms])} ms" : duration(call[:ms] / 1000)
        "#{time}: #{number(call[:checked])} of #{number(call[:total])} entities checked, #{number(call[:pairs])} pairs#{stop}"
      end

      def writes
        rows = Runner::TABLES.flat_map do |table|
          { insert: "INSERT (no vector)", embed: "embedding UPDATE (`store_vector`)" }.flat_map do |kind, label|
            { with: "yes", without: "no" }.map do |state, keys|
              sample = @results[:writes].fetch(state).fetch(table).fetch(kind)
              "| #{table} | #{label} | #{keys} | #{number(sample.size / (sample.sum / 1000))} | #{ms(percentile(sample, 0.5))} | #{ms(percentile(sample, 0.95))} |"
            end
          end
        end
        <<~MD.chomp
          ### Write cost (#{number(@options.writes)} single-row writes per table)

          | Table | Write | VECTOR KEYs | rows/s | p50 ms | p95 ms |
          |---|---|---|---:|---:|---:|
          #{rows.join("\n")}

          `EmbeddingIndexManager.drop_indexes!` (`embeddings:drop_indexes`) on the seeded tables took #{duration(@results[:drop_ms] / 1000)}.
        MD
      end

      def row_loading
        rows = LOADS.flat_map do |key, label|
          load = @results[:loads].fetch(key)
          SELECTS.map.with_index do |(select, name), index|
            sample = load.fetch(select)
            first = index.zero?
            "| #{label if first} | #{number(load[:rows]) if first} | #{name} | #{ms(percentile(sample[:ms], 0.5))} | #{ms(percentile(sample[:ms], 0.95))} | " \
              "#{number(sample[:objects])} | #{bytes(sample[:malloced])} | #{bytes(sample[:sent])} |"
          end
        end
        <<~MD.chomp
          ### Row loading (#{@options.probes} runs per load and select)

          | Load | Rows | Select | p50 ms | p95 ms | Objects allocated | Bytes malloc'd | Sent by MariaDB |
          |---|---:|---|---:|---:|---:|---:|---:|
          #{rows.join("\n")}

          Rows: the entities plus observations one load returns. "Every column" is how 1.97.0 loaded them, the 3 KB vector included; the default select leaves `embedding` out since 1.98.0 (`EmbeddingColumn`). For one load: the objects Ruby allocates and the bytes it mallocs for them (GC off during the load; a string short enough to sit in its object slot isn't malloc'd, the vector is), and `Bytes_sent` on the server. One project: the entities of one synthetic type, given to a Project root.
        MD
      end

      # Nearest-rank percentile.
      def percentile(values, share)
        sorted = values.sort
        sorted[[ (share * sorted.size).ceil - 1, 0 ].max]
      end

      def ms(value) = format("%.2f", value)

      def bytes(value) = ActiveSupport::NumberHelper.number_to_human_size(value)

      def number(value) = ActiveSupport::NumberHelper.number_to_delimited(value.round)

      def duration(seconds)
        seconds < 60 ? format("%.1f s", seconds) : format("%d min %d s", seconds / 60, seconds % 60)
      end
    end
  end
end
