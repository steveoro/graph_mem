# frozen_string_literal: true

class EntitiesFetchService
  RELATION_MODES = %w[all internal].freeze
  # The most relations returned per requested entity (relation lifecycle plan, answer 14): an entity
  # past it carries `relations_truncated` and `relations_total`; traverse_graph lists edges uncapped.
  RELATION_LIMIT = 100
  TRUNCATED_NEXT_MOVE = "An entity with relations_truncated has more than #{RELATION_LIMIT} relations: list them with " \
                        "`traverse_graph` from_entity_id or to_entity_id and relation_types, which has no cap.".freeze

  def self.call(**args)
    new(**args).call
  end

  # @param include_ended [Boolean] also return ended relations (default: active only, R2-2)
  # @param topics [Array<String>, nil] only the facts with one of these labels, own or inherited (R4-3a)
  # @param kinds [Array<String>, nil] only the facts of these kinds (KnowledgeConsolidation::KINDS)
  def initialize(entity_ids:, relations: nil, include_ended: false, include_obsolete: false, include_ranked: false,
                 query: nil, observation_limit: nil, strict_single: true,
                 always_rank_observations: false, temporal_window: nil, max_tokens: nil,
                 perspective: nil, topics: nil, kinds: nil, context_active: false)
    @entity_ids = Array(entity_ids).map(&:to_i).uniq
    @relations_mode = relations.presence || default_relations_mode
    @include_ended = include_ended
    @relation_totals = {}
    @include_obsolete = include_obsolete
    @include_ranked = include_ranked
    @query = query
    @observation_limit = observation_limit
    @strict_single = strict_single
    @always_rank_observations = always_rank_observations
    @extraction = TemporalQueryParser.apply(query, temporal_window: temporal_window)
    @temporal_window = @extraction.window
    @effective_query = @extraction.effective_query
    @max_tokens = max_tokens
    @perspective = perspective
    @topic_arguments = { topics: topics, kinds: kinds, narrowed: query.present? || observation_limit.present? }
    @context_active = context_active
  end

  def call
    validate!

    entities_by_id = MemoryEntity
                     .where(id: @entity_ids)
                     .includes(:memory_observations, :active_memory_observations)
                     .index_by(&:id)
    missing_ids = @entity_ids - entities_by_id.keys
    if @strict_single && @entity_ids.one? && missing_ids.any?
      raise ActiveRecord::RecordNotFound, "Entity with ID=#{@entity_ids.first} not found."
    end

    relations = relation_payloads
    entities = entity_payloads(@entity_ids.filter_map { |id| entities_by_id[id] })

    result = {
      entities: entities,
      relations: relations,
      missing_entity_ids: missing_ids,
      relation_scope: @relations_mode
    }
    result[:temporal] = @extraction.diagnostic if @temporal_window
    result.merge!(@topics.call_fields)
    next_moves = [ (TRUNCATED_NEXT_MOVE if @relation_totals.any?), *@topics.next_moves ].compact
    result[:next_move] = next_moves.join(" ") if next_moves.any?
    apply_token_budget!(result)
    result
  end

  private

  def validate!
    if @entity_ids.empty?
      raise GraphMem::InvalidArgumentsError, "entity_ids array cannot be empty."
    end
    unless @relations_mode.in?(RELATION_MODES)
      raise GraphMem::InvalidArgumentsError,
            "relations must be one of: #{RELATION_MODES.join(', ')}."
    end
    unless @perspective.nil? || @perspective.in?(MemoryObservation::PERSPECTIVES)
      raise GraphMem::InvalidArgumentsError,
            "perspective must be one of: #{MemoryObservation::PERSPECTIVES.join(', ')}."
    end
    @topics = Topics.new(**@topic_arguments)
  end

  def default_relations_mode
    @entity_ids.one? ? "all" : "internal"
  end

  # The facts of every entity are chosen first, so their labels, kinds and links load at once.
  def entity_payloads(entities)
    pools = entities.index_with { |entity| observation_pool(entity) }
    @topics.load(pools)
    chosen = entities.index_with { |entity| ranked_observations(@topics.facts(entity)) }
    fact_fields = @topics.fact_fields(chosen.values.flat_map(&:to_a))
    entities.map { |entity| entity_payload(entity, chosen[entity], fact_fields, truncated: truncated?(entity, pools[entity], chosen[entity])) }
  end

  def observation_pool(entity)
    pool = @include_obsolete ? entity.memory_observations : entity.active_memory_observations
    pool = pool.select { |observation| @temporal_window.covers?(observation) } if @temporal_window
    # Perspective is a hard filter on the observation payload, not a rank —
    # same semantics as `search`/`traverse_graph` (closed vocabulary).
    pool = pool.select { |observation| observation.perspective == @perspective } if @perspective.present?
    pool.to_a
  end

  # Whether `topics`, `kinds` or the outline-first load left facts out, or `observation_limit` did.
  def truncated?(entity, pool, observations)
    facts = @topics.facts(entity)
    facts.size < pool.size || (@observation_limit.present? && observations.size < facts.size)
  end

  def entity_payload(entity, observations, fact_fields, truncated:)
    payload = {
      entity_id: entity.id,
      name: entity.name,
      entity_type: entity.entity_type,
      description: entity.description,
      created_at: entity.created_at.iso8601,
      updated_at: entity.updated_at.iso8601,
      observations_truncated: truncated
    }
    # Only past the cap, so an entity under it reads as before.
    payload.merge!(relations_truncated: true, relations_total: @relation_totals[entity.id]) if @relation_totals.key?(entity.id)
    payload.merge!(@topics.entity_fields(entity))
    payload[:observations] = observations.map { |observation| MemoryObservationSerializer.call(observation).merge(fact_fields.fetch(observation.id, {})) }
    payload
  end

  def ranked_observations(observations)
    if @effective_query.present?
      ObservationRankingService.rank(observations, query: @effective_query, limit: @observation_limit)
    elsif @include_ranked || @always_rank_observations || @observation_limit.present?
      ObservationRankingService.rank(observations, mode: "trust", limit: @observation_limit)
    else
      observations
    end
  end

  # The projection's relations, at most RELATION_LIMIT per requested entity: active ones first, then
  # by id, so the cap counts what the call returns. An edge is kept when it is within the cap of
  # either requested end; an entity past it is recorded in @relation_totals.
  def relation_payloads
    base = @include_ended ? MemoryRelation.all : MemoryRelation.active
    scope =
      if @relations_mode == "internal"
        base.where(from_entity_id: @entity_ids, to_entity_id: @entity_ids)
      else
        base.where(from_entity_id: @entity_ids).or(base.where(to_entity_id: @entity_ids))
      end

    relations = scope.distinct.order(:id).to_a
    capped(relations).map { |relation| GraphTraversalSerializer.relation_json(relation) }
  end

  def capped(relations)
    requested = @entity_ids.to_set
    incident = Hash.new { |hash, id| hash[id] = [] }
    relations.sort_by { |relation| [ relation.active? ? 0 : 1, relation.id ] }.each do |relation|
      [ relation.from_entity_id, relation.to_entity_id ].uniq.each { |id| incident[id] << relation if requested.include?(id) }
    end
    kept = Set.new
    incident.each do |id, list|
      @relation_totals[id] = list.size if list.size > RELATION_LIMIT
      list.first(RELATION_LIMIT).each { |relation| kept << relation.id }
    end
    relations.select { |relation| kept.include?(relation.id) }
  end

  # Packs entities (then relations for whatever budget remains) under the
  # optional token budget and records the result for the caller.
  def apply_token_budget!(result)
    return if @max_tokens.blank?

    # Seed the diagnostics with worst-case digits so the item-less envelope
    # counted below over-covers them — real values written after the fit are
    # always narrower, so the final response stays under budget (S6).
    result[:token_budget] = TokenBudget.diagnostics_placeholder(max_tokens: @max_tokens)
    # The reserve covers the fields ToolSuccessResponse appends after the
    # tool returns — the `context` block only when no context is active.
    envelope = result.merge(entities: [], relations: [])
                     .merge(TokenBudget.wrapper_reserve(context_active: @context_active))
    # The reserve holds a default hint's length: a label's hint is longer, so it is counted itself.
    envelope[:next_move] = result[:next_move] if @topics.next_moves.any?
    fetched_ids = result[:entities].map { |entity| entity[:entity_id] }.to_set
    relations_before = result[:relations].size
    entities_fit = TokenBudget.fit_with_envelope(result[:entities], envelope: envelope, max_tokens: @max_tokens)
    result[:entities] = entities_fit.items
    budget_left = @max_tokens - entities_fit.envelope_tokens - entities_fit.estimated_tokens

    used = entities_fit.estimated_tokens
    truncated = entities_fit.truncated

    # Drop relations that touch a budget-dropped entity, but keep incident
    # edges whose far endpoint was never part of the fetched set — those
    # relations still resolve to real entities and never dangle.
    dropped_ids = fetched_ids - entities_fit.items.map { |entity| entity[:entity_id] }
    scoped_relations = result[:relations].reject do |relation|
      dropped_ids.include?(relation[:from_entity_id]) || dropped_ids.include?(relation[:to_entity_id])
    end
    relations_fit = TokenBudget.fit(scoped_relations, max_tokens: [ budget_left, 0 ].max)
    result[:relations] = relations_fit.items
    used += relations_fit.estimated_tokens
    truncated ||= relations_fit.truncated

    result[:token_budget] = TokenBudget.diagnostics(
      max_tokens: @max_tokens, estimated_tokens: used, truncated: truncated,
      envelope_tokens: entities_fit.envelope_tokens,
      items_before: entities_fit.items_before + relations_before,
      items_after: result[:entities].size + result[:relations].size
    )
  end
end
