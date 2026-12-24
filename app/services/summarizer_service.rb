# frozen_string_literal: true

# Query-scoped summarization: deterministic evidence plus optional LLM synthesis.
class SummarizerService
  DEFAULT_MAX_RESULTS = 10
  DEFAULT_MAX_OBSERVATIONS = 20
  DEFAULT_OBSERVATIONS_PER_ENTITY = 3
  DEFAULT_MAX_DEPTH = 0
  DEFAULT_STYLE = "concise"
  SCOPES = %w[context global].freeze
  CONTEXT_SEARCH_OVERSAMPLE = 5
  # The LLM prompt's instructions after "Write a <style>" (build_llm_prompt).
  PROMPT_INSTRUCTIONS = [
    " summary using only the observations below.",
    "Use this structure:",
    "1. One short overview paragraph.",
    "2. Bullet points grouped by entity when helpful.",
    "3. End with a Sources line listing observation_id values you used.",
    "",
    "Rules:",
    "- Do not invent facts, acronym expansions, or entities.",
    "- Mention uncertainty only when an observation is marked [possible contradiction].",
    "- Do not ask follow-up questions.",
    ""
  ].join("\n").freeze

  class << self
    def call(**kwargs)
      new(**kwargs).call
    end
  end

  def initialize(query:, entity_id: nil, max_results: DEFAULT_MAX_RESULTS,
                 max_observations: DEFAULT_MAX_OBSERVATIONS,
                 observations_per_entity: nil, max_depth: DEFAULT_MAX_DEPTH,
                 include_sources: true, style: DEFAULT_STYLE, scope: nil,
                 context_entity_ids: nil, context_scope: nil,
                 temporal_window: nil, max_tokens: nil)
    @query = query.to_s.strip
    @entity_id = entity_id
    @max_results = normalize_positive(max_results, DEFAULT_MAX_RESULTS, max: 50)
    @max_observations = normalize_positive(max_observations, DEFAULT_MAX_OBSERVATIONS, max: 100)
    @observations_per_entity = normalize_per_entity_cap(
      observations_per_entity,
      SummarizationConfig.resolved_config[:observations_per_entity]
    )
    @max_depth = normalize_depth(max_depth)
    @include_sources = include_sources != false
    @style = style.presence || DEFAULT_STYLE
    @context_entity_ids = Array(context_entity_ids).compact
    @context_scope = context_scope
    @allowed_entity_ids = entity_scope? ? nil : @context_entity_ids.presence
    @scope = normalize_scope(scope)
    @extraction = TemporalQueryParser.apply(@query, temporal_window: temporal_window)
    @temporal_window = @extraction.window
    @effective_query = @extraction.effective_query
    @max_tokens = max_tokens
    @candidate_entity_count = 0
    @excluded_out_of_scope_count = 0
    @logger = Rails.logger
  end

  def call
    raise ArgumentError, "query is required" if @query.blank?

    entities, entity_scores = fetch_entities
  rescue ActiveRecord::RecordNotFound
    raise
  else
    evidence = build_evidence(entities, entity_scores)
    evidence, kept_payloads, budget_fit = budget_evidence(evidence)
    response = build_deterministic_response(entities, evidence, observations_payload: kept_payloads, budget_fit: budget_fit)
    enforce_token_budget!(attempt_llm_synthesis(response, evidence), budget_fit, evidence)
  end

  private

  def entity_scope?
    @entity_id.present?
  end

  def normalize_scope(scope)
    value = scope.to_s.strip.downcase.presence
    if value.blank?
      return @allowed_entity_ids.present? ? "context" : "global"
    end

    raise ArgumentError, "scope must be context or global" unless SCOPES.include?(value)
    raise ArgumentError, "scope context requires an active project context" if value == "context" && @allowed_entity_ids.blank?

    value
  end

  # Returns unique entities with the corresponding scores
  def fetch_entities
    if entity_scope?
      entity = MemoryEntity.find(@entity_id)
      @candidate_entity_count = 1
      return [ [ entity ], { entity.id => 1.0 } ]
    end

    search_limit = @scope == "context" ? @max_results * CONTEXT_SEARCH_OVERSAMPLE : @max_results
    results = HybridSearchStrategy.new.search(
      @effective_query,
      limit: search_limit,
      semantic: true,
      context_entity_ids: @context_entity_ids.presence,
      scope_entity_ids: (@scope == "context" ? @allowed_entity_ids : nil),
      temporal_window: @temporal_window,
      temporal_only: @extraction.temporal_only?
    )

    # A windowed query whose residual terms match nothing falls back to a
    # pure temporal listing instead of producing an empty summary.
    if results.empty? && @temporal_window.present? && !@extraction.temporal_only?
      @temporal_fallback = true
      results = HybridSearchStrategy.new.search(
        "",
        limit: search_limit,
        semantic: true,
        context_entity_ids: @context_entity_ids.presence,
        scope_entity_ids: (@scope == "context" ? @allowed_entity_ids : nil),
        temporal_window: @temporal_window,
        temporal_only: true
      )
    end

    @candidate_entity_count = results.size
    results = apply_scope_filter(results)

    entity_scores = results.to_h { |result| [ result.entity.id, result.score.to_f ] }
    entities = results.map(&:entity)

    if @max_depth.positive? && entities.any?
      entities, entity_scores = expand_entities(entities, entity_scores)
    end

    [ entities.uniq, entity_scores ]
  end

  def apply_scope_filter(results)
    return results.first(@max_results) unless @scope == "context" && @allowed_entity_ids.present?

    allowed = @allowed_entity_ids.to_set
    in_scope, out_of_scope = results.partition { |result| allowed.include?(result.entity.id) }
    @excluded_out_of_scope_count = out_of_scope.size
    in_scope.first(@max_results)
  end

  # Expand entities by traversing the graph, collecting the overall scores
  def expand_entities(entities, entity_scores)
    expanded_ids = entities.map(&:id).to_set
    traversal = GraphTraversalService.new

    entities.first(@max_results).each do |entity|
      result = traversal.expand(
        start_entity_id: entity.id,
        max_depth: @max_depth,
        max_entities: @max_results
      )
      next unless result

      result.entity_ids.each do |entity_id|
        next if expanded_ids.include?(entity_id)
        next if @scope == "context" && @allowed_entity_ids.present? && !@allowed_entity_ids.include?(entity_id)

        expanded_ids << entity_id
        entity_scores[entity_id] ||= entity_scores[entity.id].to_f * 0.8
      end
    end

    expanded_entities = MemoryEntity.where(id: expanded_ids.to_a).to_a
    [ expanded_entities, entity_scores ]
  end

  # Build evidence from observations, ranked by query relevance, entity relevance, and quality
  def build_evidence(entities, entity_scores)
    ranker = ObservationRelevanceRanker.new(@effective_query)
    observations = entities.flat_map do |entity|
      pool = entity.active_memory_observations
      pool = pool.select { |observation| @temporal_window.covers?(observation) } if @temporal_window
      pool.map do |observation|
        {
          observation: observation,
          entity: entity,
          entity_relevance: entity_scores[entity.id].to_f
        }
      end
    end

    query_scores = ranker.score_batch(observations.map { |entry| entry[:observation] })
    observations.each_with_index do |entry, index|
      entry[:query_relevance] = query_scores[index].to_f.round(4)
    end

    ranked = observations.sort_by do |entry|
      observation = entry[:observation]
      [
        -entry[:query_relevance],
        -entry[:entity_relevance],
        -observation.trust_score.to_f,
        -(observation.confidence || 0.0),
        *ObservationRecency.order_key(observation)
      ]
    end

    selected = select_diverse_evidence(ranked)
    mark_contradictions(selected)
    selected
  end

  def mark_contradictions(selected)
    return unless EmbeddingService.vector_enabled?

    ids = selected.map { |entry| entry[:observation].id }
    vectors = MemoryObservation.with_embedding.where(id: ids).pluck(:id, :embedding).to_h { |id, blob| [ id, blob.to_s.unpack("e*") ] }
    selected.each do |entry|
      entry[:has_contradiction] = contradiction_partner_ids(entry[:observation], ids, vectors[entry[:observation].id]).any?
    end
  end

  # The anchor's stamp, not its vector column: an unembedded row holds the zero-vector placeholder,
  # whose distances are NaN (never "near"), so it is not compared at all.
  #
  # @param observation [MemoryObservation]
  # @param candidate_ids [Array<Integer>]
  # @param vector [Array<Float>, nil] the observation's stored vector (nil: not embedded)
  # @return [Array<Integer>] the partners with the opposite polarity
  def contradiction_partner_ids(observation, candidate_ids, vector)
    return [] unless observation.embedded_at.present? && vector

    contradiction_partners(observation, candidate_ids, vector).filter_map do |partner|
      next unless polarity_conflict?(observation.content, partner.content)

      partner.id
    end
  end

  # Up to 5 active, embedded candidates within the contradiction distance, in no particular order
  # (exact, VectorQuery.within; since 1.98.0 the vector is a binary literal, not a subquery per row).
  def contradiction_partners(observation, candidate_ids, vector)
    relation = MemoryObservation.active.where(id: candidate_ids).where.not(id: observation.id).with_embedding.select(:id, :content)
    VectorQuery.within(relation, vector, max_distance: ContradictionDetector::DEFAULT_MAX_DISTANCE).limit(5).to_a
  end

  def polarity_conflict?(text1, text2)
    neg1 = negative?(text1)
    neg2 = negative?(text2)
    neg1 != neg2
  end

  def negative?(text)
    return false if text.blank?

    words = text.downcase.scan(/\b[\w']+\b/)
    ContradictionDetector::NEGATIVE_MARKERS.any? { |marker| words.include?(marker) }
  end

  # Build deterministic response from evidence regarding each entity
  def build_deterministic_response(entities, evidence, observations_payload: nil, budget_fit: nil)
    observations_payload ||= evidence.map { |entry| observation_payload(entry) }

    response = {
      query: @query,
      summary: build_deterministic_summary(evidence),
      generation_mode: "deterministic",
      generated_by: "deterministic",
      fallback_reason: nil,
      scope: @scope,
      entity_count: entities.map(&:id).uniq.size,
      observation_count: observations_payload.size,
      observations: observations_payload,
      sources: build_sources(evidence),
      retrieval: build_retrieval_diagnostics(entities, evidence)
    }
    record_token_budget!(response, budget_fit)
    response
  end

  def observation_payload(entry)
    payload = MemoryObservationSerializer.call(
      entry[:observation],
      id_key: :id,
      content_key: :content,
      include_entity_id: true
    )
    payload[:entity_name] = entry[:entity].name
    payload[:entity_relevance] = entry[:entity_relevance].round(4)
    payload[:query_relevance] = entry[:query_relevance]
    payload[:has_contradiction] = entry[:has_contradiction] == true
    payload
  end

  def build_deterministic_summary(evidence)
    return empty_scope_message if evidence.empty?

    grouped = evidence.group_by { |entry| entry[:entity] }
    sections = grouped.map do |entity, entries|
      facts = entries.map do |entry|
        observation = entry[:observation]
        suffix = entry[:has_contradiction] ? " [possible contradiction]" : ""
        "  - [observation_id=#{observation.id}] #{observation.content}#{suffix}"
      end

      "#{entity.name}:\n#{facts.join("\n")}"
    end

    sections.join("\n\n")
  end

  def empty_scope_message
    if @scope == "context"
      "No active evidence found for \"#{@query}\" within the active project scope."
    else
      "No active evidence found for \"#{@query}\"."
    end
  end

  def build_sources(evidence)
    return [] unless @include_sources

    evidence.map do |entry|
      {
        entity_id: entry[:entity].id,
        observation_id: entry[:observation].id
      }
    end
  end

  def build_retrieval_diagnostics(entities, evidence)
    {
      scope: @scope,
      context_entity_count: @allowed_entity_ids&.size,
      scope_truncated: @context_scope&.truncated == true,
      scope_max_entities: @context_scope&.max_entities,
      candidate_entity_count: @candidate_entity_count,
      selected_entity_count: entities.map(&:id).uniq.size,
      excluded_out_of_scope_count: @excluded_out_of_scope_count,
      selected_observation_count: evidence.size
    }.merge(@temporal_window.present? ? { temporal: @extraction.diagnostic.merge(fallback: (@temporal_fallback ? "temporal_only" : nil)).compact } : {})
  end

  # Applies the optional token budget to the evidence BEFORE the summary,
  # sources and the LLM prompt are built — nothing downstream ever sees a fact
  # the budget dropped.
  def budget_evidence(evidence)
    return [ evidence, nil, nil ] if @max_tokens.blank?

    # The response envelope (everything except the observations themselves)
    # is counted once so the packed payload stays under budget end-to-end.
    envelope = {
      query: @query, summary: "", generation_mode: "", generated_by: "",
      fallback_reason: nil, scope: @scope, entity_count: 0, observation_count: 0,
      observations: [], sources: [], retrieval: {}
    }
    payloads = evidence.map { |entry| observation_payload(entry) }
    fit = TokenBudget.fit_with_envelope(payloads, envelope: envelope, max_tokens: @max_tokens)
    kept_ids = fit.items.map { |payload| payload[:id] }.to_set

    kept_evidence = evidence.select { |entry| kept_ids.include?(entry[:observation].id) }
    [ kept_evidence, fit.items, fit ]
  end

  def record_token_budget!(response, budget_fit)
    return if budget_fit.nil?

    response[:retrieval][:token_budget] = TokenBudget.diagnostics(
      max_tokens: @max_tokens, estimated_tokens: budget_fit.estimated_tokens,
      truncated: budget_fit.truncated,
      envelope_tokens: budget_fit.envelope_tokens,
      items_before: budget_fit.items_before, items_after: budget_fit.items_after
    )
  end

  # Re-fits observations against the FINAL response — the summary text,
  # sources and diagnostics only exist after generation (deterministic
  # summaries repeat the evidence; LLM text is arbitrary length). Extra
  # items are dropped whole; for deterministic summaries the text and
  # sources are rebuilt from the surviving evidence so dropped facts can't
  # leak through the summary and the payload honours max_tokens. An LLM
  # summary can't be re-derived — any overflow there is reported via
  # truncated instead of silently editing the generated text.
  def enforce_token_budget!(response, budget_fit, evidence)
    return response if budget_fit.nil?

    all_obs = response[:observations]
    reserve = TokenBudget.wrapper_reserve(context_active: @context_entity_ids.present?)
    deterministic = response[:generation_mode] == "deterministic"

    # Rebuilds the FINAL response for a kept prefix of `count` observations —
    # sources always track the kept evidence; the deterministic summary is
    # re-derived so dropped facts can't leak through it (an LLM summary can't
    # be re-derived and stays as generated). The diagnostics seed inside the
    # estimate copy is padded to worst-case width like the other services.
    rebuild = lambda do |count|
      kept = all_obs.first(count)
      kept_ids = kept.map { |payload| payload[:id] }.to_set
      kept_evidence = evidence.select { |entry| kept_ids.include?(entry[:observation].id) }
      rebuilt = response.merge(observations: kept, observation_count: count,
                               sources: build_sources(kept_evidence))
      rebuilt[:retrieval] = response[:retrieval].merge(
        token_budget: TokenBudget.diagnostics_placeholder(max_tokens: @max_tokens)
      )
      rebuilt[:summary] = build_deterministic_summary(kept_evidence) if deterministic
      rebuilt
    end

    # The fully-rebuilt response grows monotonically in the kept prefix —
    # each added observation grows the payload, the sources, and a
    # deterministic summary — so binary search finds the largest prefix that
    # still fits. A greedy shrink-only pass under-packs: after a drop the
    # summary shrinks too, leaving budget unused (e.g. keeping 0 where a
    # rebuilt 1-observation response would fit).
    lo, hi = 0, all_obs.size
    while lo < hi
      mid = (lo + hi + 1) / 2
      if TokenBudget.estimate(rebuild.call(mid).merge(reserve)) <= @max_tokens
        lo = mid
      else
        hi = mid - 1
      end
    end

    response.merge!(rebuild.call(lo))
    dropped = lo < all_obs.size
    envelope = response.merge(observations: []).merge(reserve)
    response[:retrieval][:token_budget].merge!(
      estimated_tokens: TokenBudget.estimate(response[:observations]),
      envelope_tokens: TokenBudget.estimate(envelope),
      truncated: (dropped || budget_fit.truncated),
      items_before: budget_fit.items_before,
      items_after: lo
    )
    response
  end

  def attempt_llm_synthesis(response, evidence)
    unless Llm::Router.usable?(:summary)
      response[:fallback_reason] = fallback_reason_for_disabled
      return response
    end

    prompt = build_llm_prompt(evidence)
    result = Llm::Router.generate(:summary, prompt, style: @style)

    if result[:ok]
      response[:summary] = result[:text]
      response[:generation_mode] = "llm"
      # The model that answered when a cloud provider did (PR5), else the configured summary model.
      response[:generated_by] = result[:model] || SummarizationConfig.resolved_config[:model]
      response[:fallback_reason] = nil
      response[:citation_check] = citation_check_for(result[:text], evidence)
      return response
    end

    response[:fallback_reason] = result[:error] || "provider_unavailable"
    response
  end

  def citation_check_for(text, evidence)
    valid_ids = evidence.map { |entry| entry[:observation].id }.to_set
    # Accepts observation_id=12, observation_ids=12,13 and list forms like
    # [observation_id=12, 13]. A comma-continued number only counts when
    # ANOTHER list element follows (`,\s*\d`), the list closes (`]`/`)`),
    # or the line ends — a `.` or a word after the number means prose
    # ("observation_id=7, 2026." / "7, 2026, and later" credit only 7).
    cited_ids = text.to_s.scan(/observation_ids?\s*=\s*(\d+(?:\s*,\s*\d+(?=\s*,\s*\d|\s*[)\]]|\s*$))*)/i)
                    .flatten
                    .flat_map { |list| list.split(",") }
                    .map { |num| num.strip.to_i }.uniq
    unknown_ids = cited_ids - valid_ids.to_a
    {
      cited_ids: cited_ids,
      unknown_ids: unknown_ids,
      uncited_evidence_ids: (valid_ids.to_a - cited_ids),
      possible_hallucination: unknown_ids.any?
    }
  end

  def fallback_reason_for_disabled
    config = SummarizationConfig.resolved_config
    return "disabled" unless config[:llm_enabled]
    return "unconfigured" if config[:url].blank? || config[:model].blank?
    return "unconfigured" unless SummarizationConfig.valid_provider?(config[:provider])

    "provider_unavailable"
  end

  # The caller's query and style, entity names and observation text are `data` segments
  # (Llm::Prompt); the instructions, the normalized scope, ids and labels are `trusted`. Scoped to
  # the evidence's projects (only a cloud provider resolves it).
  #
  # @return [Llm::Prompt]
  def build_llm_prompt(evidence)
    prompt = Llm::Prompt.new.trusted("Query: ").data(@query).trusted("\nStyle: ").data(@style)
                            .trusted("\nScope: #{@scope}\n\nWrite a ").data(@style).trusted(PROMPT_INSTRUCTIONS)
    if evidence.empty?
      prompt.trusted("\nNo observations were retrieved. Reply that no active evidence was found for this query.")
    else
      evidence.each do |entry|
        observation = entry[:observation]
        entity = entry[:entity]
        contradiction = entry[:has_contradiction] ? " [possible contradiction]" : ""
        prompt.trusted("\n- [observation_id=#{observation.id}, entity_id=#{entity.id}, entity=").data(entity.name)
              .trusted("]#{contradiction} ").data(observation.content)
      end
    end

    prompt.scoped(Llm::Scope.for_entities(evidence.map { |entry| entry[:entity] }))
  end

  def select_diverse_evidence(ranked)
    selected = []
    counts = Hash.new(0)

    ranked.each do |entry|
      break if selected.size >= @max_observations

      entity_id = entry[:entity].id
      next if @observations_per_entity.positive? && counts[entity_id] >= @observations_per_entity

      selected << entry
      counts[entity_id] += 1
    end

    selected
  end

  def normalize_positive(value, default, max:)
    parsed = value.to_i
    return default if parsed <= 0

    [ parsed, max ].min
  end

  def normalize_per_entity_cap(value, default, max: 100)
    return default if value.nil? || value.to_s.strip == ""

    parsed = value.to_i
    return default if parsed.negative?

    [ parsed, max ].min
  end

  def normalize_depth(value)
    parsed = value.to_i
    return 0 if parsed.negative?

    [ parsed, GraphTraversalService::MAX_DEPTH ].min
  end
end
