# frozen_string_literal: true

require "digest"

# Knowledge consolidation (Dream State R4, docs/plans/done/knowledge-consolidation-plan.md): at idle time an LLM gives
# each fact of a project a kind and topic labels (aspects and themes), and each member entity its aspects, from
# one shared vocabulary (TopicLabel). Nothing moves: labels are TopicAssignment rows beside the graph. The pass is
# KnowledgeConsolidationJob, one undoable `dream.consolidation` change set per pass; it ships off
# (knowledge_consolidation_enabled). This module holds the constants R4-0 set and the rules every part reads.
#
#   KnowledgeConsolidation.enabled?                      # => false until Settings › Feature flags turns it on
#   KnowledgeConsolidation.labelled?(root)               # => true when the project's batches can reach a cloud entry
#   KnowledgeConsolidation.relabel!(entity)              # => { facts: 12, entities: 1 } state rows deleted
module KnowledgeConsolidation
  # The kinds (item 2), as stored.
  KINDS = %w[rule how_it_works decision location fix issue work_log].freeze
  # Facts or entities per first-time batch, and per batch of those with an attempt behind them (answer 45).
  BATCH_SIZE = 20
  RETRY_BATCH = 5
  # Attempts before a fact or an entity is stamped with no labels and no kind.
  MAX_ATTEMPTS = 3
  MAX_ASPECTS = 2
  MAX_THEMES = 3
  NEW_THEMES_PER_BATCH = 2
  # Vocabulary labels in a prompt, the seeds first; and the project's own themes listed, biggest first.
  VOCABULARY_IN_PROMPT = 80
  PROJECT_THEMES = 40
  HINT_NEIGHBOURS = 5
  # LLM calls per pass, and batches in a row with no usable answer before a pass stops.
  CALLS_PER_RUN = 60
  EMPTY_BATCHES = 3
  REPORT_TYPE = "knowledge_consolidation_run"
  CHANGE_SET_KIND = "dream.consolidation"
  # What .ask answers when nothing was sent: the anonymizer refused the prompt's text, or anything else did.
  ANONYMIZER_REFUSED = :anonymizer_refused
  REFUSALS = [ ANONYMIZER_REFUSED, :refused ].freeze
  # Fact sources a scan rewrites by entity: never labelled, they read their entity's labels.
  SCAN_PREFIX = "project_scan"

  module_function

  # @return [Boolean] knowledge_consolidation_enabled, read uncached
  def enabled? = AppSettings.knowledge_consolidation_enabled?

  # @param source [String, nil] a fact's source
  # @return [Boolean] a project scan's fact, or the Rails code map's
  def scan_source?(source) = source.to_s.start_with?(SCAN_PREFIX) || source.to_s == RailsCodeMap::SOURCE

  # @param text [String, nil]
  # @return [String] the SHA-256 hex digest a state row stores
  def sha(text) = Digest::SHA256.hexdigest(text.to_s)

  # @param name [String, nil]
  # @param type [String, nil]
  # @param description [String, nil]
  # @return [String] an entity's digest: its name, type and description
  def entity_sha(name, type, description) = sha([ name, type, description ].map(&:to_s).join("\n"))

  # @return [Array<MemoryEntity>] the Project roots a pass may visit, by id: every one, or those named by
  #   knowledge_consolidation_projects (comma-separated, case-insensitive)
  def project_roots
    roots = MemoryEntity.where(entity_type: NodeOperationsStrategy::PROJECT_ENTITY_TYPE, project_id: nil).order(:id).to_a
    names = AppSettings.knowledge_consolidation_project_names
    names.empty? ? roots : roots.select { |root| names.include?(root.name.to_s.strip.downcase) }
  end

  # @param root [MemoryEntity] a Project root
  # @return [Boolean] its prompts may go to the cloud: it allows the cloud and the task's chain names a cloud
  #   provider (the cloud rule for labels, item 4)
  def cloud_capable?(root)
    Llm::Router.cloud_chain?(:consolidation) && Llm::CloudGate.allowed?(Llm::Scope.for_entities([ root ]))
  end

  # @param root [MemoryEntity] a Project root
  # @return [Boolean] the pass labels it: cloud-capable, or knowledge_consolidation_local_llm is on (item 2)
  def labelled?(root) = cloud_capable?(root) || AppSettings.knowledge_consolidation_local_llm?

  # @return [Boolean] a pass's calls run their chains without the local entries (R4-3d, answer 51): a local model's
  #   answers were wrong too often to store. knowledge_consolidation_local_llm lets them in
  def cloud_only? = !AppSettings.knowledge_consolidation_local_llm?

  # One `:consolidation` LLM call of a pass (Labeller, Aliases, Summarizer). Never inside a transaction.
  #
  # @param num_predict [Integer] the answer's tokens at most
  # @param cloud_only [Boolean] leave out the chain's local entries (Aliases always does)
  # @yieldreturn [Llm::Prompt] scoped to the project's entities in it
  # @return [String, Symbol] the answer's text; one of REFUSALS when nothing was sent (the anonymizer, or the cloud
  #   gate or the budget); :failed when no provider answered
  def ask(num_predict:, cloud_only: cloud_only?)
    options = { num_predict: num_predict, format: "json", timeout: AppSettings.knowledge_consolidation_timeout_seconds }
    result = Llm::Router.generate(:consolidation, yield, style: "concise", options: options, cloud_only: cloud_only)
    if result.is_a?(Hash) && Llm::CloudCall.refusal?(result)
      return result[:error] == ANONYMIZER_REFUSED.to_s ? ANONYMIZER_REFUSED : :refused
    end

    result.is_a?(Hash) && result[:ok] ? result[:text].to_s : :failed
  rescue StandardError => e
    Rails.logger.warn("[KnowledgeConsolidation] #{e.class}: #{e.message}")
    :failed
  end

  # Relabel (item 8): deletes the state rows of an entity and its facts, or of a whole project for a Project
  # root, so the next pass asks again. No assignment or link is deleted.
  #
  # @param entity [MemoryEntity]
  # @return [Hash{Symbol => Integer}] `facts:` and `entities:` state rows deleted
  def relabel!(entity)
    ids = entity.project_root? ? [ entity.id, *MemoryEntity.where(project_id: entity.id).pluck(:id) ] : [ entity.id ]
    facts = ConsolidationFact.where(memory_observation_id: MemoryObservation.where(memory_entity_id: ids).select(:id)).delete_all
    { facts: facts, entities: ConsolidationEntity.where(memory_entity_id: ids).delete_all }
  end
end
