# frozen_string_literal: true

# Synthetic fixtures for the knowledge consolidation specs (Dream State R4-1a): a FakeProvider that answers each
# id of a fact or entity prompt by a rule, and the switches the pass reads.
#
#   provider = kc_provider { |id, text| { aspects: %w[testing], themes: %w[factories], kind: "rule" } if text.include?("factor") }
#   with_llm_provider(provider) { KnowledgeConsolidation::Pass.new.call }
module KnowledgeConsolidationHelpers
  # @param cloud [Boolean] act as a cloud provider (the gate and the anonymizer apply)
  # @yieldparam id [Integer] a fact's or an entity's id, as the prompt lists it
  # @yieldparam text [String] its line after the id (a fact's text, an entity's JSON)
  # @yieldreturn [Hash, nil] its entry; nil leaves it out of the answer
  # @return [FakeProvider]
  def kc_provider(cloud: false, &rule)
    FakeProvider.new(cloud: cloud) do |prompt, **|
      { ok: true, text: kc_answer(prompt.to_s, &rule).to_json, error: nil, latency_ms: 1.0 }
    end
  end

  # @param prompt [String]
  # @return [Hash{String => Hash}] the answer object
  def kc_answer(prompt)
    prompt.scan(/^\[(\d+)\] (.*)$/).each_with_object({}) do |(id, text), answer|
      entry = yield(id.to_i, text)
      answer[id] = entry if entry
    end
  end

  # Turns the pass on (and the other switches given) for the example.
  #
  # @param local_llm [Boolean]
  # @param projects [String]
  def kc_enable!(local_llm: true, projects: "")
    AppSettings.knowledge_consolidation_enabled = true
    AppSettings.knowledge_consolidation_local_llm = local_llm
    AppSettings.knowledge_consolidation_projects = projects
  end

  # Both of a pass's chains, with a stub host bridge as the cloud provider; Ollama is `with_llm_provider`'s.
  #
  # @param chain [String] llm_chain_consolidation
  # @param judge [String] llm_chain_judge
  # @yieldparam request [BridgeStub::Request] see BridgeStub.start; none: every call fails, so the chain moves on
  # @return [BridgeStub]
  def kc_bridge!(chain: "agent_cli,ollama", judge: chain, &handler)
    AppSettings.llm_chain_consolidation = chain
    AppSettings.llm_chain_judge = judge
    AppSettings.llm_agent_cli_profile = "claude"
    AppSettings.llm_agent_cli_model = "zq7-model"
    start_bridge_stub(&handler || ->(_request) { [ 500, {} ] })
  end

  # @param target [MemoryObservation, MemoryEntity]
  # @return [Array<String>] the labels it carries itself, sorted
  def kc_labels(target)
    column = target.is_a?(MemoryEntity) ? :memory_entity_id : :memory_observation_id
    TopicAssignment.where(column => target.id).includes(:topic_label).map { |row| row.topic_label.label }.sort
  end

  # @param target [MemoryObservation, MemoryEntity]
  # @param label [String]
  # @param source [String]
  # @return [TopicAssignment]
  def kc_assign!(target, label, source:)
    row = TopicLabel.find_by(key: TopicLabel.key_for(label)) ||
          TopicLabel.create!(label: label, label_group: "theme", status: "counting", source: source == "pass" ? "learned" : source)
    column = target.is_a?(MemoryEntity) ? :memory_entity : :memory_observation
    TopicAssignment.create!(topic_label: row, column => target, source: source)
  end

  # The state row a pass leaves on a fact it classified.
  #
  # @param fact [MemoryObservation]
  # @param kind [String, nil]
  # @return [ConsolidationFact]
  def kc_kind!(fact, kind)
    ConsolidationFact.find_or_initialize_by(memory_observation_id: fact.id)
                     .tap { |state| state.update!(kind: kind, content_sha: KnowledgeConsolidation.sha(fact.content), classified_at: Time.current) }
  end

  # @param angle [Float] radians
  # @return [Array<Float>] a unit vector in the first plane: two vectors' cosine distance is 1 - cos(their angle)
  def kc_vector(angle)
    Array.new(EmbeddingHelper::DEFAULT_TEST_DIMS, 0.0).tap do |vector|
      vector[0] = Math.cos(angle)
      vector[1] = Math.sin(angle)
    end
  end

  # @param distance [Float] a cosine distance from kc_vector(0)
  # @return [Float] the angle that gives it
  def kc_angle(distance) = Math.acos(1.0 - distance)

  # Embeds a fact at a cosine distance from the ones placed at 0 (`:with_test_embeddings` specs).
  #
  # @param fact [MemoryObservation]
  # @param distance [Float]
  # @return [MemoryObservation]
  def kc_place!(fact, distance)
    fact.reload.tap { |row| EmbeddingService.instance.send(:store_vector, row, kc_vector(kc_angle(distance))) }.reload
  end
end

RSpec::Matchers.define_negated_matcher :exclude, :include unless RSpec::Matchers.method_defined?(:exclude)

RSpec.configure do |config|
  config.include KnowledgeConsolidationHelpers
end
