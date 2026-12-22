# frozen_string_literal: true

module FactSupersede
  # Finds the observations a source fact may outdate. No LLM call. Scope first, then signals:
  #
  # - scope (hard): observations of entities in the fact's project (members and the root),
  #   excluding the fact and every other fact-tagged row; active only unless `include_inactive`
  #   (the bulk page lists inactive rows for viewing). Entities without a project that are
  #   related to the fact's entity are included as unscoped (shown with a warning, never
  #   auto-applied). Other projects are never searched.
  # - vector: one exact VEC_DISTANCE_COSINE query against the fact's embedding (when vectors are on
  #   and the fact is embedded), within the fact_supersede_max_distance review number;
  # - terms: an escaped LIKE per term (the operator's query, the fact's replaces: tags, the
  #   caller's terms; at most SourceFact::MAX_TERMS);
  # - polarity: ContradictionDetector.negative? on both sides is a +0.1 boost, never a filter;
  # - keywords (1.78.0, with fact keywords on): the two keyword paths (FactKeywords::Relatedness),
  #   computed first when pending. Since 1.82.0 only a same-subject candidate the fact covers is
  #   boosted (SHARED_BOOST, STRONG_BOOST with a different detail); the answer is kept on the
  #   candidate (never in the row's signals), and Proposals seeds an unjudged row only for the same
  #   fact with a different detail;
  # - themes (Dream State R4-2, with knowledge consolidation on): a candidate the theme rule doesn't
  #   let the fact pair with (TopicLabels::Pairing) is `subject: :unrelated`, whatever the keywords say.
  #
  # The `resolutions` mode (R4-2) is the "fixed by" step's (KnowledgeConsolidation::Resolutions): the fact is any active
  # fix of a project, the scope its active facts that read as an `issue` and are older, source facts included. The
  # theme rule holds there; what the keyword paths call unrelated doesn't: a fix and its issue often name different
  # things, and the judge tells them apart.
  #
  #   result = FactSupersede::Candidates.call(fact, terms: ["fast-mcp"])
  #   result.candidates.first # => #<struct Candidate observation=…, score=0.6, term="fast-mcp", scoped=true, …>
  #   result.vector           # => false (similarity search off: term match only)
  class Candidates
    DEFAULT_LIMIT = 50
    MAX_LIMIT = 500
    TERM_SCORE = 0.6
    POLARITY_BOOST = 0.1
    SHARED_BOOST = 0.1
    STRONG_BOOST = 0.2
    MAX_SCORE = 0.99

    # @!attribute candidates [Array<Candidate>] by score desc, then id
    # @!attribute terms [Array<String>] the terms that were searched
    # @!attribute vector [Boolean] whether the vector query ran
    # @!attribute project_id [Integer, nil] the fact's project
    Result = Data.define(:candidates, :terms, :vector, :project_id)

    # @param fact [MemoryObservation] an active source fact
    # @param query [String, nil] the operator's search text (one more term)
    # @param terms [Array<String>] more terms (the MCP tool's `terms`)
    # @param limit [Integer] 1-MAX_LIMIT
    # @param include_inactive [Boolean] list inactive rows too (for viewing only)
    # @param pairing [TopicLabels::Pairing, nil] the theme rule, passed in by a caller that loops over
    #   facts; built here by default (nil with knowledge consolidation off)
    # @param resolutions [Boolean] the "fixed by" step's mode: `fact` is a fix, the candidates its older issues
    # @return [Result] empty when `fact` is not a source fact (in the `resolutions` mode: not an active project fact)
    def self.call(fact, query: nil, terms: [], limit: DEFAULT_LIMIT, include_inactive: false, pairing: nil, resolutions: false)
      new(fact, query: query, terms: terms, limit: limit, include_inactive: include_inactive, pairing: pairing, resolutions: resolutions).call
    end

    def initialize(fact, query:, terms:, limit:, include_inactive:, pairing: nil, resolutions: false)
      @fact = fact
      @terms = SourceFact.normalize_terms([ query, *terms, *fact.replaces_terms ])
      @limit = limit.to_i.clamp(1, MAX_LIMIT)
      @include_inactive = include_inactive
      @pairing = pairing
      @resolutions = resolutions
    end

    # @return [Result]
    def call
      return Result.new(candidates: [], terms: @terms, vector: false, project_id: nil) unless searchable_fact?

      @project_id = @fact.fact_project_id
      distances = vector_distances
      hits = term_hits
      ids = distances.keys | hits.keys
      observations = scope.where(id: ids).includes(:memory_entity).to_a
      observations = issues_among(observations) if @resolutions
      @keywords = AppSettings.fact_keywords_enabled?
      FactKeywords.ensure!(observations + [ @fact ]) if @keywords
      @pairing ||= TopicLabels::Pairing.build
      @pairing&.load(observations + [ @fact ])
      candidates = observations.map { |observation| candidate(observation, distances, hits) }
      candidates = candidates.sort_by { |entry| [ -entry.score, entry.observation.id ] }.first(@limit)
      Result.new(candidates: candidates, terms: @terms, vector: vector_usable?, project_id: @project_id)
    end

    private

    def searchable_fact?
      @resolutions ? @fact.active? && @fact.fact_project_id.present? : @fact.source_fact?
    end

    def candidate(observation, distances, hits)
      distance = distances[observation.id]
      flip = ContradictionDetector.negative?(@fact.content) != ContradictionDetector.negative?(observation.content)
      score = [ distance ? 1.0 - distance : 0.0, hits[observation.id] ? TERM_SCORE : 0.0 ].max
      score += POLARITY_BOOST if flip
      comparison = keyword_comparison(observation)
      score += boost(comparison)
      Candidate.new(observation: observation, score: [ score, MAX_SCORE ].min.round(3), distance: distance, term: hits[observation.id],
                    polarity_flip: flip, scoped: scoped_entity?(observation.memory_entity),
                    subject: themes_apart?(observation, distance) ? :unrelated : candidate_subject(comparison),
                    shared_keywords: comparison&.shared, strong: comparison&.strong, level: comparison&.level,
                    same_fact: comparison&.same_fact_different_detail?)
    end

    # R4-2: both facts have themes and the theme rule doesn't let them pair.
    def themes_apart?(observation, distance)
      !@pairing.nil? && !@pairing.pairs?(@fact, observation, distance: distance)
    end

    # The candidate's subject. Unrelated by entity mentions or, since 1.96.1, by LLM words
    # (Comparison#words_unrelated?, any one entity) is :unrelated, which Candidate#unrelated? skips
    # unless a search term matched; 1.83.0 to 1.96.0 read the words' answer as :unknown and judged it.
    # Not asked in the `resolutions` mode (R4-2).
    def candidate_subject(comparison)
      return nil if comparison.nil? || @resolutions
      return :unrelated if comparison.words_unrelated?

      comparison.subject
    end

    # 1.82.0: only a candidate about the same subject, which the fact covers, is boosted; most when
    # it states a different detail. A merely related one isn't: being related isn't being outdated.
    def boost(comparison)
      return 0.0 unless comparison&.same_subject && %i[first both].include?(comparison.covers)

      comparison.details == :different ? STRONG_BOOST : SHARED_BOOST
    end

    # @return [FactKeywords::Relatedness::Comparison, nil] nil with fact keywords off or a path pending
    def keyword_comparison(observation)
      return nil unless @keywords && FactKeywords::Relatedness.computed?(@fact, observation)

      # The fact's entity is the same for every candidate: its neighbours are read once.
      FactKeywords::Relatedness.compare(@fact, observation, connected: -> { neighbour_ids.include?(observation.memory_entity_id) })
    end

    # @return [Set<Integer>] the entities a relation joins directly to the fact's entity, either direction
    def neighbour_ids
      @neighbour_ids ||= begin
        entity_id = @fact.memory_entity_id
        (MemoryRelation.where(from_entity_id: entity_id).pluck(:to_entity_id) |
         MemoryRelation.where(to_entity_id: entity_id).pluck(:from_entity_id)).to_set
      end
    end

    def scoped_entity?(entity)
      entity.project_id == @project_id || entity.id == @project_id
    end

    def scope
      @scope ||= begin
        members = MemoryEntity.where(project_id: @project_id).or(MemoryEntity.where(id: @project_id)).select(:id)
        relation = MemoryObservation.where(memory_entity_id: members).or(MemoryObservation.where(memory_entity_id: unscoped_entity_ids))
                                    .where.not(id: @fact.id)
        @resolutions ? older_issues(relation) : outdatable(relation)
      end
    end

    def outdatable(relation)
      relation = relation.where("NOT JSON_CONTAINS(memory_observations.tags, ?)", [ SourceFact::SOURCE_FACT_TAG ].to_json)
      @include_inactive ? relation : relation.active
    end

    # MemoryObservation#older_than? in SQL.
    def older_issues(relation)
      relation.active.where(id: ConsolidationFact.where(kind: KnowledgeConsolidation::Kinds::ISSUE).select(:memory_observation_id))
              .where("(memory_observations.created_at, memory_observations.id) < (?, ?)", @fact.created_at, @fact.id)
    end

    # The stored kind may be of an older text, or give way to another rule (KnowledgeConsolidation::Kinds).
    def issues_among(observations)
      kinds = KnowledgeConsolidation::Kinds.read(observations)
      observations.select { |observation| kinds[observation.id] == KnowledgeConsolidation::Kinds::ISSUE }
    end

    # Entities without a project (never a Project root: that is another project) related to the
    # fact's entity in either direction.
    def unscoped_entity_ids
      @unscoped_entity_ids ||= MemoryEntity.where(id: neighbour_ids.to_a, project_id: nil)
                                           .where.not(entity_type: NodeOperationsStrategy::PROJECT_ENTITY_TYPE).pluck(:id)
    end

    # The stamp is read from the row: store_vector writes it without touching loaded records.
    def vector_usable?
      return @vector_usable if defined?(@vector_usable)

      @vector_usable = EmbeddingService.vector_enabled? && MemoryObservation.with_embedding.exists?(id: @fact.id)
    end

    # The fact's stored vector goes in as a binary literal (since 1.98.0; it was a subquery per row),
    # exact over the scope (VectorQuery.nearest), nearest first, then by id.
    #
    # @return [Hash{Integer => Float}] cosine distance per observation id ({} when vectors are off)
    def vector_distances
      return {} unless vector_usable?

      vector = MemoryObservation.stored_vector(@fact.id)
      return {} if vector.blank?

      VectorQuery.nearest(scope.with_embedding.select(:id), vector, k: MAX_LIMIT, exact: true,
                                                                   max_distance: AppSettings.review_number(:fact_supersede_max_distance))
                 .order(:id).to_h { |row| [ row.id, row[:vec_distance].to_f ] }
    end

    # @return [Hash{Integer => String}] the first matching term per observation id
    def term_hits
      @terms.each_with_object({}) do |term, hits|
        like = "%#{MemoryObservation.sanitize_sql_like(term)}%"
        scope.where("memory_observations.content LIKE ?", like).order(:id).limit(MAX_LIMIT).pluck(:id).each { |id| hits[id] ||= term }
      end
    end
  end
end
