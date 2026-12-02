# frozen_string_literal: true

require "rails_helper"

RSpec.describe EntityMergeEvidence do
  # Unit vectors in the first two dimensions: distance between [1, 0] and [cos, sin] is 1 - cos.
  def embed(entity, angle_cosine)
    assign_test_embedding!(entity, angle_cosine, Math.sqrt(1 - (angle_cosine**2)))
  end

  def pair_at_distance(distance, names: %w[MergeLeft MergeRight], type: "Task")
    left = MemoryEntity.create!(name: names.first, entity_type: type)
    right = MemoryEntity.create!(name: names.last, entity_type: type)
    assign_test_embedding!(left, 1.0, 0.0)
    embed(right, 1.0 - distance)
    [ left.reload, right.reload ]
  end

  def share(entities, content)
    entities.each { |entity| MemoryObservation.create!(memory_entity: entity, content: content) }
  end

  describe "constants" do
    it "keeps auto-merge at 10 and raises the review floor above the distance-only score" do
      expect(described_class::AUTO_SCORE).to eq(10)
      expect(described_class::REVIEW_SCORE).to eq(6)
    end
  end

  describe ".candidates_for" do
    it "does not queue a distance-only pair at 0.2" do
      left, = pair_at_distance(0.2)

      expect(described_class.candidates_for(left)).to be_empty
    end

    it "still scores a pair under 0.10 at 8 for distance alone" do
      left, right = pair_at_distance(0.05)

      match = described_class.send(:score_pair, left, right, 0.05)

      expect(match.score).to eq(8)
    end

    it "queues a 0.2 pair that shares one distinctive 60-char fact" do
      left, right = pair_at_distance(0.2)
      share([ left, right ], "The importer retries three times with exponential backoff, always.")

      matches = described_class.candidates_for(left)

      expect(matches.map(&:target)).to eq([ right ])
      expect(matches.first.score).to eq(6)
      expect(matches.first.reasons).to include("shared_observations=1")
    end

    # 1.98.0 (step 4 of the vector search plan): default loads leave the vector out (EmbeddingColumn), so
    # the source's vector is read from its row; the literal is the one the loaded column gave before.
    it "reads the source's vector from its row, for an entity loaded without it" do
      left, right = pair_at_distance(0.2, names: %w[SynthEntityLeft SynthEntityRight])
      share([ left, right ], "The importer retries three times with exponential backoff, always.")
      source = MemoryEntity.find(left.id)
      literal = "[#{([ 1.0 ] + Array.new(767, 0.0)).join(',')}]"

      expect(source.has_attribute?(:embedding)).to be(false)
      expect(described_class.send(:vector_sql_literal, source)).to eq("VEC_FromText(#{ActiveRecord::Base.connection.quote(literal)})")
      expect(described_class.candidates_for(source).map(&:target)).to eq([ right ])
    end

    it "gives no merge credit for a boilerplate clique sharing 'Status: Completed'" do
      clique = 5.times.map { |index| MemoryEntity.create!(name: "Clique#{index}", entity_type: "Task") }
      clique.each { |member| assign_test_embedding!(member, 1.0, 0.0) }
      share(clique, "Status: Completed")
      share(clique, "Successfully refactored to use the new syntax.")

      match = described_class.send(:score_pair, clique.first.reload, clique.last.reload, 0.2)

      expect(match.score).to eq(4)
      expect(match.reasons.join).not_to include("shared_observations")
    end

    it "counts a long fact a triplicate shares, but not one held by four entities (Graphy, #172)" do
      left, right = pair_at_distance(0.2)
      third = MemoryEntity.create!(name: "MergeThird", entity_type: "Task")
      fact = "The importer retries three times with exponential backoff, always."
      share([ left, right, third ], fact)
      expect(described_class.candidates_for(left).map(&:target)).to include(right)

      share([ MemoryEntity.create!(name: "MergeFourth", entity_type: "Task") ], fact)
      expect(described_class.candidates_for(left)).to be_empty
    end
  end

  describe ".qualifies?" do
    it "is false for a distance-only pair in the review band" do
      left, right = pair_at_distance(0.2)

      expect(described_class.qualifies?(left, right)).to be(false)
    end

    it "is true for a review-band pair with distinctive shared evidence" do
      left, right = pair_at_distance(0.2)
      share([ left, right ], "The importer retries three times with exponential backoff, always.")

      expect(described_class.qualifies?(left, right)).to be(true)
    end

    it "is true for a pair under the auto distance" do
      left, right = pair_at_distance(0.05)

      expect(described_class.qualifies?(left, right)).to be(true)
    end

    it "is false when the pair drifted past the review distance, even with evidence" do
      left, right = pair_at_distance(0.5)
      share([ left, right ], "The importer retries three times with exponential backoff, always.")

      expect(described_class.qualifies?(left, right)).to be(false)
    end

    it "is false for entities of different types or without embeddings" do
      left, right = pair_at_distance(0.05)
      right.update_columns(entity_type: "Issue")
      stranger = MemoryEntity.create!(name: "NoEmbedding", entity_type: "Task")

      expect(described_class.qualifies?(left, right)).to be(false)
      expect(described_class.qualifies?(left, stranger)).to be(false)
    end

    it "is false when either entity no longer exists" do
      left, right = pair_at_distance(0.05)

      expect(described_class.qualifies?(left, nil)).to be(false)
      expect(described_class.qualifies?(nil, right)).to be(false)
    end
  end

  # An unembedded entity holds the zero vector (spec/support/zero_vector_helpers.rb). Dream state's
  # tree walk passes every entity of the graph, embedded or not, to candidates_for.
  describe "an unembedded source entity" do
    include_context "zero-vector placeholders"

    it "is skipped by candidates_for before any vector query" do
      pending_entity = unembedded { MemoryEntity.create!(name: "SynthEntity1", entity_type: "Task") }
      embedded = assign_test_embedding!(MemoryEntity.create!(name: "SynthEntity2", entity_type: "Task"), 1.0)

      matches = nil
      sql = vector_distance_sql { matches = described_class.candidates_for(pending_entity) }

      expect(matches).to eq([])
      expect(sql).to be_empty
      expect(vector_distance_sql { described_class.candidates_for(embedded) }).not_to be_empty
    end

    it "gets no vector literal" do
      pending_entity = unembedded { MemoryEntity.create!(name: "SynthEntity1", entity_type: "Task") }

      expect(described_class.send(:vector_sql_literal, pending_entity)).to be_nil
    end
  end
end
