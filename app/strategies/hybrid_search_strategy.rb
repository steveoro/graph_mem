# frozen_string_literal: true

# Combines text-based (EntitySearchStrategy) and vector-based (VectorSearchStrategy)
# search results using weighted Reciprocal Rank Fusion (RRF), then applies
# post-fusion boosts for name matching, entity type priority, structural
# importance, and graduated context boosting.
#
# Each channel's contribution is multiplied by its weight, a Settings field (`search_weight_<channel>`,
# 0 to 3, default 1.0) read once per search, with the FULLTEXT switches, in one query (AppSettings.search_settings). At 1.0 the scores and the order
# are the unweighted ones; a channel at 0 still runs and still finds its candidates (and labels them),
# but adds nothing to their score, so those results rank by the other boosts (name match, relations,
# context) and after the results other channels found (Steve, 2026-12-03). Subgraph mode doesn't use RRF
# and ignores the weights.
#
# The FULLTEXT channel (FulltextSearchStrategy, step 6b, 1.98.0) runs only while `search_fulltext_enabled`
# is on: a fifth RRF channel next to the text one, labelled "fulltext", weighted by `search_weight_fulltext`.
# The facts' FULLTEXT channel (ObservationFulltextSearchStrategy, step 6c) runs only while
# `search_fulltext_observations_enabled` is on: a sixth, next to the observation-vector one, any word matching,
# its entities ranked by their best fact, labelled "observation_fulltext", weighted by
# `search_weight_observation_fulltext`. Both are lexical, so they follow the text channel's `text:` flag. While a
# switch is off its channel isn't run and its weight is ignored, so search is exactly as before it existed.
class HybridSearchStrategy
  RRF_K = 60
  # What a purely temporal query runs of the other channels: none.
  NO_CHANNELS = { text: [], fulltext: [], entity_vector: [], observation_vector: [], observation_fulltext: [] }.freeze

  SearchResult = Struct.new(:entity, :score, :matched_fields, keyword_init: true) do
    def to_h
      {
        entity_id: entity.id,
        name: entity.name,
        entity_type: entity.entity_type,
        project_id: entity.project_id,
        description: entity.description,
        aliases: entity.aliases,
        memory_observations_count: entity.memory_observations_count,
        created_at: entity.created_at.iso8601,
        updated_at: entity.updated_at.iso8601,
        relevance_score: score.round(4),
        matched_fields: matched_fields
      }
    end
  end

  def initialize
    @text_strategy = EntitySearchStrategy.new
    @fulltext_strategy = FulltextSearchStrategy.new
    @observation_fulltext_strategy = ObservationFulltextSearchStrategy.new
    @vector_strategy = VectorSearchStrategy.new
    @temporal_strategy = TemporalSearchStrategy.new
    @logger = Rails.logger
  end

  # @param query [String]
  # @param limit [Integer]
  # @param semantic [Boolean] When false, skip vector search entirely
  # @param context_entity_ids [Array<Integer>, nil] Entity IDs to boost (from GraphMemContext)
  # @param scope_entity_ids [Array<Integer>, nil] Hard scope for observation-vector and temporal channels
  # @param temporal_window [TemporalWindow, nil] Optional occurred-time window: re-weights entities that
  #   already matched another channel — the window never injects unrelated entities on its own
  # @param temporal_only [Boolean] When true (the query is nothing but a temporal phrase), the temporal
  #   channel IS the base result set and text/vector channels are skipped
  # @param text [Boolean] When false, skip the text channel and both FULLTEXT channels (semantic-only ranking)
  # @param filter [SearchFilter, nil] project/type/field/topic/kind/subtree filter applied inside every channel
  #   before fusion; nil is the unfiltered path. With topics, kinds or a subtree the context keeps no fact channel to
  #   its own entities: the filter says what may match, so a label's facts come back from every project
  # @return [Array<SearchResult>]
  def search(query, limit: 50, semantic: true, context_entity_ids: nil, scope_entity_ids: nil,
             temporal_window: nil, temporal_only: false, perspective: nil, text: true, filter: nil)
    @query = query.to_s.strip
    settings = AppSettings.search_settings
    weights = settings.weights_in_force

    channels = if temporal_only && temporal_window.present?
      NO_CHANNELS
    else
      run_channels(query, limit * 2, settings, semantic: semantic, text: text, filter: filter, perspective: perspective,
                                               scoped_ids: scope_entity_ids || (context_entity_ids unless filter&.selective?))
    end

    temporal_entity_ids =
      if temporal_window.blank?
        []
      elsif temporal_only
        @temporal_strategy.search(temporal_window, limit: limit * 2, entity_ids: scope_entity_ids,
                                  perspective: perspective, **fact_options(filter))
      else
        candidates = channels[:text].map { |result| result.entity.id } + channels[:fulltext] +
                     channels[:entity_vector].map { |result| result.entity.id } + channels[:observation_vector] +
                     channels[:observation_fulltext]
        temporal_rerank(temporal_window, candidates, scope_entity_ids, perspective, filter)
      end

    scores, entities, matched = build_score_maps(
      channels[:text], channels[:entity_vector], channels[:observation_vector], temporal_entity_ids,
      temporal_only: temporal_only && temporal_window.present?, weights: weights, fulltext_entity_ids: channels[:fulltext],
      observation_fulltext_ids: channels[:observation_fulltext]
    )
    apply_relevance_boosts(scores, entities, context_entity_ids)

    rank_scores(scores, weights).first(limit).map do |id, score|
      SearchResult.new(
        entity: entities[id],
        score: score,
        matched_fields: matched[id]
      )
    end
  end

  private

  # Highest score first. `sort_by` isn't stable, and a channel at weight 0 leaves the results only it
  # found tied at their boosts, so then ties keep the order they were first seen in (text, FULLTEXT when on,
  # entity vector, observation vector, facts' FULLTEXT when on, temporal; each in its own rank order) and
  # `first(limit)` keeps the channel's top.
  # With no weight at 0 the sort is the one search always used.
  #
  # @param scores [Hash{Integer => Float}] in first-seen order
  # @param weights [Hash{Symbol => Float}] the weights in force (AppSettings::SearchSettings#weights_in_force:
  #   a FULLTEXT channel's only while its switch is on, so a stored 0 can't switch to the tie-break while it's off)
  # @return [Array<Array(Integer, Float)>] `[entity_id, score]` pairs, best first
  def rank_scores(scores, weights)
    return scores.sort_by { |_id, score| -score } unless weights.value?(0.0)

    scores.each_with_index.sort_by { |(_id, score), index| [ -score, index ] }.map(&:first)
  end

  # The channels a query runs (all but the temporal one), each at `limit` results: the text and entity-vector
  # channels unless every entity field is off (the entity embedding is built from type, name, aliases and
  # description), the observation ones unless observations are off, the FULLTEXT ones only while their switch is
  # on, and the lexical ones (text, both FULLTEXT) only with `text`, the vector ones only with `semantic`.
  #
  # @return [Hash{Symbol => Array}] `text` and `entity_vector` results, the other channels' entity ids
  def run_channels(query, limit, settings, semantic:, text:, filter:, perspective:, scoped_ids:)
    entity_scope = filter&.entity_scope
    entity_text = filter.nil? || filter.entity_text?
    observations = filter.nil? || filter.observations?
    {
      text: text && entity_text ? text_channel(query, limit, filter) : [],
      fulltext: settings.fulltext && text ? fulltext_channel(query, limit, filter) : [],
      entity_vector: semantic && entity_text ? @vector_strategy.search(query, limit: limit, **scope_option(entity_scope)) : [],
      observation_vector: semantic && observations ? observation_channel(query, limit, perspective, filter, scoped_ids) : [],
      observation_fulltext: if settings.observation_fulltext && text && observations
                              observation_channel(query, limit, perspective, filter, scoped_ids, strategy: @observation_fulltext_strategy)
                            else
                              []
                            end
    }
  end

  def text_channel(query, limit, filter)
    return @text_strategy.search(query, limit: limit) unless filter

    @text_strategy.search(query, limit: limit, fields: filter.text_fields, scope: filter.entity_scope)
  end

  # The temporal channel only ranks candidates the other channels already
  # produced — a global top-N by in-window count would make the boost
  # arbitrary on large graphs (a text hit with one in-window observation
  # loses to hundreds of unsearched entities). Temporal-only queries keep
  # the full in-window listing: it IS the result set (see #search).
  def temporal_rerank(temporal_window, candidates, scope_entity_ids, perspective, filter)
    candidates = candidates.uniq
    candidates &= scope_entity_ids if scope_entity_ids.present?
    return [] if candidates.empty?

    @temporal_strategy.search(temporal_window, limit: nil, entity_ids: candidates, perspective: perspective, **fact_options(filter).slice(:facts))
  end

  # The FULLTEXT index covers name and aliases together, so the channel runs only when the filter leaves
  # both on (a narrower field list would let it match a field the caller turned off).
  def fulltext_channel(query, limit, filter)
    return [] unless filter.nil? || (%i[name aliases] - filter.text_fields).empty?

    @fulltext_strategy.search(query, limit: limit, **scope_option(filter&.entity_scope))
  end

  # Entity ids ranked by their closest observation (by meaning, or by the facts' FULLTEXT match), kept to
  # `scoped_ids` when given.
  def observation_channel(query, limit, perspective, filter, scoped_ids, strategy: nil)
    ids = if strategy
      strategy.search(query, limit: limit, perspective: perspective, **fact_options(filter))
    else
      @vector_strategy.search_observations(query, limit: limit, perspective: perspective, **fact_options(filter))
    end
    scoped_ids.present? ? ids & scoped_ids : ids
  end

  # Channels get `scope:` only when a filter narrows entities, so unfiltered calls are unchanged.
  def scope_option(entity_scope)
    entity_scope ? { scope: entity_scope } : {}
  end

  # The fact channels also get `facts:` when the filter has topics or kinds.
  def fact_options(filter) = filter&.channel_options || {}

  # Build initial score maps from text and vector results using weighted RRF.
  # Text scores are preserved as weights on the RRF contribution so that
  # well-differentiated text rankings survive the fusion. Each channel's contribution is then
  # multiplied by its setting (`weights`, from AppSettings.search_weights; 1.0 leaves it as it was).
  # FULLTEXT ids (empty while the channel is off) come right after the text channel, the facts' FULLTEXT ids
  # (empty while that channel is off) right after the observation-vector ones.
  def build_score_maps(text_results, vector_results, observation_entity_ids = [], temporal_entity_ids = [], temporal_only: false,
                       weights: AppSettings.search_weights, fulltext_entity_ids: [], observation_fulltext_ids: [])
    scores = Hash.new(0.0)
    entities = {}
    matched = Hash.new { |h, k| h[k] = [] }

    max_text_score = text_results.map(&:score).max || 1.0
    max_text_score = [ max_text_score, 1.0 ].max

    text_results.each_with_index do |result, rank|
      id = result.entity.id
      normalized = result.score / max_text_score
      scores[id] += (1.0 / (RRF_K + rank + 1)) * (1.0 + normalized) * weights[:text]
      entities[id] = result.entity
      matched[id] = result.matched_fields
    end

    add_fulltext_scores(fulltext_entity_ids, scores, entities, matched, weights)

    vector_results.each_with_index do |result, rank|
      id = result.entity.id
      scores[id] += (1.0 / (RRF_K + rank + 1)) * weights[:entity_vector]
      entities[id] ||= result.entity
      matched[id] |= [ "semantic" ]
    end

    # One batch lookup for every id the id-only channels may surface — no
    # per-id find_by on the observation/temporal hot paths.
    hydrated = batch_entities(observation_entity_ids + observation_fulltext_ids + temporal_entity_ids - entities.keys)

    add_observation_scores(observation_entity_ids, weights[:observation_vector], "observation_semantic", [ scores, entities, matched ], hydrated)
    add_observation_scores(observation_fulltext_ids, weights[:observation_fulltext], "observation_fulltext", [ scores, entities, matched ], hydrated)

    # The temporal channel re-weights entities already matched by other
    # channels; it only seeds candidates on its own for purely temporal
    # queries (temporal_only), never next to an unrelated text hit.
    temporal_entity_ids.each_with_index do |entity_id, rank|
      entity = entities[entity_id] || hydrated[entity_id]
      next unless entity
      next unless temporal_only || entities.key?(entity_id)

      scores[entity_id] += (1.0 / (RRF_K + rank + 1)) * weights[:temporal]
      entities[entity_id] = entity
      matched[entity_id] |= [ "temporal" ]
    end

    [ scores, entities, matched ]
  end

  # An observation channel's plain RRF term (by meaning, or the facts' FULLTEXT), times its weight, and its label.
  # `maps` is build_score_maps' `[scores, entities, matched]`; `hydrated` its batch of entities by id.
  def add_observation_scores(entity_ids, weight, label, maps, hydrated)
    scores, entities, matched = maps
    entity_ids.each_with_index do |entity_id, rank|
      entity = entities[entity_id] || hydrated[entity_id]
      next unless entity

      scores[entity_id] += (1.0 / (RRF_K + rank + 1)) * weight
      entities[entity_id] = entity
      matched[entity_id] |= [ label ]
    end
  end

  # The FULLTEXT channel's plain RRF term, times its weight. Its entities the text channel didn't load
  # are loaded in one query (none while the channel is off: no ids, no query).
  def add_fulltext_scores(entity_ids, scores, entities, matched, weights)
    loaded = batch_entities(entity_ids - entities.keys)
    entity_ids.each_with_index do |entity_id, rank|
      entity = entities[entity_id] || loaded[entity_id]
      next unless entity

      scores[entity_id] += (1.0 / (RRF_K + rank + 1)) * weights[:fulltext]
      entities[entity_id] = entity
      matched[entity_id] |= [ "fulltext" ]
    end
  end

  def batch_entities(entity_ids)
    ids = entity_ids.uniq - [ nil ]
    return {} if ids.empty?

    MemoryEntity.where(id: ids).index_by(&:id)
  end

  def apply_relevance_boosts(scores, entities, context_entity_ids)
    return if scores.empty?

    apply_name_match_boost(scores, entities)
    apply_type_priority(scores, entities)
    apply_structural_boost(scores, entities)
    apply_graduated_context_boost(scores, context_entity_ids)
  end

  def apply_name_match_boost(scores, entities)
    return if @query.blank?

    query_lower = @query.downcase

    scores.each_key do |id|
      entity = entities[id]
      next unless entity

      name_lower = entity.name.to_s.downcase

      if name_lower == query_lower
        scores[id] += SearchRelevanceBooster::EXACT_NAME_MATCH_BONUS
      elsif name_lower.start_with?(query_lower) || query_lower.start_with?(name_lower)
        scores[id] += SearchRelevanceBooster::NAME_PREFIX_MATCH_BONUS
      end
    end
  end

  def apply_type_priority(scores, entities)
    scores.each_key do |id|
      entity = entities[id]
      next unless entity

      multiplier = SearchRelevanceBooster::ENTITY_TYPE_PRIORITY[entity.entity_type] ||
                   SearchRelevanceBooster::DEFAULT_TYPE_PRIORITY
      scores[id] *= multiplier
    end
  end

  def apply_structural_boost(scores, entities)
    entity_ids = scores.keys
    return if entity_ids.empty?

    # Active edges only: an ended relation is history (relation lifecycle plan, item 4).
    from_counts = MemoryRelation.active.where(from_entity_id: entity_ids).group(:from_entity_id).count
    to_counts = MemoryRelation.active.where(to_entity_id: entity_ids).group(:to_entity_id).count

    scores.each_key do |id|
      count = (from_counts[id] || 0) + (to_counts[id] || 0)
      scores[id] += Math.log2(1 + count) * SearchRelevanceBooster::STRUCTURAL_BOOST_FACTOR if count > 0
    end
  end

  def apply_graduated_context_boost(scores, context_entity_ids)
    return if context_entity_ids.blank?

    root_id = GraphMemContext.current_project_id
    context_set = context_entity_ids.to_set

    scores.each_key do |id|
      if id == root_id
        scores[id] += SearchRelevanceBooster::CONTEXT_ROOT_BOOST
      elsif context_set.include?(id)
        scores[id] += SearchRelevanceBooster::CONTEXT_CHILD_BOOST
      end
    end
  end
end
