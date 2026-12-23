# frozen_string_literal: true

class GraphWriteTool < ApplicationTool
  MAX_OPERATIONS = GraphMutationBatch::MAX_OPERATIONS

  def self.tool_name
    "graph_write"
  end

  mcp_metadata(
    profiles: %i[default maintenance],
    read_only_hint: false,
    destructive_hint: false,
    idempotent_hint: false,
    open_world_hint: false
  )

  title "Write Graph Data"

  # Built from the closed list, so the schema and the code can't drift (docs/plans/done/knowledge-consolidation-plan.md, answer 32).
  TOPICS_DESCRIPTION = "create_observation only. Up to #{KnowledgeConsolidation::MAX_ASPECTS} aspects and #{KnowledgeConsolidation::MAX_THEMES} themes. " \
    "Aspects: #{TopicLabelSeed::ASPECTS.join(', ')}. Any other name is a theme: prefer one `get_context` lists; `search` with " \
    "`list_topics: true` finds others. Near forms are stored as the existing label (`topics_mapped`); dropped ones are listed in " \
    "`topics_dropped`, and the fact is written anyway."
  FIXES_DESCRIPTION = "create_observation only. Up to #{FactResolutions::AgentLink::MAX_FIXES} ids of the facts this one resolves, when it " \
    "reports the fix of a stored issue: the same project's or global ones, still active. They then read as fixed by it; a wrong id refuses " \
    "the whole call."

  description "Persist a durable lesson. Call when the user corrects you or states a preference, when you learn " \
    "where something lives, or when a fix or procedure is verified. Write each observation as one general, " \
    "imperative rule with scope and reason (\"In <project>, when <situation>, do <action> because <reason>\"), " \
    "not a log of what happened; set `source`, and `valid_until` for time-bound facts. To correct a stored rule, " \
    "use `graph_edit` update_observation with `supersede: true` instead of appending. " \
    "Atomically create entities, observations, and relations (max #{MAX_OPERATIONS} logical operations). " \
    "Pass primary `operations` items with type create_entity, create_observation, or create_relation; the existing " \
    "`entities`, `observations`, and `relations` arrays are also accepted. Single writes use one operation. " \
    "A possible entity duplicate prevents every write and returns candidate details. " \
    "Do not use to update existing data; use `graph_edit` instead. " \
    "Do not use to delete or merge data; use `graph_delete` instead."

  arguments do
    optional(:operations).array(:hash).description("Type-discriminated create operations.")
    optional(:entities).array(:hash).description("Compatibility array of entities to create.")
    optional(:observations).array(:hash).description("Compatibility array of observations to create.")
    optional(:relations).array(:hash).description("Compatibility array of relations to create.")
    optional(:on_duplicate).filled(:string).description(
      "reject (default): a possible duplicate prevents every write. skip: duplicates, and operations naming a skipped similar entity, are listed under `skipped` and the rest is written."
    )
  end

  # Publishes soft type vocabularies without rejecting custom values.
  #
  # @return [Hash] JSON Schema for canonical and compatibility inputs
  def self.input_schema_to_json
    schema = super.deep_dup
    operation_properties = {
      type: {
        type: "string",
        examples: GraphWriteService::TYPES,
        description: "Operation discriminator."
      },
      name: { type: "string" },
      entity_type: { type: "string", examples: GraphVocabulary::ENTITY_TYPES },
      entity_id: { oneOf: [ { type: "integer" }, { type: "string" } ] },
      aliases: { type: "array", items: { type: "string" }, description: "create_entity only. No \"|\" inside an alias." },
      text_content: { type: "string" },
      from_entity_id: { oneOf: [ { type: "integer" }, { type: "string" } ] },
      to_entity_id: { oneOf: [ { type: "integer" }, { type: "string" } ] },
      relation_type: { type: "string", examples: GraphVocabulary::RELATION_TYPES },
      source: { type: "string", description: "Who/what this came from, e.g. \"claude-code/opus: release task\"." },
      confidence: { type: "number", minimum: 0, maximum: 1 },
      valid_from: { type: "string", format: "date-time", description: "When a fact or a relation started to hold." },
      valid_until: { type: "string", format: "date-time", description: "Set for a time-bound fact or relation; must be ≥ valid_from." },
      tags: { type: "array", items: { type: "string" } },
      perspective: { type: "string", enum: MemoryObservation::PERSPECTIVES },
      topics: { type: "array", items: { type: "string" }, description: TOPICS_DESCRIPTION },
      fixes: { type: "array", items: { type: "integer" }, description: FIXES_DESCRIPTION },
      weight: { type: "number", minimum: 0, description: "create_relation only." },
      properties: { type: "object", description: "create_relation only." }
    }
    schema[:properties][:operations][:items] = {
      type: "object",
      properties: operation_properties,
      required: [ "type" ],
      additionalProperties: true
    }
    schema[:properties][:entities][:items] = {
      type: "object",
      properties: {
        name: { type: "string" },
        entity_type: { type: "string", examples: GraphVocabulary::ENTITY_TYPES }
      },
      additionalProperties: true
    }
    schema[:properties][:observations][:items] = {
      type: "object",
      additionalProperties: true,
      properties: {
        entity_id: operation_properties[:entity_id],
        text_content: operation_properties[:text_content]
      }.merge(operation_properties.slice(:source, :confidence, :valid_from, :valid_until, :tags, :perspective, :topics, :fixes))
    }
    schema[:properties][:relations][:items] = {
      type: "object",
      properties: {
        from_entity_id: operation_properties[:from_entity_id],
        to_entity_id: operation_properties[:to_entity_id],
        relation_type: operation_properties[:relation_type]
      }.merge(operation_properties.slice(:valid_from, :valid_until)),
      additionalProperties: true
    }
    schema
  end

  def call(operations: [], entities: [], observations: [], relations: [], on_duplicate: "reject")
    bucket_operations = GraphWriteService.operations_from_buckets(
      entities: entities,
      observations: observations,
      relations: relations
    )
    GraphWriteService.call(
      operations: Array(operations) + bucket_operations,
      logger: logger,
      project_id: graph_mem_context.current_project_id,
      on_duplicate: on_duplicate
    )
  rescue *ToolError::TIMEOUT_CLASSES
    raise
  rescue McpGraphMemErrors::Error, GraphMem::InvalidArgumentsError
    raise
  rescue StandardError => e
    logger.error "GraphWriteTool unexpected error: #{e.class}: #{e.message}"
    raise McpGraphMemErrors::InternalServerError, "An unexpected error occurred."
  end
end
