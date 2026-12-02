# frozen_string_literal: true

require "rails_helper"

RSpec.describe VectorSearchStrategy do
  let(:embedding_service) { instance_double(EmbeddingService) }
  let(:strategy) { described_class.new(embedding_service: embedding_service) }
  let(:fake_vector) { [ 0.1, 0.2, 0.3, 0.4 ] }

  describe "#search" do
    context "when vector is disabled" do
      before { allow(EmbeddingService).to receive(:vector_enabled?).and_return(false) }

      it "returns an empty array" do
        expect(strategy.search("test query")).to eq([])
      end
    end

    context "when vector is enabled but embed returns nil" do
      before do
        allow(EmbeddingService).to receive(:vector_enabled?).and_return(true)
        allow(embedding_service).to receive(:embed).and_return(nil)
      end

      it "returns an empty array" do
        expect(strategy.search("test query")).to eq([])
      end
    end

    context "when vector search raises an error" do
      before do
        allow(EmbeddingService).to receive(:vector_enabled?).and_return(true)
        allow(embedding_service).to receive(:embed).and_raise(StandardError, "DB error")
      end

      it "returns an empty array and does not raise" do
        expect { strategy.search("test query") }.not_to raise_error
        expect(strategy.search("test query")).to eq([])
      end
    end

    context "when vector search succeeds" do
      before do
        allow(EmbeddingService).to receive(:vector_enabled?).and_return(true)
        allow(embedding_service).to receive(:embed).and_return(fake_vector)
      end

      # 1.98.0: the query vector is a binary literal (packed float32), parsed once per query; a
      # VEC_FromText('<text>') was parsed again for every row read (spec/db/vector_search_exact_identity_spec.rb).
      it "builds SQL with VEC_DISTANCE_COSINE and the query vector as a binary literal" do
        relation = double("relation")
        allow(MemoryEntity).to receive(:with_embedding).and_return(relation)
        allow(relation).to receive(:where).and_return(relation)
        allow(relation).to receive(:select) do |*cols|
          expect(cols.map(&:to_s).join).to include("VEC_DISTANCE_COSINE")
          expect(cols.map(&:to_s).join).to include("x'#{fake_vector.pack('e*').unpack1('H*')}'")
          relation
        end
        allow(relation).to receive(:having).and_return(relation)
        allow(relation).to receive(:order).and_return(relation)
        allow(relation).to receive(:limit).and_return([])

        strategy.search("test query")
      end

      it "applies a cosine distance quality gate via HAVING clause" do
        relation = double("relation")
        allow(MemoryEntity).to receive(:with_embedding).and_return(relation)
        allow(relation).to receive(:where).and_return(relation)
        allow(relation).to receive(:select).and_return(relation)
        allow(relation).to receive(:having) do |clause, threshold|
          expect(clause).to include("vec_distance")
          expect(threshold).to eq(described_class::MAX_COSINE_DISTANCE)
          relation
        end
        allow(relation).to receive(:order).and_return(relation)
        allow(relation).to receive(:limit).and_return([])

        strategy.search("test query")
      end

      it "filters by entity_type when provided" do
        relation = double("relation")
        allow(MemoryEntity).to receive(:with_embedding).and_return(relation)
        allow(relation).to receive(:where).with(entity_type: "Task").and_return(relation)
        allow(relation).to receive(:select).and_return(relation)
        allow(relation).to receive(:having).and_return(relation)
        allow(relation).to receive(:order).and_return(relation)
        allow(relation).to receive(:limit).and_return([])

        strategy.search("test query", entity_type: "Task")

        expect(relation).to have_received(:where).with(entity_type: "Task")
      end
    end
  end

  describe "#search_observations" do
    context "when vector is disabled" do
      before { allow(EmbeddingService).to receive(:vector_enabled?).and_return(false) }

      it "returns an empty array" do
        expect(strategy.search_observations("test")).to eq([])
      end
    end

    context "when embed returns nil" do
      before do
        allow(EmbeddingService).to receive(:vector_enabled?).and_return(true)
        allow(embedding_service).to receive(:embed).and_return(nil)
      end

      it "returns an empty array" do
        expect(strategy.search_observations("test")).to eq([])
      end
    end

    context "when search_observations raises an error" do
      before do
        allow(EmbeddingService).to receive(:vector_enabled?).and_return(true)
        allow(embedding_service).to receive(:embed).and_raise(StandardError, "DB error")
      end

      it "returns an empty array and does not raise" do
        expect(strategy.search_observations("test")).to eq([])
      end
    end

    context "when vector search succeeds" do
      before do
        allow(EmbeddingService).to receive(:vector_enabled?).and_return(true)
        allow(embedding_service).to receive(:embed).and_return(fake_vector)
      end

      it "searches active observations only" do
        relation = double("relation")
        allow(MemoryObservation).to receive(:active).and_return(relation)
        allow(relation).to receive(:with_embedding).and_return(relation)
        allow(relation).to receive(:select).and_return(relation)
        allow(relation).to receive(:group).and_return(relation)
        allow(relation).to receive(:order).and_return(relation)
        allow(relation).to receive(:limit).and_return(relation)
        allow(relation).to receive(:pluck).and_return([ 123 ])

        expect(strategy.search_observations("test")).to eq([ 123 ])
        expect(MemoryObservation).to have_received(:active)
      end
    end
  end

  describe "SearchResult struct" do
    it "stores entity and distance" do
      entity = double("entity")
      result = described_class::SearchResult.new(entity: entity, distance: 0.123)
      expect(result.entity).to eq(entity)
      expect(result.distance).to eq(0.123)
    end
  end

  # Real-column regression specs (ported from cursor/fix-vector-search-ffd6,
  # store_embedding! adapted to stamp embedded_at): these exercise the
  # actual VEC_DISTANCE_COSINE query so a revert of the untyped-search or
  # ORDER BY fixes fails loudly instead of passing on stubs.
  describe "MariaDB vector columns", :with_test_embeddings do
    let(:query_vector) { Array.new(768, 0.0).tap { |vector| vector[0] = 1.0 } }
    let(:near_vector) do
      Array.new(768, 0.0).tap do |vector|
        vector[0] = 0.9
        vector[1] = Math.sqrt(1 - 0.81)
      end
    end
    let(:orthogonal_vector) { Array.new(768, 0.0).tap { |vector| vector[1] = 1.0 } }
    let(:embedding_service) { instance_double(EmbeddingService, embed: query_vector) }
    let(:strategy) { described_class.new(embedding_service: embedding_service) }

    def store_embedding!(record, vector)
      literal = "[#{vector.join(',')}]"
      quoted = ActiveRecord::Base.connection.quote(literal)
      ActiveRecord::Base.connection.execute(
        "UPDATE #{record.class.table_name} SET embedding = VEC_FromText(#{quoted}), " \
        "embedded_at = UTC_TIMESTAMP(6) WHERE id = #{record.id}"
      )
    end

    describe "#search" do
      let!(:identical) { MemoryEntity.create!(name: "VecIdenticalTask", entity_type: "Task") }
      let!(:near) { MemoryEntity.create!(name: "VecNearProject", entity_type: "Project") }
      let!(:far) { MemoryEntity.create!(name: "VecFarIssue", entity_type: "Issue") }

      before do
        store_embedding!(identical, query_vector)
        store_embedding!(near, near_vector)
        store_embedding!(far, orthogonal_vector)
      end

      it "returns every typed entity under the distance gate when entity_type is omitted" do
        results = strategy.search("semantic query")

        expect(results.map { |result| result.entity.id }).to eq([ identical.id, near.id ])
        expect(results.first.distance).to be < results.last.distance
        expect(results.map(&:distance)).to all(be < described_class::MAX_COSINE_DISTANCE)
      end

      it "still restricts results to the requested entity_type" do
        results = strategy.search("semantic query", entity_type: "Task")

        expect(results.map { |result| result.entity.id }).to eq([ identical.id ])
      end

      it "searches only inside scope: (a WHERE on the exact scan) and keeps entity_type working" do
        scope = MemoryEntity.where(entity_type: %w[Project Issue])

        expect(strategy.search("semantic query", scope: scope).map { |result| result.entity.id }).to eq([ near.id ])
        expect(strategy.search("semantic query", scope: scope, entity_type: "Task")).to eq([])
      end
    end

    describe "#search_observations" do
      let!(:close_entity) { MemoryEntity.create!(name: "VecObsClose", entity_type: "Task") }
      let!(:far_entity) { MemoryEntity.create!(name: "VecObsFar", entity_type: "Project") }
      let!(:obsolete_entity) { MemoryEntity.create!(name: "VecObsObsolete", entity_type: "Issue") }

      before do
        close_obs = MemoryObservation.create!(memory_entity: close_entity, content: "close fact")
        far_obs = MemoryObservation.create!(memory_entity: far_entity, content: "far fact")
        obsolete_obs = MemoryObservation.create!(memory_entity: obsolete_entity, content: "obsolete fact")
        store_embedding!(close_obs, query_vector)
        store_embedding!(far_obs, orthogonal_vector)
        store_embedding!(obsolete_obs, query_vector)
        obsolete_obs.mark_obsolete!(reason: "stale")
      end

      it "returns active entity ids ordered by observation distance" do
        expect(strategy.search_observations("semantic query")).to eq([ close_entity.id, far_entity.id ])
      end

      it "keeps observations of entities inside scope: only" do
        scope = MemoryEntity.where(entity_type: "Project")

        expect(strategy.search_observations("semantic query", scope: scope)).to eq([ far_entity.id ])
        expect(strategy.search_observations("semantic query", scope: MemoryEntity.where(id: obsolete_entity.id))).to eq([])
      end
    end

    # 1.98.0, step 2 of docs/plans/mariadb-vector-search-plan.md: the index's k nearest rows, then the
    # filters outside. On this small set it finds what the exact scan finds.
    describe "with vector_search_mode ann" do
      let!(:identical) { MemoryEntity.create!(name: "VecAnnIdentical", entity_type: "Task") }
      let!(:near) { MemoryEntity.create!(name: "VecAnnNear", entity_type: "Project") }
      let!(:far) { MemoryEntity.create!(name: "VecAnnFar", entity_type: "Issue") }
      let!(:edited) { MemoryEntity.create!(name: "VecAnnEdited", entity_type: "Task") }
      let!(:unembedded) { EmbeddingService.suppress_inline_embeddings { MemoryEntity.create!(name: "VecAnnPending", entity_type: "Task") } }

      before do
        AppSettings.vector_search_mode = "ann"
        store_embedding!(identical, query_vector)
        store_embedding!(near, near_vector)
        store_embedding!(far, orthogonal_vector)
        store_embedding!(edited, query_vector)
        edited.update_columns(embedded_at: nil) # an edit waiting for its new vector keeps the old one
      end

      it "reads the index's nearest entities, then drops unembedded rows and those past the threshold" do
        allow(VectorQuery).to receive(:ann_k).and_call_original
        statements = []
        callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?("VEC_DISTANCE") }
        results = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { strategy.search("semantic query", limit: 5) }

        expect(results.map { |result| result.entity.id }).to eq([ identical.id, near.id ])
        expect(results.map(&:distance)).to all(be < described_class::MAX_COSINE_DISTANCE)
        expect(statements.sole).to include("ORDER BY vec_distance LIMIT 102) nearest")
        expect(VectorQuery).to have_received(:ann_k).with(5, dropped: 2)
      end

      it "groups the index's nearest active, embedded observations by entity" do
        close_obs = MemoryObservation.create!(memory_entity: identical, content: "close fact")
        far_obs = MemoryObservation.create!(memory_entity: far, content: "far fact")
        obsolete_obs = MemoryObservation.create!(memory_entity: edited, content: "obsolete fact")
        pending_obs = EmbeddingService.suppress_inline_embeddings { MemoryObservation.create!(memory_entity: near, content: "pending fact") }
        [ close_obs, obsolete_obs ].each { |observation| store_embedding!(observation, query_vector) }
        store_embedding!(far_obs, orthogonal_vector)
        obsolete_obs.mark_obsolete!(reason: "stale")
        allow(VectorQuery).to receive(:ann_k).and_call_original

        expect(strategy.search_observations("semantic query", limit: 5)).to eq([ identical.id, far.id ])
        expect(pending_obs.reload.embedded_at).to be_nil
        expect(VectorQuery).to have_received(:ann_k).with(5, dropped: 2)
      end

      it "stays exact for a typed or scoped search" do
        expect(strategy.search("semantic query", entity_type: "Task").map { |result| result.entity.id }).to eq([ identical.id ])
        expect(strategy.search("semantic query", scope: MemoryEntity.where(entity_type: %w[Project Issue])).map { |result| result.entity.id })
          .to eq([ near.id ])
      end
    end
  end
end
