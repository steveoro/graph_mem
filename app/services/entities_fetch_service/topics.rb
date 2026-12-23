# frozen_string_literal: true

class EntitiesFetchService
  # The topic labels' part of one `get_entities` call (Dream State R4-3a, docs/plans/done/knowledge-consolidation-plan.md
  # item 5): the `topics` and `kinds` filters, each entity's labels and outline, the outline-first load of a very long
  # list (`topic_outline_only_over`, off at 0), and each returned fact's `kind`, `fixed_by` and `fixes`. An entity with
  # no labels and facts with no kind or link read as before R4.
  #
  #   topics = EntitiesFetchService::Topics.new(topics: [ "release" ], kinds: nil, narrowed: false)
  #   topics.load(pools)                      # pools: { entity => the facts the other filters left }
  #   topics.facts(entity)                    # => the facts to return, before ranking
  #   topics.entity_fields(entity)            # => { topics: [ … ], topic_outline: [ … ] }
  #   topics.fact_fields(returned)[fact.id]   # => { kind: "rule" }
  class Topics
    OUTLINE_ONLY_NEXT_MOVE = "A long entity came with its topic_outline and only its unlabelled facts: call `get_entities` " \
                             "again with `topics` naming the outline's labels your task needs."

    # @param topics [Array<String>, nil]
    # @param kinds [Array<String>, nil]
    # @param narrowed [Boolean] the call has a `query` or an `observation_limit`, so no list loads outline-first
    # @raise [GraphMem::InvalidArgumentsError] for an unknown kind, or labels past the limits
    def initialize(topics:, kinds:, narrowed:)
      @effective = TopicLabels::Effective.new
      @filter = TopicLabels::Filter.build(topics, effective: @effective)
      @kinds = KnowledgeConsolidation::Kinds.validate!(kinds)
      @outline_only_over = narrowed || @filter || @kinds ? 0 : AppSettings.topic_outline_only_over_facts
    end

    # @param pools [Hash{MemoryEntity => Array<MemoryObservation>}] every entity of the call, with the facts the
    #   perspective, the temporal window and `include_obsolete` leave
    # @return [self]
    def load(pools)
      @labels = @effective.entities(pools.keys.map(&:id))
      @outlines = TopicLabels::Outline.new(@effective).rows(pools.keys.to_h { |entity| [ entity.id, entity.active_memory_observations.to_a ] })
      @facts = filtered(pools).to_h { |entity, facts| [ entity.id, outline_only?(entity) ? unlabelled(facts) : facts ] }
      self
    end

    # @param entity [MemoryEntity]
    # @return [Array<MemoryObservation>] the entity's facts to return
    def facts(entity) = @facts.fetch(entity.id)

    # @param entity [MemoryEntity]
    # @return [Hash] `topics` and `topic_outline`, each only when the entity has one
    def entity_fields(entity)
      { topics: @labels.fetch(entity.id).map(&:to_h).presence, topic_outline: @outlines[entity.id] }.compact
    end

    # @param facts [Array<MemoryObservation>] every fact the call returns
    # @return [Hash{Integer => Hash}] FactResolutions::Reader's fields by fact id
    def fact_fields(facts) = FactResolutions::Reader.call(facts, every_kind: @kinds.present?)

    # @return [Hash] `topics_unknown`, when the call has `topics`
    def call_fields = @filter ? { topics_unknown: @filter.unknown } : {}

    # @return [Array<String>] what to do next, when a label is unknown or a list came outline-first
    def next_moves
      [ (TopicLabels::Filter::UNKNOWN_NEXT_MOVE if @filter&.unknown&.any?), (OUTLINE_ONLY_NEXT_MOVE if @outline_only) ].compact
    end

    private

    def filtered(pools)
      facts = pools.values.flatten
      ids = @filter&.matching_ids(facts)
      kinds = @kinds && KnowledgeConsolidation::Kinds.read(facts)
      return pools unless ids || kinds

      pools.transform_values { |list| list.select { |fact| (ids.nil? || ids.include?(fact.id)) && (kinds.nil? || @kinds.include?(kinds[fact.id])) } }
    end

    # Only an entity that has an outline: without one its labels wouldn't show what was left out.
    def outline_only?(entity)
      return false unless @outline_only_over.positive? && @outlines.key?(entity.id) && entity.active_memory_observations.size > @outline_only_over

      @outline_only = true
    end

    def unlabelled(facts)
      own = @effective.facts(facts, inherited: false)
      facts.select { |fact| own.fetch(fact.id).empty? }
    end
  end
end
