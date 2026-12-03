# frozen_string_literal: true

require "rails_helper"

RSpec.describe ContradictionDetector do
  let(:entity) { MemoryEntity.create!(name: "ContradictionEntity", entity_type: "Project") }
  let(:fake_vector) { Array.new(768, 0.1) }

  describe ".detect" do
    context "when vector search is disabled" do
      before { allow(EmbeddingService).to receive(:vector_enabled?).and_return(false) }

      it "returns an empty array" do
        expect(described_class.detect(entity.id)).to eq([])
      end
    end

    context "when contradiction detection is disabled" do
      before do
        configure_test_embeddings!
        allow(AppSettings).to receive(:contradiction_detection_enabled?).and_return(false)
      end

      it "returns an empty array" do
        expect(described_class.detect(entity.id)).to eq([])
      end
    end
  end

  describe "polarity heuristics" do
    it "detects negative wording" do
      expect(described_class.send(:negative?, "This is not supported")).to be true
      expect(described_class.send(:negative?, "This is deprecated")).to be true
    end

    it "does not flag positive wording" do
      expect(described_class.send(:negative?, "This is supported")).to be false
      expect(described_class.send(:negative?, "Feature is active")).to be false
    end

    it "detects polarity conflicts" do
      expect(described_class.send(:polarity_conflict?, "Feature is enabled", "Feature is not enabled")).to be true
      expect(described_class.send(:polarity_conflict?, "Feature is enabled", "Feature is active")).to be false
      expect(described_class.send(:polarity_conflict?, "Not supported", "Never supported")).to be false
    end
  end

  describe "contradiction confidence" do
    it "increases confidence as distance decreases" do
      low_distance = described_class.send(:contradiction_confidence, 0.1)
      high_distance = described_class.send(:contradiction_confidence, 0.3)

      expect(low_distance).to be > high_distance
      expect(low_distance).to be <= 0.99
    end
  end

  describe ".detect with vector embeddings", :with_test_embeddings do
    let(:stubbed_service) do
      service = EmbeddingService.new(config: { url: "http://test", model: "test", provider: "ollama", dims: 768 })
      allow(service).to receive(:embed).and_return(fake_vector)
      service
    end

    # The vector and polarity mechanics alone: these facts mention no entity, which with fact keywords
    # on is the `:unknown` fallback (no contradiction pair since 1.85.0; see the keyword specs).
    before do
      EmbeddingService.reset_vector_cache!
      allow(EmbeddingService).to receive(:vector_enabled?).and_return(true)
      allow(EmbeddingService).to receive(:instance).and_return(stubbed_service)
      AppSettings.fact_keywords_enabled = false
    end

    after do
      EmbeddingService.reset_vector_cache!
      AppSettings.where(var: "fact_keywords_enabled").delete_all
    end

    it "returns candidate pairs for semantically similar observations with opposite polarity" do
      MemoryObservation.create!(memory_entity: entity, content: "Feature X is enabled")
      MemoryObservation.create!(memory_entity: entity, content: "Feature X is not enabled")

      result = described_class.detect(entity.id, max_distance: 0.35, max_results: 10)

      expect(result).not_to be_empty
      expect(result.first).to have_attributes(
        observation_id_1: be_a(Integer),
        observation_id_2: be_a(Integer),
        distance: be_a(Numeric),
        confidence: be_a(Numeric)
      )
    end

    it "does not flag observations with the same polarity" do
      MemoryObservation.create!(memory_entity: entity, content: "Feature X is enabled")
      MemoryObservation.create!(memory_entity: entity, content: "Feature X is active")

      result = described_class.detect(entity.id, max_distance: 0.35, max_results: 10)

      expect(result).to be_empty
    end

    it "persists a contradictions maintenance report" do
      MemoryObservation.create!(memory_entity: entity, content: "Feature X is enabled")
      MemoryObservation.create!(memory_entity: entity, content: "Feature X is not enabled")

      expect {
        described_class.detect(entity.id, max_distance: 0.35, max_results: 10)
      }.to change { MaintenanceReport.by_type("contradictions").count }.by(1)
    end

    it "includes 1-hop related entity observations" do
      related = MemoryEntity.create!(name: "Related", entity_type: "Task")
      MemoryRelation.create!(from_entity_id: entity.id, to_entity_id: related.id, relation_type: "relates_to")

      MemoryObservation.create!(memory_entity: entity, content: "Feature X is enabled")
      MemoryObservation.create!(memory_entity: related, content: "Feature X is not enabled")

      result = described_class.detect(entity.id, max_distance: 0.35, max_results: 10)

      expect(result).not_to be_empty
    end
  end

  # An unembedded row holds the zero vector (spec/support/zero_vector_helpers.rb); load_observations
  # keeps it out through `with_embedding`, before the anchor guard.
  describe ".detect with an unembedded observation", :with_test_embeddings do
    include_context "zero-vector placeholders"

    before do
      record_embedding_calls!
      AppSettings.fact_keywords_enabled = false
    end

    after { AppSettings.where(var: "fact_keywords_enabled").delete_all }

    it "never compares it, as an anchor or as a candidate" do
      embedded = [ "Alpha Service sync is enabled", "Alpha Service runs in two regions" ].map do |content|
        MemoryObservation.create!(memory_entity: entity, content: content)
      end
      pending_fact = unembedded { MemoryObservation.create!(memory_entity: entity, content: "Alpha Service sync is not enabled") }

      result = nil
      sql = vector_distance_sql { result = described_class.detect(entity.id, max_distance: 0.35, max_results: 10) }

      expect(result).to be_empty
      expect(sql.size).to eq(2)
      # Since 1.98.0 each anchor's stored vector is a binary literal: one query per embedded anchor.
      embedded.each { |anchor| expect(sql.count { |statement| statement.include?(VectorQuery.literal(MemoryObservation.stored_vector(anchor.id))) }).to eq(1) }
      expect(sql).to all(match(/embedded_at`? IS NOT NULL/)) # candidates: embedded rows only
      expect(sql.join).not_to include(VectorQuery.literal(Array.new(768, 0.0)))
    end
  end
end
