# frozen_string_literal: true

require "rails_helper"

# suggest_merges' two paths (SuggestMergesScan, step 3 of docs/plans/mariadb-vector-search-plan.md) on the
# clustered fixture (spec/support/vector_index_fixture.rb). The exact path (the default) returns the 1.97.0
# candidates: these examples run the 1.97.0 per-entity queries (copied below) next to it. The ann path
# (`suggest_merges_mode` "ann") is pinned for correctness only, not for recall: whatever the index finds,
# a candidate is a same-type, higher-id, embedded entity within the threshold, nearest first, never nearer
# than the exact path's, and the inner query reads the index with the planned LIMIT. Its recall is the
# operator's check, `bin/rails graph_mem:vector_recall MERGE=1` ("Decisions (Dec 3, 2026)").
RSpec.describe "suggest_merges' exact and ann paths", :with_test_embeddings do
  include_context "vector index fixture"

  # Fixture members of one cluster sit about 0.3 apart: 0.35 gives most entities a few candidates.
  let(:threshold) { 0.35 }
  let(:entities) { MemoryEntity.with_embedding.select(:id, :name, :entity_type).order(:id).to_a }
  let(:anchors) { entities.each_slice(7).map(&:first) }

  # The per-entity query of 1.97.0: the MCP tool's (same type) and the REST copy's (any type).
  def candidates_197(entity, threshold, same_type: true)
    relation = MemoryEntity.where.not(id: entity.id).with_embedding
    relation = relation.where(entity_type: entity.entity_type) if same_type
    relation.where("id > ?", entity.id)
            .select("memory_entities.*, VEC_DISTANCE_COSINE(embedding, (SELECT embedding FROM memory_entities WHERE id = #{entity.id})) AS vec_distance")
            .having("vec_distance < ?", threshold).order(Arel.sql("vec_distance ASC")).limit(3)
            .map { |candidate| [ candidate.id, candidate[:vec_distance].to_f ] }
  end

  # The 1.97.0 tool's scan, without the suppression check (no review rows here).
  def suggestions_197(threshold, limit)
    MemoryEntity.with_embedding.to_a.each_with_object([]) do |entity, suggestions|
      break suggestions if suggestions.length >= limit

      candidates_197(entity, threshold).each do |id, distance|
        suggestions << [ entity.id, id, distance.round(4) ]
        break if suggestions.length >= limit
      end
    end
  end

  def candidates(entity, exact:, same_type: true)
    SuggestMergesScan.candidates(entity, MemoryEntity.stored_vector(entity.id), threshold: threshold, exact: exact, same_type: same_type,
                                                                                ann_k: (SuggestMergesScan.ann_k unless exact))
                     .map { |candidate| [ candidate.id, candidate[:vec_distance].to_f ] }
  end

  def true_distance(left, right)
    ActiveRecord::Base.connection.select_value("SELECT VEC_DISTANCE_COSINE(a.embedding, b.embedding) FROM memory_entities a, " \
                                               "memory_entities b WHERE a.id = #{Integer(left)} AND b.id = #{Integer(right)}").to_f
  end

  describe "the exact path" do
    it "finds each entity's 1.97.0 candidates, in their order, at their distances (MCP and REST shapes)" do
      compared = anchors.sum do |entity|
        expect(candidates(entity, exact: true)).to eq(candidates_197(entity, threshold)), "entity #{entity.id}"
        expect(candidates(entity, exact: true, same_type: false)).to eq(candidates_197(entity, threshold, same_type: false)), "entity #{entity.id}"
        candidates_197(entity, threshold).size
      end
      expect(compared).to be > 100
    end

    it "returns the 1.97.0 tool's pairs over the whole scan" do
      result = SuggestMergesScan.new(threshold: 0.3, limit: 10_000, exact: true, budget_seconds: 600).call
      expected = suggestions_197(0.3, 10_000)

      expect(result.suggestions.map { |pair| [ pair[:entity_a][:entity_id], pair[:entity_b][:entity_id], pair[:cosine_distance] ] })
        .to match_array(expected)
      expect(expected.size).to be > 50
      expect(result).to have_attributes(stopped: false, checked: entities.size)
    end
  end

  describe "the ann path" do
    it "returns same-type, higher-id, embedded candidates within the threshold, nearest first, never nearer than exact's" do
      found = anchors.sum do |entity|
        ann = candidates(entity, exact: false)
        exact = candidates(entity, exact: true)
        rows = MemoryEntity.where(id: ann.map(&:first)).pluck(:id, :entity_type, :embedded_at).to_h { |id, type, at| [ id, [ type, at ] ] }

        expect(ann.size).to be <= [ exact.size, SuggestMergesScan::CANDIDATES_PER_ENTITY ].min
        ann.each_with_index do |(id, distance), index|
          expect(id).to be > entity.id
          expect(rows.fetch(id)).to match([ entity.entity_type, be_present ])
          expect(distance).to be < threshold
          expect(distance).to be_within(1e-6).of(true_distance(entity.id, id))
          expect(distance).to be >= exact[index].last - 1e-9 # exact's i-th is the i-th nearest
        end
        expect(ann.map(&:last)).to eq(ann.map(&:last).sort)
        ann.size
      end
      expect(found).to be > 0
    end

    it "reads the index's ann_k nearest rows in the inner query and filters outside" do
      statements = vector_distance_sql { candidates(anchors.first, exact: false) }

      expect(statements.size).to eq(1)
      expect(statements.first).to include("INNER JOIN (SELECT id, VEC_DISTANCE_COSINE(embedding, x'",
                                          "ORDER BY vec_distance LIMIT #{SuggestMergesScan.ann_k}) nearest ON nearest.id = memory_entities.id",
                                          "`memory_entities`.`embedded_at` IS NOT NULL", "`memory_entities`.`id` > #{anchors.first.id}",
                                          "`memory_entities`.`entity_type` = ", "ORDER BY nearest.vec_distance ASC LIMIT 3")
      expect(statements.first).to match(/nearest\.vec_distance < '?0\.35'?/)
      expect(VectorIndexFixture.index_keys(statements)).to eq([ "idx_memory_entities_embedding" ])
    end

    it "sizes ann_k as max(3 × 4, 100) plus the unembedded rows, at most 1,000" do
      unembedded = MemoryEntity.missing_embedding.count
      expect(unembedded).to be_between(1, 900)

      expect(SuggestMergesScan.ann_k).to eq(100 + unembedded)
      allow(VectorQuery).to receive(:capped_count).and_return(VectorQuery::MAX_K)
      expect(SuggestMergesScan.ann_k).to eq(VectorQuery::MAX_K)
    end

    it "scans with the same pairs' filters, the limit and the budget" do
      AppSettings.suggest_merges_mode = "ann"
      result = SuggestMergesScan.new(threshold: 0.3, limit: 10_000, budget_seconds: 600).call
      by_id = entities.index_by(&:id)

      expect(result.mode).to eq(:ann)
      expect(result.suggestions).not_to be_empty
      result.suggestions.each do |pair|
        left = by_id.fetch(pair[:entity_a][:entity_id])
        right = by_id.fetch(pair[:entity_b][:entity_id])
        # cosine_distance is rounded to 4 places: 0.29996 reads 0.3
        expect([ right.entity_type, right.id > left.id, pair[:cosine_distance] <= 0.3 ]).to eq([ left.entity_type, true, true ])
      end
      expect(SuggestMergesScan.new(threshold: 0.3, limit: 5, budget_seconds: 600).call.suggestions.size).to eq(5)
      now = 0
      stopped = SuggestMergesScan.new(threshold: 0.3, limit: 10_000, budget_seconds: 4, clock: -> { now += 1 }).call
      expect(stopped).to have_attributes(stopped: true, checked: 3, total: entities.size, mode: :ann)
    ensure
      AppSettings.where(var: "suggest_merges_mode").delete_all
    end
  end
end
