# frozen_string_literal: true

# The `search` tool's logic, shared by the MCP tool and the operator Search page so both get the
# same results for the same arguments. Catalog mode (no query), ranked summary mode (a query),
# subgraph mode (a query plus `include` projections), or the "topics" listing (no query, but `topics`, `kinds` or
# `subtree_entity_id`: GraphSearch::Topics). `list_topics` finds labels instead (mode "topic_list": GraphSearch::TopicList).
#
#   GraphSearch.call(query: "SynthWidget", context_scope: nil)
#   # => { mode: "summary", results: [...], pagination: { per_page: 20, current_page: 1 }, retrieval: {...} }
#
# Raises GraphMem::InvalidArgumentsError with the tool's own messages; callers map errors.
class GraphSearch
  DEFAULT_PAGE = 1
  DEFAULT_PER_PAGE = 20
  MAX_PER_PAGE = 100
  PROJECTIONS = %w[observations relations].freeze

  # @param query [String, nil] nil for catalog mode
  # @param include [Array<String>] subgraph projections: "observations" and/or "relations"
  # @param page [Integer, nil] 1-based page (default 1)
  # @param per_page [Integer, nil] 1-100 (default 20); `limit` is its legacy alias
  # @param list_topics [Boolean] the topic labels in use, not entities: only `query`, `project_id` and paging go with it
  # @param occurred_after [String, nil] ISO 8601 bounds; `as_of` excludes the other two
  # @param max_tokens [Integer, nil] estimated token budget for the page
  # @param perspective [String, nil] "world" or "experience"
  # @param project_id [Integer, nil] only this Project root and its members (SearchFilter)
  # @param entity_types [Array<String>, nil] only these entity types (SearchFilter)
  # @param topics [Array<String>, nil] only what carries one of these topic labels (SearchFilter)
  # @param kinds [Array<String>, nil] only facts of these kinds, and the entities that hold one (SearchFilter)
  # @param subtree_entity_id [Integer, nil] only this entity and its `part_of` descendants (SearchFilter)
  # @param context_scope [ProjectSubtree::Result, nil] the caller's active context (a boost, never a filter)
  # @param semantic [Boolean] page only: false ranks without the vector channels (no embedding call)
  # @param ambient_context [Boolean] page only: false ignores the "default" bucket's context when
  #   `context_scope` is nil
  # @param text [Boolean] page only: false skips the text channel (Semantic mode)
  # @return [Hash] the tool's response envelope
  def self.call(query:, context_scope:, **options)
    new(query: query, context_scope: context_scope, **options).call
  end

  def initialize(query:, context_scope:, include: [], page: nil, per_page: nil, limit: nil,
                 search_in_name: true, search_in_type: true, search_in_aliases: true,
                 search_in_observations: true, project_id: nil, entity_types: nil, topics: nil, kinds: nil,
                 subtree_entity_id: nil, list_topics: false, occurred_after: nil,
                 occurred_before: nil, as_of: nil, max_tokens: nil, perspective: nil, logger: Rails.logger,
                 semantic: true, ambient_context: true, text: true)
    @query = query
    @context_scope = context_scope
    @include = include
    @page = page
    @per_page = per_page || limit
    @search_fields = { search_in_name: search_in_name, search_in_type: search_in_type,
                       search_in_aliases: search_in_aliases, search_in_observations: search_in_observations }
    @filter_arguments = { project_id: project_id, entity_types: entity_types }
    @list_topics = list_topics == true
    @selection = { topics: topics.presence, kinds: kinds.presence, subtree_entity_id: subtree_entity_id }.compact
    @temporal_bounds = { occurred_after: occurred_after, occurred_before: occurred_before, as_of: as_of }
    @max_tokens = max_tokens
    @perspective = perspective
    @logger = logger
    # Only non-default values are passed on, so the tool's calls stay exactly as before.
    @retrieval_options = { semantic: semantic, ambient_context: ambient_context, text: text }.reject { |_key, value| value }
  end

  # Checks a query search's paging, bounds, perspective and filters as #call does, without searching.
  # @return [void]
  # @raise [GraphMem::InvalidArgumentsError] with the message #call would give
  def validate!
    normalized_paging
    build_temporal_window
    validate_perspective!
    SearchFilter.build(**@filter_arguments, **@selection, **@search_fields, perspective: @perspective)
  end

  # @return [Hash]
  def call
    page, per_page = normalized_paging
    return topic_list(page, per_page) if @list_topics

    projections = normalized_projections
    temporal_window = build_temporal_window
    validate_perspective!
    max_tokens = TokenBudget.validate_max_tokens!(@max_tokens, error_class: GraphMem::InvalidArgumentsError)

    if @query.nil? && @selection.any?
      raise GraphMem::InvalidArgumentsError, "temporal bounds require a query." if temporal_window.present?

      return Topics.call(SearchFilter.build(**@filter_arguments, **@selection, perspective: @perspective),
                         page: page, per_page: per_page, projections: projections, perspective: @perspective, max_tokens: max_tokens,
                         context_active: @context_scope.present?)
    end
    if @query.nil?
      if projections.any? || temporal_window.present? || max_tokens.present?
        raise GraphMem::InvalidArgumentsError, "include, temporal bounds and max_tokens require a query."
      end

      if !@filter_arguments[:project_id].nil? || Array(@filter_arguments[:entity_types]).any?
        raise GraphMem::InvalidArgumentsError, "project_id and entity_types require a query."
      end

      return { mode: "catalog" }.merge(EntityCatalogService.call(page: page, per_page: per_page))
    end
    raise GraphMem::InvalidArgumentsError, "Query term cannot be blank." if @query.blank?

    filter = SearchFilter.build(**@filter_arguments, **@selection, **@search_fields, perspective: @perspective)
    # A default filter narrows nothing: pass nil so the unfiltered code path runs unchanged.
    options = { page: page, per_page: per_page, temporal_window: temporal_window, max_tokens: max_tokens,
                perspective: @perspective, filter: (filter unless filter.default?) }
    if projections.any?
      subgraph_result(projections, **options)
    else
      Summary.call(@query, context_scope: @context_scope, retrieval_options: @retrieval_options, **options)
    end
  end

  private

  def topic_list(page, per_page)
    others = [ @include, @filter_arguments[:entity_types], @selection, @temporal_bounds.values.compact, @perspective, @max_tokens ]
    raise GraphMem::InvalidArgumentsError, TopicList::REFUSED if others.any?(&:present?)
    raise GraphMem::InvalidArgumentsError, "Query term cannot be blank." if @query && @query.blank?

    TopicList.call(query: @query, project_id: SearchFilter.build(project_id: @filter_arguments[:project_id]).project_id, page: page, per_page: per_page)
  end

  def normalized_paging
    page = @page.nil? ? DEFAULT_PAGE : @page.to_i
    per_page = @per_page.nil? ? DEFAULT_PER_PAGE : @per_page.to_i
    raise GraphMem::InvalidArgumentsError, "Page number must be 1 or greater." if page < 1
    unless per_page.between?(1, MAX_PER_PAGE)
      raise GraphMem::InvalidArgumentsError, "Per page count must be between 1 and #{MAX_PER_PAGE}."
    end

    [ page, per_page ]
  end

  def normalized_projections
    normalized = Array(@include).map(&:to_s).uniq
    unknown = normalized - PROJECTIONS
    if unknown.any?
      raise GraphMem::InvalidArgumentsError,
            "include values must be observations and/or relations; received #{unknown.join(', ')}."
    end

    normalized
  end

  def validate_perspective!
    return if @perspective.blank? || MemoryObservation::PERSPECTIVES.include?(@perspective)

    raise GraphMem::InvalidArgumentsError,
          "perspective must be one of #{MemoryObservation::PERSPECTIVES.join(', ')} (world = external fact, experience = work-log entry)."
  end

  def subgraph_result(projections, **options)
    payload = SubgraphSearchService.call(
      query: @query,
      context_scope: @context_scope,
      logger: @logger,
      include_observations: projections.include?("observations"),
      include_relations: projections.include?("relations"),
      **@search_fields,
      **options
    )

    { mode: "subgraph" }.merge(payload)
  end

  def build_temporal_window
    TemporalWindow.from_params(**@temporal_bounds)
  rescue ArgumentError => e
    raise GraphMem::InvalidArgumentsError, e.message
  end
end
