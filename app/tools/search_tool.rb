# frozen_string_literal: true

class SearchTool < ApplicationTool
  DEFAULT_PAGE = GraphSearch::DEFAULT_PAGE
  DEFAULT_PER_PAGE = GraphSearch::DEFAULT_PER_PAGE
  MAX_PER_PAGE = GraphSearch::MAX_PER_PAGE

  def self.tool_name
    "search"
  end

  mcp_metadata(
    profiles: %i[default readonly maintenance],
    read_only_hint: true,
    destructive_hint: false,
    idempotent_hint: true,
    open_world_hint: false
  )

  title "Search Graph"

  description "Recall what earlier sessions learned before you act. Call before choosing a convention " \
    "(version bump, changelog, docs or test style, config location, release step) and before first editing a " \
    "file or component named in the task; query by the task's project, file paths and component names, not " \
    "only by topic. " \
    "Search or page graph entities through one uniform response envelope. Omit `query` for catalog mode; " \
    "pass `query` alone for ranked summary mode; add `include` values observations and/or relations for subgraph mode. " \
    "Pass optional `page` (default 1), `per_page` (default 20, max 100), legacy alias `limit`, " \
    "`search_in_name`, `search_in_type`, `search_in_aliases`, `search_in_observations` flags (which fields the " \
    "query matches, both modes), `project_id`, `entity_types`, `topics`, `kinds` and `subtree_entity_id` filters (applied " \
    "before ranking; the last three also list with no `query`, the entities with the most matching facts first), and `max_tokens` " \
    "(integer) to pack ranked results under an estimated token budget. Temporal recall: pass `occurred_after`, " \
    "`occurred_before`, and/or `as_of` (ISO 8601) to weight and filter facts by occurred time; temporal phrases in " \
    "the query itself (\"in October 2026\", \"during 2024\", \"last week\") are also understood. " \
    "Active context boosts query matches rather than filtering them. " \
    "Do not use to load known entity IDs; use `get_entities` instead. " \
    "Do not use for multi-hop expansion; use `traverse_graph` instead. " \
    "Do not use for synthesized prose; use `summarize` instead."

  arguments do
    optional(:query).maybe(:string, max_size?: MAX_QUERY_LENGTH).description("Search query. Omit for catalog mode.")
    optional(:include).array(:string).description("Subgraph projections: observations and/or relations.")
    optional(:search_in_name).filled(:bool).description("Match the query against entity names (default true; summary and subgraph modes).")
    optional(:search_in_type).filled(:bool).description("Match the query against entity types (default true; summary and subgraph modes).")
    optional(:search_in_aliases).filled(:bool).description("Match the query against entity aliases (default true; summary and subgraph modes).")
    optional(:search_in_observations).filled(:bool).description("Match the query against observations (default true; summary and subgraph modes).")
    optional(:project_id).filled(:integer).description("Only entities in this Project (the Project entity itself and its members).")
    optional(:entity_types).array(:string).description("Only entities of these types (1-20, exact, case-insensitive).")
    optional(:topics).array(:string).description("Only what carries one of these topic labels, itself or through its entity (1-10), in every " \
      "project unless `project_id` is given; `search` with `list_topics: true` finds others.")
    optional(:kinds).array(:string).description("Only facts of these kinds, and the entities that hold one: #{KnowledgeConsolidation::KINDS.join(', ')}.")
    optional(:subtree_entity_id).filled(:integer).description("Only this entity and its part_of descendants. Also accepts a name.")
    optional(:list_topics).filled(:bool).description("Return the topic labels in use, not entities: the most used, or those matching `query` by name " \
      "or meaning. Takes only `query`, `project_id`, `page` and `per_page`.")
    optional(:page).filled(:integer).description("Page number. Defaults to 1.")
    optional(:per_page).filled(:integer).description("Results per page (1-100). Defaults to 20.")
    optional(:limit).filled(:integer).description("Legacy alias for per_page; per_page wins when both are supplied.")
    optional(:occurred_after).maybe(:string).description("ISO 8601 lower bound for occurred-time recall (valid_from/valid_until, or retention time for undated facts).")
    optional(:occurred_before).maybe(:string).description("ISO 8601 upper bound for occurred-time recall.")
    optional(:as_of).maybe(:string).description("ISO 8601 instant: facts whose validity contains it (or already retained by it) — cannot be combined with occurred_after/occurred_before.")
    optional(:perspective).maybe(:string).description("Observation perspective hard filter: 'world' surfaces only factual observations, 'experience' only work-log entries; omitted returns both.")
    optional(:max_tokens).filled(:integer).description("Estimated token budget (chars/4 heuristic): ranked results are packed until the next item would exceed it.")
  end

  def call(query: nil, include: [], page: nil, per_page: nil, limit: nil,
           search_in_name: true, search_in_type: true, search_in_aliases: true,
           search_in_observations: true, project_id: nil, entity_types: nil, topics: nil, kinds: nil,
           subtree_entity_id: nil, list_topics: false, occurred_after: nil,
           occurred_before: nil, as_of: nil, max_tokens: nil, perspective: nil)
    GraphSearch.call(
      query: query, include: include, page: page, per_page: per_page, limit: limit,
      search_in_name: search_in_name, search_in_type: search_in_type, search_in_aliases: search_in_aliases,
      search_in_observations: search_in_observations, project_id: project_id, entity_types: entity_types,
      topics: topics, kinds: kinds, subtree_entity_id: subtree_entity_id, list_topics: list_topics,
      occurred_after: occurred_after,
      occurred_before: occurred_before, as_of: as_of, max_tokens: max_tokens, perspective: perspective,
      context_scope: graph_mem_context.scoped_entity_scope, logger: logger
    )
  rescue *ToolError::TIMEOUT_CLASSES
    raise
  rescue McpGraphMemErrors::Error, GraphMem::InvalidArgumentsError
    raise
  rescue StandardError => e
    logger.error "SearchTool unexpected error: #{e.class}: #{e.message}"
    raise McpGraphMemErrors::InternalServerError, "An unexpected error occurred."
  end

  # The page's entities, in whichever mode; the topic lookup lists labels, which have no entity_id.
  #
  # @see ApplicationTool#entity_reads
  def entity_reads(_arguments, result) = { returned: (result[:results] || result[:entities]).pluck(:entity_id) }
end
