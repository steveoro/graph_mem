# frozen_string_literal: true

# `search`'s subgraph mode: candidates from a whole-phrase `LIKE` on the enabled fields, the vector
# channel and, while `search_fulltext_enabled` is on, the FULLTEXT channel (FulltextSearchStrategy, step 6b
# of the vector search plan), ranked by SearchRelevanceBooster. FULLTEXT adds the entities whose name or
# aliases hold every word of the query, in any order or as a word prefix ("service order" finds
# "Synth Order Service"); off, it isn't run and the candidates are as before it existed. While
# `search_fulltext_observations_enabled` is on, the facts' FULLTEXT channel (ObservationFulltextSearchStrategy,
# step 6c) likewise adds the entities with an active fact holding every word, next to the facts' `LIKE`.
class SubgraphSearchService
  DEFAULT_PAGE = 1
  DEFAULT_PER_PAGE = 20
  MAX_PER_PAGE = 100
  MAX_TEMPORAL_CANDIDATES = 500
  # The most entities each FULLTEXT channel adds.
  MAX_FULLTEXT_CANDIDATES = 500

  def self.call(**args)
    new(**args).call
  end

  def initialize(query:, context_scope: nil, logger: Rails.logger, page: nil, per_page: nil,
                 search_in_name: true, search_in_type: true, search_in_observations: true,
                 search_in_aliases: true, include_observations: true, include_relations: true,
                 temporal_window: nil, max_tokens: nil, perspective: nil, filter: nil)
    @query = query
    @context_scope = context_scope
    @logger = logger
    @page = page.nil? ? DEFAULT_PAGE : page.to_i
    @per_page = per_page.nil? ? DEFAULT_PER_PAGE : per_page.to_i
    @search_fields = {
      name: search_in_name,
      type: search_in_type,
      observations: search_in_observations,
      aliases: search_in_aliases
    }
    @include_observations = include_observations
    @include_relations = include_relations
    @extraction = TemporalQueryParser.apply(query, temporal_window: temporal_window)
    @temporal_window = @extraction.window
    @effective_query = @extraction.effective_query
    @max_tokens = max_tokens
    # C3a: hard filter on observation perspective — `world` surfaces only
    # factual obs, `experience` only work-log obs, nil everything.
    @perspective = perspective
    # Project/type/topic/kind/subtree filter (SearchFilter), applied in every candidate query; the search_in_*
    # flags above keep choosing the lexical fields. nil is the unfiltered path. With topics or kinds, only the
    # facts of @fact_scope match and are returned.
    @filter = filter
    @entity_scope = filter&.entity_scope
    @fact_scope = filter&.fact_scope
  end

  def call
    validate!

    context_ids = @context_scope&.entity_ids
    ids, in_window = candidate_ids(context_ids)
    # A purely temporal query's ordering IS the in-window observation count;
    # re-ranking it by type/structure would discard the only relevance signal.
    # With text plus a window, rank the in-window and out-of-window partitions
    # separately so every in-window candidate outranks every out-of-window one
    # (the partition would otherwise be lost inside the relevance booster).
    rank = ->(list) {
      SearchRelevanceBooster.rank_entity_ids(
        list,
        query: @effective_query,
        context_entity_ids: context_ids
      )
    }
    matching_ids =
      if @extraction.temporal_only? || @temporal_fallback
        # Context boosts order only: in-context candidates rank first.
        context_ids.present? ? ids.partition { |id| context_ids.include?(id) }.flatten : ids
      elsif in_window
        hot, cold = ids.partition { |id| in_window.include?(id) }
        rank.call(hot) + rank.call(cold)
      else
        rank.call(ids)
      end
    page_ids = matching_ids.slice((@page - 1) * @per_page, @per_page) || []

    entities = entities_for(page_ids)
    relations = @include_relations ? relations_for(page_ids) : nil

    response = {
      entities: entities,
      pagination: pagination_for(matching_ids.size),
      retrieval: retrieval_for(context_ids)
    }
    response[:relations] = relations if relations
    response.merge!(@filter.response_fields) if @filter
    apply_token_budget!(response)
    response
  end

  private

  def validate!
    raise GraphMem::InvalidArgumentsError, "Query term cannot be blank." if @query.blank?

    unless @search_fields.values.any?
      raise GraphMem::InvalidArgumentsError,
            "At least one search field (name, type, aliases, observations) must be enabled."
    end
    raise GraphMem::InvalidArgumentsError, "Page number must be 1 or greater." if @page < 1
    return if @per_page.between?(1, MAX_PER_PAGE)

    raise GraphMem::InvalidArgumentsError,
          "Per page count must be between 1 and #{MAX_PER_PAGE}."
  end

  # Returns [candidate_ids, in_window_set_or_nil]. Purely temporal queries
  # (phrase stripped to nothing) list entities by in-window observation
  # count — capped at MAX_TEMPORAL_CANDIDATES with a diagnostic flag — and
  # date-windowed queries whose residual terms match nothing fall back to the
  # same listing. Otherwise text+vector matches are ordered with the window
  # partition: the temporal lookup only ranks the candidates the other
  # channels already produced, never the whole graph.
  def candidate_ids(context_ids)
    if @extraction.temporal_only?
      # Context is a ranking boost only — never a candidate filter.
      ids = temporal_candidate_ids(nil)
      return [ ids, nil ]
    end

    ids = merge_vector_ids(fulltext_merged_ids(text_matching_ids))

    # Fallback: a windowed query whose residual terms match nothing behaves
    # like a temporal-only query instead of returning an empty subgraph.
    # Residual terms are matched individually: filler words that survive
    # ("changes") would otherwise empty the whole-phrase match and the
    # fallback would inject unrelated in-window entities — "alpha changes
    # in august 2026" must still find Alpha.
    if @temporal_window && ids.empty?
      # Terms under 3 chars are skipped: one-letter leftovers would LIKE-match
      # nearly every entity and mask the fallback decision.
      term_ids = TemporalQueryParser.residual_terms(@effective_query)
                                    .select { |term| term.length >= 3 }
                                    .flat_map { |term| text_matching_ids(term) }.uniq
      if term_ids.empty?
        @temporal_fallback = true
        return [ temporal_candidate_ids(nil), nil ]
      end
      ids = term_ids
    end
    return [ ids, nil ] unless @temporal_window

    scoped = context_ids.present? ? ids & context_ids : ids
    in_window = if scoped.empty?
      Set.new
    else
      TemporalSearchStrategy.new.search(@temporal_window, limit: nil, entity_ids: scoped, **fact_options.slice(:facts)).to_set
    end
    [ ids, in_window ]
  end

  # In-window entity ids ordered by observation count, capped so a broad
  # window cannot pluck every entity id before paging. The cap is reported
  # via retrieval.temporal.candidates_truncated.
  def temporal_candidate_ids(context_ids)
    ids = TemporalSearchStrategy.new.search(
      @temporal_window, limit: MAX_TEMPORAL_CANDIDATES + 1, entity_ids: context_ids, **fact_options
    )
    @temporal_candidates_truncated = ids.size > MAX_TEMPORAL_CANDIDATES
    ids.first(MAX_TEMPORAL_CANDIDATES)
  end

  def text_matching_ids(term = nil)
    base_query = MemoryEntity.distinct
    base_query = base_query.merge(@entity_scope) if @entity_scope
    conditions = []
    params = { like_query_term: "%#{(term || @effective_query).downcase}%" }

    conditions << "LOWER(memory_entities.name) LIKE :like_query_term" if @search_fields[:name]
    conditions << "LOWER(memory_entities.entity_type) LIKE :like_query_term" if @search_fields[:type]
    conditions << "LOWER(memory_entities.aliases) LIKE :like_query_term" if @search_fields[:aliases]
    if @search_fields[:observations]
      base_query = base_query.left_joins(:memory_observations)
      condition = "(memory_observations.status = :active_status AND LOWER(memory_observations.content) LIKE :like_query_term"
      if @perspective.present?
        condition += " AND memory_observations.perspective = :perspective"
        params[:perspective] = @perspective
      end
      if @fact_scope
        condition += " AND memory_observations.id IN (:fact_ids)"
        params[:fact_ids] = @fact_scope.select(:id)
      end
      conditions << "#{condition})"
      params[:active_status] = MemoryObservation::ACTIVE_STATUS
    end

    base_query.where(conditions.join(" OR "), params).pluck(:id).uniq
  end

  # The `LIKE` matches, then the FULLTEXT ones they don't hold: the entities' (name and aliases), then the
  # facts'. Every word must match here (`+tok*`): the `LIKE` is a whole-phrase match, and the booster's ranking
  # would bury it under entities that hold only one of the words. The entity index covers name and aliases
  # together, so that channel runs only when both are on; the facts' channel only when observations are
  # searched, on active facts of the perspective asked for, as the facts' `LIKE`. Only when one of them could
  # run are the switches read (AppSettings.search_settings, the one settings query of a search).
  def fulltext_merged_ids(matching_ids)
    entity_channel = @search_fields[:name] && @search_fields[:aliases]
    fact_channel = @search_fields[:observations]
    return matching_ids unless entity_channel || fact_channel

    settings = AppSettings.search_settings
    fulltext_ids = []
    if entity_channel && settings.fulltext
      fulltext_ids += FulltextSearchStrategy.new.search(@effective_query, limit: MAX_FULLTEXT_CANDIDATES, require_all: true, **scope_option)
    end
    if fact_channel && settings.observation_fulltext
      fulltext_ids += ObservationFulltextSearchStrategy.new.search(@effective_query, limit: MAX_FULLTEXT_CANDIDATES, perspective: @perspective,
                                                                                     require_all: true, **fact_options)
    end
    fulltext_ids.empty? ? matching_ids : (matching_ids + fulltext_ids).uniq
  end

  def merge_vector_ids(matching_ids)
    strategy = VectorSearchStrategy.new
    if @perspective.present?
      vector_ids = strategy.search_observations(@effective_query, limit: @per_page * 2, perspective: @perspective,
                                                                  **fact_options)
      (matching_ids + vector_ids).uniq
    else
      vector_ids = strategy.search(@effective_query, limit: @per_page * 2, **scope_option).map { |result| result.entity.id }
      (matching_ids + vector_ids).uniq
    end
  rescue *ToolError::TIMEOUT_CLASSES
    raise
  rescue StandardError => e
    @logger.debug "SubgraphSearchService: vector search unavailable, using text only — #{e.message}"
    matching_ids
  end

  # Strategies get `scope:` only when the filter narrows entities, so unfiltered calls are unchanged.
  def scope_option
    @entity_scope ? { scope: @entity_scope } : {}
  end

  # The fact channels also get `facts:` when the filter has topics or kinds.
  def fact_options = @filter&.channel_options || {}

  def entities_for(entity_ids)
    return [] if entity_ids.empty?

    order_sql = entity_ids.map.with_index { |id, index| "WHEN #{id} THEN #{index}" }.join(" ")
    entities = MemoryEntity.where(id: entity_ids)
                           .includes(:active_memory_observations)
                           .order(Arel.sql("CASE id #{order_sql} END")).to_a
    return entities.map { |entity| entity_payload(entity) } unless @include_observations

    observations = observations_for(entities)
    fact_fields = FactResolutions::Reader.call(observations.values.flatten, every_kind: @filter&.kinds.present?)
    entities.map do |entity|
      entity_payload(entity).merge(observations: observations[entity.id].map do |observation|
        MemoryObservationSerializer.call(observation).merge(fact_fields.fetch(observation.id, {}))
      end)
    end
  end

  # Each entity's active facts in the window, of the perspective, and of the filter's topics and kinds.
  #
  # @return [Hash{Integer => Array<MemoryObservation>}] by entity id
  def observations_for(entities)
    allowed = @fact_scope&.where(memory_entity_id: entities.map(&:id))&.pluck(:id)&.to_set
    entities.to_h do |entity|
      observations = entity.active_memory_observations.to_a
      observations = observations.select { |observation| @temporal_window.covers?(observation) } if @temporal_window
      observations = observations.select { |observation| observation.perspective == @perspective } if @perspective.present?
      observations = observations.select { |observation| allowed.include?(observation.id) } if allowed
      [ entity.id, observations ]
    end
  end

  def entity_payload(entity)
    {
      entity_id: entity.id,
      name: entity.name,
      entity_type: entity.entity_type,
      aliases: entity.aliases,
      created_at: entity.created_at.iso8601,
      updated_at: entity.updated_at.iso8601
    }
  end

  # Packs entities (then relations for whatever budget remains) under the
  # optional token budget and records the result in retrieval diagnostics.
  # Relations are scoped to the kept entity endpoints first — a relation whose
  # entities were dropped by the budget is never returned dangling.
  def apply_token_budget!(response)
    return if @max_tokens.blank?

    # Seed the diagnostics with worst-case digits so the item-less envelope
    # counted below over-covers them — real values written after the fit are
    # always narrower, so the final response stays under budget (S6).
    response[:retrieval][:token_budget] = TokenBudget.diagnostics_placeholder(max_tokens: @max_tokens)
    # The reserve covers the fields ToolSuccessResponse appends after the
    # tool returns — the `context` block only when no context is active.
    envelope = response.merge(entities: [], relations: [])
                       .merge(TokenBudget.wrapper_reserve(context_active: @context_scope.present?))
    entities_fit = TokenBudget.fit_with_envelope(response[:entities], envelope: envelope, max_tokens: @max_tokens)
    budget_left = @max_tokens - entities_fit.envelope_tokens - entities_fit.estimated_tokens
    fetched_ids = response[:entities].map { |entity| entity[:entity_id] }.to_set
    response[:entities] = entities_fit.items

    used = entities_fit.estimated_tokens
    truncated = entities_fit.truncated

    relations_before = response[:relations].is_a?(Array) ? response[:relations].size : 0

    if response[:relations].is_a?(Array)
      # Drop relations that touch a budget-dropped entity; relations between
      # kept entities and outside the fetched set stay (they never dangle).
      dropped_ids = fetched_ids - entities_fit.items.map { |entity| entity[:entity_id] }
      scoped_relations = response[:relations].reject do |relation|
        dropped_ids.include?(relation[:from_entity_id]) || dropped_ids.include?(relation[:to_entity_id])
      end
      relations_fit = TokenBudget.fit(scoped_relations, max_tokens: [ budget_left, 0 ].max)
      response[:relations] = relations_fit.items
      used += relations_fit.estimated_tokens
      truncated ||= relations_fit.truncated
    end

    response[:retrieval][:token_budget] = TokenBudget.diagnostics(
      max_tokens: @max_tokens, estimated_tokens: used, truncated: truncated,
      envelope_tokens: entities_fit.envelope_tokens,
      items_before: entities_fit.items_before + relations_before,
      items_after: entities_fit.items_after + (response[:relations]&.size || 0)
    )
  end

  def relations_for(entity_ids)
    return [] if entity_ids.empty?

    # Active edges only: search shows what is connected now (relation lifecycle plan, answer 4).
    MemoryRelation.active.where(from_entity_id: entity_ids, to_entity_id: entity_ids)
                  .map { |relation| GraphTraversalSerializer.relation_json(relation) }
  end

  def pagination_for(total_entities)
    {
      total_entities: total_entities,
      per_page: @per_page,
      current_page: @page,
      total_pages: [ (total_entities.to_f / @per_page).ceil, 1 ].max
    }
  end

  def retrieval_for(context_ids)
    {
      scope_entity_count: context_ids&.size,
      scope_truncated: @context_scope&.truncated == true,
      scope_max_entities: @context_scope&.max_entities
    }.merge(@temporal_window.present? ? { temporal: temporal_diagnostic } : {})
     .merge(@filter&.diagnostic ? { filters: @filter.diagnostic } : {})
  end

  def temporal_diagnostic
    @extraction.diagnostic.merge(
      fallback: (@temporal_fallback ? "temporal_only" : nil),
      candidates_truncated: (@temporal_candidates_truncated ? true : nil)
    ).compact
  end
end
