# frozen_string_literal: true

require "rails_helper"

# Step 2 of docs/plans/mariadb-vector-search-plan.md moved VectorSearchStrategy's query vector from
# `VEC_FromText('<text>')` to a binary literal (VectorQuery.literal): the text is parsed again for
# every row a query reads unless a HAVING references it. With the default vector_search_mode (exact),
# and whenever a search has a filter, the results must stay the 1.97.0 ones: the same rows, in the same
# order, at the same distances. These examples run the 1.97.0 queries (copied below) next to the
# strategy, on the clustered fixture (spec/support/vector_index_fixture.rb), for every probe.
RSpec.describe "VectorSearchStrategy's exact path against 1.97.0", :with_test_embeddings do
  include_context "vector index fixture"

  # VectorSearchStrategy#search as of 1.97.0, its rows as [id, distance].
  def search_197(vector, limit:, entity_type: nil, scope: nil)
    distance_sql = MemoryEntity.sanitize_sql_array(
      [ "VEC_DISTANCE_COSINE(embedding, VEC_FromText(?)) AS vec_distance", "[#{vector.join(',')}]" ]
    )
    entities = MemoryEntity.with_embedding
    entities = entities.and(scope) if scope
    entities = entities.where(entity_type: entity_type) if entity_type.present?
    entities.select("memory_entities.*", Arel.sql(distance_sql)).having("vec_distance < ?", 0.85)
            .order(Arel.sql("(vec_distance + 0) ASC")).limit(limit).map { |entity| [ entity.id, entity[:vec_distance].to_f ] }
  end

  # VectorSearchStrategy#search_observations as of 1.97.0.
  def search_observations_197(vector, limit:, perspective: nil, scope: nil)
    vector_sql = "[#{vector.join(',')}]"
    distance_sql = MemoryObservation.sanitize_sql_array(
      [ "MIN(VEC_DISTANCE_COSINE(memory_observations.embedding, VEC_FromText(?))) AS vec_distance", vector_sql ]
    )
    order_sql = MemoryObservation.sanitize_sql_array(
      [ "MIN(VEC_DISTANCE_COSINE(memory_observations.embedding, VEC_FromText(?))) ASC", vector_sql ]
    )
    observations = MemoryObservation.active.with_embedding
    observations = observations.where(perspective: perspective) if perspective.present?
    observations = observations.joins(:memory_entity).merge(scope) if scope
    observations.select(:memory_entity_id, Arel.sql(distance_sql)).group(:memory_entity_id)
                .order(Arel.sql(order_sql)).limit(limit).pluck(:memory_entity_id)
  end

  def strategy_for(vector)
    VectorSearchStrategy.new(embedding_service: instance_double(EmbeddingService, embed: vector))
  end

  def rows(results) = results.map { |result| [ result.entity.id, result.distance ] }

  let(:probes) { Array.new(@fixture.clusters) { |cluster| @fixture.probe(cluster) } }
  let(:scope) { MemoryEntity.where(entity_type: GraphMem::VectorBench::Fixture::TYPES.first(3)) }

  it "builds, from the binary literal, the float32 vector VEC_FromText builds from the text" do
    connection = ActiveRecord::Base.connection
    random = Random.new(7)
    vectors = probes + Array.new(20) { Array.new(GraphMem::VectorBench::Fixture::DIMS) { (random.rand * 2) - 1 } }
    vectors.each do |vector|
      text = connection.quote("[#{vector.join(',')}]")
      expect(connection.select_value("SELECT VEC_FromText(#{text}) = #{VectorQuery.literal(vector)}")).to eq(1)
    end
  end

  it "returns the 1.97.0 entity rows, in their order, at their distances (untyped, typed, scoped; every row)" do
    probes.each_with_index do |probe, index|
      strategy = strategy_for(probe)
      type = GraphMem::VectorBench::Fixture::TYPES[index % 10]
      [ 40, VectorIndexFixture::ENTITIES ].each do |limit|
        expect(rows(strategy.search("SynthQuery", limit: limit))).to eq(search_197(probe, limit: limit))
      end
      expect(rows(strategy.search("SynthQuery", limit: 40, entity_type: type))).to eq(search_197(probe, limit: 40, entity_type: type))
      expect(rows(strategy.search("SynthQuery", limit: 40, scope: scope))).to eq(search_197(probe, limit: 40, scope: scope))
    end
  end

  it "returns the 1.97.0 observation owners in their order (unfiltered, scoped, one perspective; every owner)" do
    probes.each do |probe|
      strategy = strategy_for(probe)
      [ 40, VectorIndexFixture::ENTITIES ].each do |limit|
        expect(strategy.search_observations("SynthQuery", limit: limit)).to eq(search_observations_197(probe, limit: limit))
      end
      expect(strategy.search_observations("SynthQuery", limit: 40, scope: scope)).to eq(search_observations_197(probe, limit: 40, scope: scope))
    end
    MemoryObservation.where(id: MemoryObservation.order(:id).limit(300).pluck(:id)).update_all(perspective: "experience")
    expect(strategy_for(probes.first).search_observations("SynthQuery", limit: 40, perspective: "experience"))
      .to eq(search_observations_197(probes.first, limit: 40, perspective: "experience")).and(be_present)
  end

  describe "with vector_search_mode ann" do
    before { AppSettings.vector_search_mode = "ann" }

    it "stays exact, as in 1.97.0, for a search with a type, a scope or a perspective" do
      MemoryObservation.where(id: MemoryObservation.order(:id).limit(300).pluck(:id)).update_all(perspective: "experience")
      probes.first(5).each_with_index do |probe, index|
        strategy = strategy_for(probe)
        type = GraphMem::VectorBench::Fixture::TYPES[index]
        statements = vector_distance_sql do
          expect(rows(strategy.search("SynthQuery", limit: 40, entity_type: type))).to eq(search_197(probe, limit: 40, entity_type: type))
          expect(rows(strategy.search("SynthQuery", limit: 40, scope: scope))).to eq(search_197(probe, limit: 40, scope: scope))
          expect(strategy.search_observations("SynthQuery", limit: 40, scope: scope)).to eq(search_observations_197(probe, limit: 40, scope: scope))
          expect(strategy.search_observations("SynthQuery", limit: 40, perspective: "experience"))
            .to eq(search_observations_197(probe, limit: 40, perspective: "experience"))
        end
        expect(statements.grep(/nearest/)).to be_empty
      end
    end

    it "stays exact, as in 1.97.0, when the table has no VECTOR KEY" do
      allow(VectorQuery).to receive(:index_ready?).and_return(false)
      probe = probes.first
      expect(rows(strategy_for(probe).search("SynthQuery", limit: 40))).to eq(search_197(probe, limit: 40))
      expect(strategy_for(probe).search_observations("SynthQuery", limit: 40)).to eq(search_observations_197(probe, limit: 40))
    end
  end
end
