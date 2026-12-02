# frozen_string_literal: true

require "rails_helper"

# ANN against exact on the clustered fixture (spec/support/vector_index_fixture.rb), steps 1 and 2 of
# docs/plans/mariadb-vector-search-plan.md, on the VECTOR KEYs of db/structure.sql (M=16 since 1.98.0,
# EmbeddingIndexManager::INDEX_M; the server's mhnsw_ef_search, 20). One probe per cluster and table:
# a fresh vector near the cluster's center. The raw index shape is `ORDER BY VEC_DISTANCE_COSINE(...)
# LIMIT 10`; the search `ann` path is VectorSearchStrategy with vector_search_mode ann; exact is the top
# 10 of the embedded rows. The index's graph is built in insert order with its own randomness, so recall
# varies from run to run on the same rows: the measured floor sits well under the lowest run.
RSpec.describe "Vector index recall against exact search", :with_test_embeddings do
  include_context "vector index fixture"

  before(:all) do
    @recall = VectorIndexFixture::TABLES.index_with do |table|
      Array.new(@fixture.clusters) do |cluster|
        probe = @fixture.probe(cluster)
        ann = VectorIndexFixture.nearest_ids(table, probe)
        exact = VectorIndexFixture.nearest_ids(table, probe, exact: true)
        { ann: ann.size, exact: exact.size, recall: (ann & exact).size / VectorIndexFixture::K.to_f }
      end
    end
  end

  let(:per_probe) { @recall.transform_values { |probes| probes.pluck(:recall) } }
  let(:average) { per_probe.values.flatten.sum / per_probe.values.flatten.size }

  it "answers 10 rows per probe through the index, at a recall@10 above the measured floor" do
    VectorIndexFixture::TABLES.each do |table|
      expect(index_keys([ nearest_sql(table, @fixture.probe(0)) ])).to eq([ "idx_#{table}_embedding" ])
    end
    expect(@recall.values.flatten.pluck(:ann, :exact)).to all(eq([ 10, 10 ]))
    expect(average).to be >= VectorIndexFixture::MEASURED_RECALL_FLOOR, "recall@10 #{average.round(3)} per probe: #{per_probe}"
  end

  # Decision 4 of the plan: >= 0.8 average recall@10, no probe below 0.5, for the search `ann` path
  # (both channels: entity search and observation search) against its exact path. PR C's tuning: the
  # inner LIMIT k = max(limit × 4, 100) + the rows the outer filter drops (VectorQuery.ann_k), on
  # VECTOR KEYs built with M=16. Measured over repeated runs (each builds a new graph): the default M,
  # 6, left probes at 0 whatever k or mhnsw_ef_search (the graph breaks into islands, one per
  # cluster); M=16 cleared the bar in every run.
  it "clears the Decision 4 bar on the search ann path: average recall@10 >= 0.8, no probe below 0.5" do
    recall = Array.new(@fixture.clusters) do |cluster|
      # Every embedding call answers the probe vector.
      strategy = VectorSearchStrategy.new(embedding_service: instance_double(EmbeddingService, embed: @fixture.probe(cluster)))
      run = ->(mode) do
        AppSettings.vector_search_mode = mode
        [ strategy.search("SynthQuery", limit: VectorIndexFixture::K).map { |result| result.entity.id },
          strategy.search_observations("SynthQuery", limit: VectorIndexFixture::K) ]
      end
      exact = run.call("exact")
      ann = nil
      statements = vector_distance_sql { ann = run.call("ann") }
      expect(index_keys(statements)).to match_array(EmbeddingIndexStatus::INDEX_NAMES.values)
      expect(exact.map(&:size)).to all(eq(VectorIndexFixture::K))
      ann.zip(exact).map { |found, expected| (found & expected).size / VectorIndexFixture::K.to_f }
    end

    entities, observations = recall.transpose
    all = entities + observations
    average = all.sum / all.size
    expect([ average, all.min ]).to satisfy("average >= 0.8 and min >= 0.5, got #{average.round(3)} / entities #{entities} / observations #{observations}") { |avg, min|
      avg >= 0.8 && min >= 0.5
    }
  end

  # The index returns its nearest rows before the WHERE applies, and the LIMIT caps them. This is why
  # searches with a filter (a type, a project scope, a perspective) stay exact scans. With the WHERE
  # inside, MariaDB keeps walking the graph: on the M=6 index of 1.93.5 it returned 136-198 of the 200
  # rows (30 local runs), only 38-135 of them exact; on the M=16 index (1.98.0) it returns all 200, but
  # only 180-195 of them exact (9 local runs). The index's top 10 filtered afterwards (step 2's inner
  # query) keeps 20-34.
  it "returns fewer of the exact rows with a one-type filter, so filtered searches stay exact" do
    rows = Array.new(@fixture.clusters) do |cluster|
      probe = @fixture.probe(cluster)
      filter = "entity_type = #{ActiveRecord::Base.connection.quote(GraphMem::VectorBench::Fixture::TYPES[cluster % 10])}"
      exact = nearest_ids("memory_entities", probe, where: filter, exact: true)
      {
        exact: exact.size,
        index_with_where: (nearest_ids("memory_entities", probe, where: filter, force: true) & exact).size,
        where_outside: nearest_ids("memory_entities", probe, outside: filter).size
      }
    end

    forced = nearest_sql("memory_entities", @fixture.probe(0), where: "entity_type = 'SynthType0'", force: true)
    expect(index_keys([ forced ])).to eq([ "idx_memory_entities_embedding" ])
    expect(rows.pluck(:exact)).to all(eq(10))
    expect(rows.sum { |row| row[:index_with_where] }).to be < rows.sum { |row| row[:exact] }
    expect(rows.sum { |row| row[:where_outside] }).to be < rows.sum { |row| row[:exact] } / 2
  end
end
