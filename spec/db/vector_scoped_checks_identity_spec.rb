# frozen_string_literal: true

require "rails_helper"

# Step 3 of docs/plans/done/mariadb-vector-search-plan.md (PR D, 1.98.0): the scoped similarity checks read
# the anchor's stored vector once and send it as a binary literal (VectorQuery.literal) instead of a
# scalar subquery per row (or, for merge evidence, a `VEC_FromText('<text>')`), and their threshold
# moved from a HAVING to an outer query (VectorQuery.nearest / .within, exact). They stay exact: these
# examples run the 1.97.0 queries (copied below) next to the new ones on the clustered fixture
# (spec/support/vector_index_fixture.rb) and expect the same rows, in the same order, at the same
# distances.
RSpec.describe "The scoped similarity checks against 1.97.0", :with_test_embeddings do
  include_context "vector index fixture"

  let(:connection) { ActiveRecord::Base.connection }
  let(:entities) { MemoryEntity.where(id: @fixture.entity_ids).order(:id).to_a }
  # Every 25th embedded entity: anchors over the whole id range (the merge queries scan `id > ?`).
  let(:anchors) { entities.each_slice(25).map(&:first) }
  let(:observations) { MemoryObservation.with_embedding.order(:id).to_a }
  let(:anchor_facts) { observations.each_slice(25).map(&:first) }

  def subquery_vector(id) = "(SELECT o2.embedding FROM memory_observations o2 WHERE o2.id = #{Integer(id)})"

  # EntityMergeEvidence.candidates_for's query as of 1.97.0 (the literal from the stored vector, as
  # vector_sql_literal built it), its rows as [id, distance].
  def merge_rows_197(entity, count:, review_distance:)
    text = connection.quote(QueryTokenizer.vector_literal(MemoryEntity.stored_vector(entity.id)))
    MemoryEntity.where.not(id: entity.id).where.not(entity_type: NodeOperationsStrategy::PROJECT_ENTITY_TYPE)
                .where(entity_type: entity.entity_type).with_embedding.where("id > ?", entity.id)
                .select("memory_entities.*, VEC_DISTANCE_COSINE(embedding, VEC_FromText(#{text})) AS vec_distance")
                .having("vec_distance < ?", review_distance).order(Arel.sql("vec_distance ASC")).limit(count)
                .map { |row| [ row.id, row[:vec_distance].to_f ] }
  end

  # ContradictionDetector#find_contradiction_pairs' per-anchor query as of 1.97.0.
  def contradiction_rows_197(anchor, entity_ids, max_distance, max_results)
    MemoryObservation.active.where(memory_entity_id: entity_ids).where.not(id: anchor.id).with_embedding
                     .select(:id, :memory_entity_id, :content, Arel.sql("VEC_DISTANCE_COSINE(embedding, #{subquery_vector(anchor.id)}) AS vec_distance"))
                     .having("vec_distance < ?", max_distance).order(Arel.sql("vec_distance ASC")).limit(max_results)
                     .map { |row| [ row.id, row.memory_entity_id, row.content, row[:vec_distance].to_f ] }
  end

  # FactSupersede::Candidates#vector_distances as of 1.97.0, on the same scope.
  def supersede_distances_197(scope, fact, max_distance)
    distance_sql = MemoryObservation.sanitize_sql_array(
      [ "VEC_DISTANCE_COSINE(memory_observations.embedding, (SELECT o2.embedding FROM memory_observations o2 WHERE o2.id = ?)) AS vec_distance", fact.id ]
    )
    scope.with_embedding.select(:id, Arel.sql(distance_sql)).having("vec_distance < ?", max_distance)
         .order(Arel.sql("vec_distance ASC"), :id).limit(FactSupersede::Candidates::MAX_LIMIT)
         .to_h { |row| [ row.id, row[:vec_distance].to_f ] }
  end

  # SummarizerService#contradiction_partner_ids' query as of 1.97.0 (no ORDER BY, LIMIT 5).
  def summarizer_rows_197(observation, candidate_ids)
    MemoryObservation.active.where(id: candidate_ids).where.not(id: observation.id).with_embedding
                     .select(:id, :content, Arel.sql("VEC_DISTANCE_COSINE(embedding, #{subquery_vector(observation.id)}) AS vec_distance"))
                     .having("vec_distance < ?", ContradictionDetector::DEFAULT_MAX_DISTANCE).limit(5)
                     .map { |row| [ row.id, row.content, row[:vec_distance].to_f ] }
  end

  # The +count+ observations nearest +observation+ (exact), the probe left out.
  def nearest_fact_ids(observation, count)
    literal = VectorQuery.literal(MemoryObservation.stored_vector(observation.id))
    connection.select_values("SELECT id FROM memory_observations WHERE embedded_at IS NOT NULL AND id <> #{observation.id} " \
                             "ORDER BY (VEC_DISTANCE_COSINE(embedding, #{literal}) + 0) LIMIT #{Integer(count)}").map(&:to_i)
  end

  describe "EntityMergeEvidence.candidates_for" do
    def merge_rows(entity, count:, review_distance:)
      EntityMergeEvidence.send(:nearby, entity, MemoryEntity.stored_vector(entity.id), count: count, review_distance: review_distance)
                         .map { |candidate, distance| [ candidate.id, distance ] }
    end

    it "finds the 1.97.0 candidates, in their order, at their distances (default and wider review distance, more rows)" do
      compared = 0
      anchors.each do |entity|
        [ [ 9, DreamStateCompactor::REVIEW_MERGE_DISTANCE ], [ 9, 0.45 ], [ 150, 0.45 ] ].each do |count, review_distance|
          expected = merge_rows_197(entity, count: count, review_distance: review_distance)
          expect(merge_rows(entity, count: count, review_distance: review_distance)).to eq(expected), "entity #{entity.id}, #{count}, #{review_distance}"
          compared += expected.size
        end
      end
      expect(compared).to be > 200
    end

    it "loads each candidate with the default columns, the vector left out" do
      entity = anchors.find { |anchor| merge_rows_197(anchor, count: 9, review_distance: 0.45).any? }
      candidate, = EntityMergeEvidence.send(:nearby, entity, MemoryEntity.stored_vector(entity.id), count: 9, review_distance: 0.45).first

      expect(candidate.attributes.keys).to match_array(MemoryEntity.column_names)
      expect(candidate.attributes).not_to have_key("vec_distance")
    end

    it "returns the 1.97.0 matches (the anchor's name as an alias: scored above the review floor)" do
      matched = anchors.first(20).select do |entity|
        rows = merge_rows_197(entity, count: 9, review_distance: 0.45)
        MemoryEntity.where(id: rows.first(2).map(&:first)).update_all(aliases: entity.name) if rows.any?
        rows.any?
      end
      expect(matched.size).to be >= 6

      found = matched.sum do |entity|
        expected = merge_rows_197(entity, count: 9, review_distance: 0.45)
                   .map { |id, distance| EntityMergeEvidence.send(:score_pair, entity, MemoryEntity.find(id), distance) }
                   .select { |match| match.score >= EntityMergeEvidence::REVIEW_SCORE }
                   .sort_by { |match| [ -match.score, match.distance ] }.first(3)
        actual = EntityMergeEvidence.candidates_for(entity, review_distance: 0.45)

        expect(actual.map { |match| [ match.target.id, match.score, match.distance, match.reasons ] })
          .to eq(expected.map { |match| [ match.target.id, match.score, match.distance, match.reasons ] })
        actual.size
      end
      expect(found).to be >= 3
    end
  end

  describe "ContradictionDetector#find_contradiction_pairs' candidates" do
    it "finds the 1.97.0 rows for each anchor (every entity, a subset; two distances)" do
      subset = entities.each_slice(4).map(&:first).map(&:id)
      compared = 0
      vectors = ContradictionDetector.send(:anchor_vectors, anchor_facts)
      anchor_facts.each do |anchor|
        [ [ entities.map(&:id), 0.35, 20 ], [ subset, 0.45, 50 ] ].each do |entity_ids, max_distance, max_results|
          expected = contradiction_rows_197(anchor, entity_ids, max_distance, max_results)
          actual = ContradictionDetector.send(:partners_of, anchor, vectors.fetch(anchor.id), entity_ids, max_distance, max_results)
                                        .map { |row| [ row.id, row.memory_entity_id, row.content, row[:vec_distance].to_f ] }
          expect(actual).to eq(expected), "anchor #{anchor.id}"
          compared += expected.size
        end
      end
      expect(compared).to be > 500
    end
  end

  describe "FactSupersede::Candidates' vector distances" do
    it "returns the 1.97.0 distances, in their order, on the fact's project scope" do
      project = MemoryEntity.create!(name: "SynthProject", entity_type: NodeOperationsStrategy::PROJECT_ENTITY_TYPE)
      members = entities.first(300)
      members.each { |entity| fs_member!(project, entity) }
      facts = MemoryObservation.with_embedding.where(memory_entity_id: members.map(&:id)).order(:id).to_a.each_slice(10).map(&:first)
      expect(facts.size).to be >= 5

      facts.each do |fact|
        fact.update_column(:tags, [ SourceFact::SOURCE_FACT_TAG ])
        candidates = FactSupersede::Candidates.new(fact.reload, query: nil, terms: [], limit: 50, include_inactive: false)
        candidates.call

        expected = supersede_distances_197(candidates.send(:scope), fact, AppSettings.review_number(:fact_supersede_max_distance))
        expect(candidates.send(:vector_distances).to_a).to eq(expected.to_a), "fact #{fact.id}"
        expect(expected.size).to be > 1
        fact.update_column(:tags, [])
      end
    end
  end

  describe "SummarizerService#contradiction_partner_ids' candidates" do
    it "finds the 1.97.0 rows, in their order, LIMIT 5 included" do
      service = SummarizerService.new(query: "SynthQuery")
      full = 0
      anchor_facts.each do |observation|
        near = nearest_fact_ids(observation, 12)
        [ near, near.first(4) + observations.sample(8, random: Random.new(observation.id)).map(&:id) ].each do |candidate_ids|
          expected = summarizer_rows_197(observation, candidate_ids)
          actual = service.send(:contradiction_partners, observation, candidate_ids, MemoryObservation.stored_vector(observation.id))
                          .map { |row| [ row.id, row.content, row[:vec_distance].to_f ] }
          expect(actual).to eq(expected), "observation #{observation.id}"
          full += 1 if expected.size == 5
        end
      end
      expect(full).to be > 10
    end
  end
end
