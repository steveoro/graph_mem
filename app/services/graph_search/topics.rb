# frozen_string_literal: true

class GraphSearch
  # `search` with `topics`, `kinds` or `subtree_entity_id` and no query (mode "topics"; Dream State R4-3a,
  # docs/plans/done/knowledge-consolidation-plan.md item 5): the entities the filter lets through, those with the most
  # matching facts first, then by name, paged. Each row has the entity's labels (own and inherited, as `get_entities`
  # shows them), `topic_facts` (its matching facts, or every active one with a subtree only) and, once a pass wrote
  # it, the summary of the first requested label there. `include` adds the matching facts to each row, and the
  # relations between the page's entities.
  #
  #   GraphSearch::Topics.call(SearchFilter.build(topics: [ "factory" ]), page: 1, per_page: 20)
  #   # => { mode: "topics", results: [ { entity_id: 7, name: "SynthApp Conventions", …, topic_facts: 9 }, … ],
  #   #      pagination: { … }, retrieval: { filters: { … } }, topics_unknown: [] }
  class Topics
    # @param filter [SearchFilter] a selective one (SearchFilter#selective?)
    # @param page [Integer] validated, >= 1
    # @param per_page [Integer] validated, 1-100
    # @param projections [Array<String>] "observations" and/or "relations"
    # @param perspective [String, nil] only facts of this perspective are counted and returned
    # @param max_tokens [Integer, nil] validated budget
    # @param context_active [Boolean] for the budget's envelope
    # @return [Hash] `{ mode: "topics", results:, pagination:, retrieval: }`, with SearchFilter#response_fields
    def self.call(filter, page:, per_page:, projections: [], perspective: nil, max_tokens: nil, context_active: false)
      new(filter, projections, perspective).call(page, per_page, max_tokens, context_active)
    end

    def initialize(filter, projections, perspective)
      @filter = filter
      @projections = projections
      @effective = filter.topics&.effective || TopicLabels::Effective.new
      @facts = (filter.fact_scope || MemoryObservation.all).active
      @facts = @facts.where(perspective: perspective) if perspective.present?
    end

    # @return [Hash]
    def call(page, per_page, max_tokens, context_active)
      entities = ranked
      response = { mode: "topics", results: rows(entities.drop((page - 1) * per_page).first(per_page)),
                   pagination: { total_entities: entities.size, per_page: per_page, current_page: page,
                                 total_pages: [ (entities.size.to_f / per_page).ceil, 1 ].max },
                   retrieval: { filters: @filter.diagnostic } }.merge(@filter.response_fields)
      response[:relations] = [] if @projections.include?("relations")
      response[:results] = Summary.pack(response, max_tokens: max_tokens, context_active: context_active) if max_tokens
      add_relations(response, max_tokens) if response.key?(:relations)
      response
    end

    private

    # @return [Array<Hash>] every entity that passes, as the start of its row
    def ranked
      entities = @filter.entity_scope.pluck(:id, :name, :entity_type, :project_id)
      counts = @facts.where(memory_entity_id: @filter.entity_scope.select(:id)).group(:memory_entity_id).count
      entities.map { |id, name, type, project_id| { entity_id: id, name: name, entity_type: type, project_id: project_id, topic_facts: counts.fetch(id, 0) } }
              .sort_by { |row| [ -row[:topic_facts], row[:name].downcase, row[:entity_id] ] }
    end

    def rows(page)
      ids = page.pluck(:entity_id)
      labels = @effective.entities(ids)
      first = @filter.topics&.labels&.first
      summaries = first ? TopicSummary.texts(ids, @effective) : {}
      observations = @projections.include?("observations") ? observations(ids) : nil
      page.map do |row|
        id = row[:entity_id]
        row.merge({ topics: labels.fetch(id).map(&:to_h), summary: first && summaries[[ id, first.id ]], observations: observations && observations.fetch(id, []) }.compact)
      end
    end

    # @return [Hash{Integer => Array<Hash>}] the matching facts of the page's entities, by entity id
    def observations(ids)
      facts = @facts.where(memory_entity_id: ids).order(:id).to_a
      fields = FactResolutions::Reader.call(facts, every_kind: @filter.kinds.present?)
      facts.group_by(&:memory_entity_id).transform_values do |list|
        list.map { |fact| MemoryObservationSerializer.call(fact).merge(fields.fetch(fact.id, {})) }
      end
    end

    # The active relations between the entities returned, within what the budget has left.
    def add_relations(response, max_tokens)
      ids = response[:results].pluck(:entity_id)
      relations = MemoryRelation.active.where(from_entity_id: ids, to_entity_id: ids).order(:id).map { |relation| GraphTraversalSerializer.relation_json(relation) }
      if max_tokens
        budget = response[:retrieval][:token_budget]
        fit = TokenBudget.fit(relations, max_tokens: [ max_tokens - budget[:envelope_tokens] - budget[:estimated_tokens], 0 ].max)
        relations = fit.items
        budget[:truncated] ||= fit.truncated
        budget[:estimated_tokens] += fit.estimated_tokens
      end
      response[:relations] = relations
    end
  end
end
