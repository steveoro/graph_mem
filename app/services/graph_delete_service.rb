# frozen_string_literal: true

class GraphDeleteService
  TYPES = %w[delete_entity delete_observation delete_relation end_relation merge_entities].freeze
  PART_OF_END_NEXT_MOVE = "A part_of is never ended: to move the entity, `graph_delete` delete_relation its part_of, then " \
                          "`graph_write` create_relation part_of to the new parent; for a library a project no longer uses, " \
                          "apply its relation_review row (maintenance profile).".freeze

  # Atomically applies a batch of delete, obsolete, and merge operations.
  #
  # @param operations [Array<Hash>] hashes with a `type` from TYPES and the
  #   corresponding IDs/reason fields
  # @param allow_empty_project_delete [Boolean] true lets delete_entity remove a Project root that
  #   has no members (the maintenance profile); a Project with members is always refused
  # @return [Hash] batch status, per-operation results, and summary counts
  # @raise [GraphMem::InvalidArgumentsError] for invalid/conflicting input
  # @raise [McpGraphMemErrors::Error] when a requested record or operation fails
  def self.call(operations:, allow_empty_project_delete: false)
    new(operations: operations, allow_empty_project_delete: allow_empty_project_delete).call
  end

  # Executes one legacy delete/merge operation without the batch envelope.
  #
  # @param type [String, Symbol] one of TYPES
  # @param attributes [Hash] the operation-specific IDs and optional reason
  # @param allow_empty_project_delete [Boolean] see {.call}
  # @return [Hash] the legacy-compatible operation result
  def self.execute_one(type, attributes, allow_empty_project_delete: false)
    # Same ordering as `call`: the membership lock first, then the
    # transaction — a part_of delete commits AND syncs membership or does
    # neither (a bare delete + failed sync left children with stale
    # project_id).
    new(operations: [], allow_empty_project_delete: allow_empty_project_delete)
      .send(:execute_one, type.to_s, attributes.to_h.deep_symbolize_keys)
  rescue ProjectMembership::LockTimeout => e
    raise lock_timeout_error(e)
  rescue ProjectMembership::Collision => e
    raise membership_collision_error(e)
  end

  # A delete/merge re-scopes an entity into a namespace that already holds
  # its name — the transaction rolls back, surfaced as a validation error.
  def self.membership_collision_error(exception)
    McpGraphMemErrors::OperationFailed.new(
      exception.message,
      category: "validation",
      next_move: "A same-named entity already exists in the destination scope; rename one with `graph_edit` update_entity, then retry."
    )
  end

  # Maps a membership lock wait to a retryable OperationFailed — transient,
  # never "escalate to a human" (retriable since R2-2, as its next_move says).
  def self.lock_timeout_error(exception)
    McpGraphMemErrors::OperationFailed.new(
      exception.message,
      category: "concurrency",
      retriable: true,
      next_move: "Another import, backfill or merge is running; retry shortly."
    )
  end

  # @param operations [Array<Hash>] raw type-discriminated operation hashes
  # @param allow_empty_project_delete [Boolean] see {.call}
  def initialize(operations:, allow_empty_project_delete: false)
    @operations = GraphMutationBatch.normalize_operations(operations)
    @allow_empty_project_delete = allow_empty_project_delete
    @relations_ended = 0
  end

  # Executes normalized operations in request order inside one transaction.
  #
  # @return [Hash] `{ mode: "batch", status: "ok", results:, summary: }`
  # @raise [GraphMem::InvalidArgumentsError] when validation fails
  # @raise [McpGraphMemErrors::Error] when an operation cannot be completed
  def call
    ChangeSet.record(kind: "graph.delete") { delete_batch }
  end

  def delete_batch
    GraphMutationBatch.validate_operations!(
      @operations,
      allowed_types: TYPES,
      tool_name: "graph_delete"
    )
    validate_conflicts!

    results = []
    summary = Hash.new(0)
    deleted = nil
    # Membership lock BEFORE the transaction: GET_LOCK taken while holding
    # row locks deadlocks against the backfill (advisory-first rule).
    ProjectMembership.with_membership_lock do
      ActiveRecord::Base.transaction do
        before = row_counts
        @operations.each do |operation|
          payload = GraphMutationBatch.execute(operation) do |attributes|
            dispatch(operation[:type], attributes)
          end
          summary[operation[:type]] += 1
          results << GraphMutationBatch.result(operation, payload)
        end
        deleted = before.to_h { |model, count| [ model, count - model.count ] }
      end
    end

    {
      mode: "batch",
      status: "ok",
      results: results,
      summary: {
        operations: @operations.size,
        # Rows actually removed (§2.8): deleting or merging an entity also removes its
        # observations and relations, which the operation count didn't show.
        entities_deleted: deleted[MemoryEntity],
        observations_deleted: deleted[MemoryObservation],
        observations_obsoleted: summary["delete_observation"],
        relations_deleted: deleted[MemoryRelation],
        relations_ended: @relations_ended,
        entities_merged: summary["merge_entities"]
      }
    }
  rescue ProjectMembership::LockTimeout => e
    raise self.class.lock_timeout_error(e)
  rescue ProjectMembership::Collision => e
    raise self.class.membership_collision_error(e)
  end

  private :delete_batch

  private

  # Row counts read inside the transaction, so the delta is exactly this batch's deletes.
  def row_counts
    [ MemoryEntity, MemoryObservation, MemoryRelation ].to_h { |model| [ model, model.count ] }
  end

  def execute_one(type, attributes)
    ChangeSet.record(kind: "graph.delete") do
      ProjectMembership.with_membership_lock do
        ActiveRecord::Base.transaction { dispatch(type, attributes) }
      end
    end
  rescue ProjectMembership::LockTimeout => e
    raise self.class.lock_timeout_error(e)
  rescue ProjectMembership::Collision => e
    raise self.class.membership_collision_error(e)
  end

  def dispatch(type, attributes)
    case type
    when "delete_entity" then delete_entity(attributes)
    when "delete_observation" then delete_observation(attributes)
    when "delete_relation" then delete_relation(attributes)
    when "end_relation" then end_relation(attributes)
    when "merge_entities" then merge_entities(attributes)
    end
  end

  def delete_entity(attributes)
    entity_id = attributes[:entity_id]
    entity = MemoryEntity.find(entity_id)
    project = entity.entity_type == NodeOperationsStrategy::PROJECT_ENTITY_TYPE
    guard_project_delete!(entity) if project

    snapshot = entity.attributes
    begin
      # Its part_of children move under its parent, or become global (a name taken there raises
      # ProjectMembership::Collision: the batch rolls back, answered as a validation error).
      RelationMembershipWrite.destroy_entity!(entity, reason: attributes[:reason])
    rescue ActiveRecord::InvalidForeignKey
      raise unless project

      raise late_project_row_error(entity)
    end
    # No FK on agent_contexts: drop the context of every client still pointing at this project.
    AgentContext.where(current_project_id: entity.id).update_all(current_project_id: nil) if project
    {
      entity_id: snapshot["id"],
      name: snapshot["name"],
      entity_type: snapshot["entity_type"],
      aliases: snapshot["aliases"],
      memory_observations_count: snapshot["memory_observations_count"],
      created_at: snapshot["created_at"].iso8601(3),
      updated_at: snapshot["updated_at"].iso8601(3),
      message: "Entity with ID=#{entity_id} and its associated data deleted successfully."
    }
  rescue ActiveRecord::RecordNotFound
    raise McpGraphMemErrors::ResourceNotFound.new(
      "Entity with ID=#{entity_id} not found.",
      next_move: "Call `search`, then retry `graph_delete` with a known entity_id."
    )
  end

  # Members carry project_id = this root (FK ON DELETE RESTRICT), so a Project with members can't
  # be deleted: report the count instead of a raw FK error. An empty one only on the maintenance
  # profile, so ordinary agents can't drop a context root by accident.
  def guard_project_delete!(entity)
    members = MemoryEntity.where(project_id: entity.id).count
    raise project_has_members_error("#{members} member entities are scoped to it") if members.positive?
    return if @allow_empty_project_delete

    raise McpGraphMemErrors::OperationFailed.new(
      "#{NodeOperationsStrategy::PROJECT_ROOT_PROTECTED_ERROR} on this profile; this one has no members, so it can be deleted on the maintenance profile",
      category: "validation",
      code: "project_delete_needs_maintenance",
      next_move: "Escalate to a human, or retry on a maintenance-profile connection " \
                 "(`/mcp/maintenance` over HTTP, `GRAPH_MEM_MCP_PROFILE=maintenance` over stdio)."
    )
  end

  # Rows committed after this transaction's snapshot (e.g. a scan writing outside the membership
  # lock) are invisible to the member count and to dependent: :destroy; only an FK catches them.
  # Three FKs point at the Project row (members, observations, relations): a locking read, which
  # sees committed rows, tells a new member apart. InnoDB keeps the transaction usable after the
  # failed statement.
  def late_project_row_error(entity)
    if MemoryEntity.where(project_id: entity.id).lock("LOCK IN SHARE MODE").exists?
      return project_has_members_error("a member entity was just added to it")
    end

    McpGraphMemErrors::OperationFailed.new(
      "Project #{entity.id} gained an observation or relation while it was being deleted",
      category: "concurrency",
      retriable: true,
      code: "project_changed_during_delete",
      next_move: "Retry the delete once: the new observation or relation is removed with the Project."
    )
  end

  def project_has_members_error(detail)
    McpGraphMemErrors::OperationFailed.new(
      "#{NodeOperationsStrategy::PROJECT_ROOT_PROTECTED_ERROR} (#{detail})",
      category: "validation",
      code: "project_has_members",
      next_move: "Re-parent or delete this project's members first (for each member: `graph_delete` delete_relation " \
                 "on its part_of edge, then `graph_write` create_relation part_of to the new parent; a scan may still " \
                 "be writing them), then retry on the maintenance profile."
    )
  end

  def delete_observation(attributes)
    observation_id = attributes[:observation_id]
    observation = MemoryObservation.find(observation_id)
    observation.mark_obsolete!(reason: attributes[:reason])
    MemoryObservationSerializer.call(
      observation,
      content_key: :observation_content,
      include_entity_id: true
    ).merge(message: "Observation with ID=#{observation_id} marked obsolete successfully.")
  rescue ActiveRecord::RecordNotFound
    raise McpGraphMemErrors::ResourceNotFound.new(
      "Observation with ID=#{observation_id} not found.",
      next_move: "Call `get_entities` to inspect observation ids, then retry `graph_delete`."
    )
  end

  def delete_relation(attributes)
    relation_id = attributes[:relation_id]
    relation = MemoryRelation.find(relation_id)
    snapshot = relation.attributes
    from_entity = relation.from_entity
    with_deletion_reason(attributes[:reason]) { relation.destroy! }
    # Removing a part_of edge un-roots the child: membership follows its
    # (now absent) parent — typically back to the global namespace.
    # (As SQL reads the stored type: a `Part_Of` row is a parent edge too.)
    ProjectMembership.sync!(from_entity) if from_entity && MemoryRelation.reads_as_part_of?(snapshot["relation_type"])
    {
      relation_id: snapshot["id"],
      from_entity_id: snapshot["from_entity_id"],
      to_entity_id: snapshot["to_entity_id"],
      relation_type: snapshot["relation_type"],
      weight: snapshot["weight"],
      confidence: snapshot["confidence"],
      properties: snapshot["properties"] || {},
      created_at: snapshot["created_at"].iso8601(3),
      updated_at: snapshot["updated_at"].iso8601(3),
      message: "Relation with ID=#{relation_id} deleted successfully."
    }
  rescue ActiveRecord::RecordNotFound
    raise McpGraphMemErrors::ResourceNotFound.new(
      "Relation with ID=#{relation_id} not found.",
      next_move: "Call `traverse_graph` to inspect relation ids, then retry `graph_delete`."
    )
  end

  # Ends a relation that was true and no longer is (relation lifecycle plan, item 6): the row stays as
  # history, hidden from default reads. delete_relation stays the operation for a wrong edge.
  def end_relation(attributes)
    relation_id = attributes[:relation_id]
    relation = MemoryRelation.find(relation_id)
    ended = RelationLifecycle.end!(relation, reason: attributes[:reason], valid_until: time_argument(attributes[:valid_until], :valid_until))
    @relations_ended += 1 if ended
    message = ended ? "Relation with ID=#{relation_id} ended." : "Relation with ID=#{relation_id} is already ended; nothing was written."
    GraphTraversalSerializer.relation_json(relation).merge(message: message)
  rescue RelationLifecycle::Refused => e
    raise GraphMem::InvalidArgumentsError, e.message unless MemoryRelation.part_of_type?(relation.relation_type)

    raise McpGraphMemErrors::OperationFailed.new(e.message, category: "validation", next_move: PART_OF_END_NEXT_MOVE)
  rescue ActiveRecord::RecordNotFound
    raise McpGraphMemErrors::ResourceNotFound.new(
      "Relation with ID=#{relation_id} not found.",
      next_move: "Call `traverse_graph` to inspect relation ids, then retry `graph_delete`."
    )
  end

  # @return [ActiveSupport::TimeWithZone, nil] a date or a date-time argument (RelationDates' rule)
  # @raise [GraphMem::InvalidArgumentsError] when it is neither
  def time_argument(value, name)
    RelationDates.cast!(value, name)
  rescue RelationDates::Invalid => e
    raise GraphMem::InvalidArgumentsError, e.message
  end

  def merge_entities(attributes)
    source_id = attributes[:source_entity_id]
    target_id = attributes[:target_entity_id]
    result = NodeOperationsStrategy.new.merge_into(source_id, target_id)
    raise map_merge_error(result[:error]) unless result[:success]

    {
      status: "merged",
      message: result[:message],
      source_entity_id: source_id,
      target_entity_id: target_id
    }
  end

  def map_merge_error(message)
    text = message.to_s
    if text.match?(/not found/i)
      return McpGraphMemErrors::ResourceNotFound.new(
        text,
        next_move: "Call `search` to find valid entity ids, then retry `graph_delete`."
      )
    end
    if text.match?(/into itself/i)
      return GraphMem::InvalidArgumentsError.new(
        "#{text}. Pass different entity ids, or use a delete_entity operation with `graph_delete`."
      )
    end
    if text.match?(/Project root|protected/i)
      return GraphMem::InvalidArgumentsError.new(
        "#{text}. Use `graph_edit` or `graph_write` on the existing Project root."
      )
    end
    if text.match?(/different types/i)
      return GraphMem::InvalidArgumentsError.new(
        "#{text}. Merge only same-type entities, or use a delete_entity operation with `graph_delete`."
      )
    end
    if text.match?(/Cannot merge|cycle/i)
      return GraphMem::InvalidArgumentsError.new(
        "#{text}. Choose different endpoints, or use a delete_entity operation with `graph_delete`."
      )
    end

    McpGraphMemErrors::OperationFailed.new(
      "The merge could not be completed.",
      next_move: "Call `suggest_merges` or `get_entities` to inspect the pair, then retry `graph_delete`."
    )
  end

  def with_deletion_reason(reason)
    Current.deletion_reason = reason
    yield
  ensure
    Current.deletion_reason = nil
  end

  def validate_conflicts!
    duplicate_conflict!(:observation_id, "delete_observation")
    duplicate_conflict!(:relation_id, "delete_relation")
    duplicate_conflict!(:relation_id, "end_relation")

    entity_ids = @operations.flat_map do |operation|
      case operation[:type]
      when "delete_entity" then [ operation.dig(:attributes, :entity_id) ]
      when "merge_entities"
        [ operation.dig(:attributes, :source_entity_id), operation.dig(:attributes, :target_entity_id) ]
      else []
      end
    end.compact
    return if entity_ids.uniq.size == entity_ids.size

    raise GraphMem::InvalidArgumentsError,
          "graph_delete cannot target the same entity more than once in one batch."
  end

  def duplicate_conflict!(id_field, type)
    ids = @operations.filter_map do |operation|
      operation.dig(:attributes, id_field) if operation[:type] == type
    end
    return if ids.uniq.size == ids.size

    raise GraphMem::InvalidArgumentsError,
          "graph_delete cannot target the same #{id_field} more than once in one batch."
  end
end
