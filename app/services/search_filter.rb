# frozen_string_literal: true

# What a search may match, applied inside every channel before ranking: one Project (the root
# and its members), a list of entity types, and which fields the query is matched against. Built
# and validated once per request by GraphSearch, the REST search endpoint and the Search page.
#
# Dream State R4-3a (docs/plans/done/knowledge-consolidation-plan.md item 5) adds the `search` tool's `topics`, `kinds` and
# `subtree_entity_id`. With `topics` an entity passes when its labels match or it holds a matching fact, and the fact
# channels see the matching facts only (`fact_scope`); with `kinds` an entity passes when it holds a fact of one of them
# (and of the topics, with both); with a subtree, when it is that entity or below it. Their entity ids are read once here.
#
#   filter = SearchFilter.build(project_id: 12, entity_types: [ "Component" ], search_in_observations: false)
#   filter.entity_scope # => MemoryEntity relation (id = 12 OR project_id = 12) AND entity_type IN (...)
#   filter.fields       # => [:name, :entity_type, :aliases]
#   SearchFilter.build.default? # => true (every channel runs exactly as without a filter)
#   SearchFilter.build(topics: [ "release" ]).fact_scope # => MemoryObservation relation (labelled "release")
class SearchFilter
  MAX_ENTITY_TYPES = 20
  MAX_ENTITY_TYPE_LENGTH = 100
  # search_in_* flag => the field it enables, in the order the flags are declared
  FLAG_FIELDS = { search_in_name: :name, search_in_type: :entity_type, search_in_aliases: :aliases,
                  search_in_observations: :observations }.freeze
  # The entity text fields (EntitySearchStrategy's LIKE columns); observations are separate
  TEXT_FIELDS = %i[name entity_type aliases].freeze

  attr_reader :project_id, :entity_types, :fields
  # @return [TopicLabels::Filter, nil]
  attr_reader :topics
  # @return [Array<String>, nil]
  attr_reader :kinds

  # @param project_id [Integer, String, nil] id of a Project root entity
  # @param entity_types [Array<String>, nil] 1-20 types, exact and case-insensitive; [] = omitted
  # @param topics [Array<String>, nil] topic labels, 1-10 (TopicLabels::Filter)
  # @param kinds [Array<String>, nil] fact kinds (KnowledgeConsolidation::KINDS)
  # @param subtree_entity_id [Integer, nil] any entity: it and its active `part_of` descendants, at most 1,000
  # @param perspective [String, nil] the call's validated perspective: with topics or kinds, only a matching fact of it
  #   lets an entity pass. `fact_scope` leaves it out: every fact channel takes it itself
  # @param search_in_name [Boolean] and the other three flags: which fields the query matches
  # @return [SearchFilter] frozen
  # @raise [GraphMem::InvalidArgumentsError] with the tool's validation messages
  def self.build(project_id: nil, entity_types: nil, topics: nil, kinds: nil, subtree_entity_id: nil, perspective: nil,
                 search_in_name: true, search_in_type: true, search_in_aliases: true, search_in_observations: true)
    flags = { search_in_name: search_in_name, search_in_type: search_in_type,
              search_in_aliases: search_in_aliases, search_in_observations: search_in_observations }
    new(project_id: normalize_project_id(project_id), entity_types: normalize_entity_types(entity_types),
        topics: TopicLabels::Filter.build(topics), kinds: KnowledgeConsolidation::Kinds.validate!(kinds),
        subtree: resolve_subtree(subtree_entity_id), perspective: perspective, fields: FLAG_FIELDS.filter_map { |flag, field| field unless flags[flag] == false })
  end

  def self.normalize_project_id(value)
    return nil if value.nil?

    id = value.is_a?(Integer) ? value : Integer(value.to_s, 10, exception: false)
    project = id&.positive? && MemoryEntity.find_by(id: id, project_id: nil, entity_type: NodeOperationsStrategy::PROJECT_ENTITY_TYPE)
    raise GraphMem::InvalidArgumentsError, "project_id must be the id of a Project entity." unless project

    project.id
  end

  def self.normalize_entity_types(value)
    return [] if value.nil? || (value.respond_to?(:empty?) && value.empty?)

    types = value.is_a?(Array) && value.all?(String) ? value.map(&:strip).uniq(&:downcase) : nil
    unless types&.size&.between?(1, MAX_ENTITY_TYPES) && types.all? { |type| type.length.between?(1, MAX_ENTITY_TYPE_LENGTH) }
      raise GraphMem::InvalidArgumentsError, "entity_types must be a list of 1 to #{MAX_ENTITY_TYPES} non-blank entity types."
    end

    types
  end

  def self.resolve_subtree(value)
    return nil if value.nil?

    id = value.is_a?(Integer) ? value : Integer(value.to_s, 10, exception: false)
    raise GraphMem::InvalidArgumentsError, "subtree_entity_id must be the id of an entity." unless id&.positive? && MemoryEntity.exists?(id: id)

    ProjectSubtree.resolve(id, active_only: true)
  end
  private_class_method :new, :normalize_project_id, :normalize_entity_types, :resolve_subtree

  def initialize(project_id:, entity_types:, fields:, topics: nil, kinds: nil, subtree: nil, perspective: nil)
    if fields.empty?
      raise GraphMem::InvalidArgumentsError, "At least one search field (name, type, aliases, observations) must be enabled."
    end

    @project_id = project_id
    @entity_types = entity_types.freeze
    @fields = fields.freeze
    @topics = topics
    @kinds = kinds
    @subtree = subtree
    @perspective = perspective
    @entity_ids = selected_entity_ids
    freeze
  end

  # @return [Boolean] true when nothing is narrowed: no project, no types, no R4-3a filter, every field on
  def default?
    project_id.nil? && entity_types.empty? && !selective? && fields == FLAG_FIELDS.values
  end

  # @return [Boolean] whether `topics`, `kinds` or a subtree is given: what may match is then named, so such a filter
  #   can list with no query (GraphSearch::Topics), and the active context only boosts, in the fact channels too
  def selective? = !(topics.nil? && kinds.nil? && @subtree.nil?)

  # @return [ActiveRecord::Relation, nil] the entities the filter allows, or nil when no part of it
  #   restricts entities
  def entity_scope
    return nil if project_id.nil? && entity_types.empty? && !selective?

    scope = MemoryEntity.all
    scope = scope.where(id: project_id).or(MemoryEntity.where(project_id: project_id)) if project_id
    scope = scope.where(entity_type: entity_types) if entity_types.any?
    scope = scope.where(id: @entity_ids) if @entity_ids
    scope
  end

  # @return [ActiveRecord::Relation<MemoryObservation>, nil] the facts `topics` and `kinds` allow, of any status; nil
  #   when neither is given
  def fact_scope
    return topics&.facts unless kinds

    scope = KnowledgeConsolidation::Kinds.scope(kinds)
    topics ? scope.and(topics.facts) : scope
  end

  # @return [Hash] what a fact channel is given: `scope:` and `facts:`, each only when it restricts something, so an
  #   unfiltered call is unchanged
  def channel_options = { scope: entity_scope, facts: fact_scope }.compact

  # @return [Hash] `topics_unknown` when `topics` is given, with its `next_move` when a label is unknown or ignored
  def response_fields
    return {} unless topics

    { topics_unknown: topics.unknown, next_move: (TopicLabels::Filter::UNKNOWN_NEXT_MOVE if topics.unknown.any?) }.compact
  end

  # @return [Array<Symbol>] the enabled entity text fields (subset of TEXT_FIELDS)
  def text_fields
    fields & TEXT_FIELDS
  end

  # @return [Boolean] whether the text and entity-vector channels run (any entity text field on)
  def entity_text?
    text_fields.any?
  end

  # @return [Boolean] whether the observation channels run
  def observations?
    fields.include?(:observations)
  end

  # @return [Hash, nil] `retrieval.filters`: `{ project_id:, entity_types:, search_in: [...] }`, with `topics` (as read),
  #   `kinds`, `subtree_entity_id` and `subtree_truncated` when given; nil when default
  def diagnostic
    return nil if default?

    { project_id: project_id, entity_types: entity_types,
      search_in: FLAG_FIELDS.filter_map { |flag, field| flag.to_s.delete_prefix("search_in_") if fields.include?(field) } }
      .merge({ topics: topics&.labels&.map(&:label), kinds: kinds, subtree_entity_id: @subtree&.entity_ids&.first,
               subtree_truncated: @subtree&.truncated || nil }.compact)
  end

  private

  # @return [Array<Integer>, nil] the entities the topics, the kinds and the subtree leave together; nil when none is given
  def selected_entity_ids
    subtree_ids = @subtree&.entity_ids
    return subtree_ids unless topics || kinds

    facts = fact_scope.active
    facts = facts.where(perspective: @perspective) if @perspective.present?
    holders = facts.distinct.pluck(:memory_entity_id)
    ids = kinds ? holders : topics.carriers | holders
    subtree_ids ? ids & subtree_ids : ids
  end
end
