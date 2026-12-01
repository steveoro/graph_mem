# frozen_string_literal: true

class CompactionReviewApplier
  # A `relation_review` row (Dream State R1c): a fact of a project says that an entity the Project
  # still depends_on, or holds by part_of, was removed, replaced or dropped (RemovalEvidence). Since
  # R2-2 its apply ends the relation, the fact as the reason (relation lifecycle plan, item 7), one
  # row at a time (a destructive kind: never bulk- or group-applied):
  #
  # - a `depends_on`: RelationLifecycle.end! with the reason "removal fact #<id> on '<entity>':
  #   <excerpt>", `valid_until` from the fact's `valid_from` when it has one, and `superseded_by_id`
  #   when the fact names a replacement (RemovalEvidence::ObjectParse) the Project has an active
  #   depends_on to. No membership lock.
  # - a library's `part_of`: R1b's swap and the end in one savepoint under the membership lock (the
  #   part_of goes, `Project depends_on library` is created ended, the library turns global). The
  #   swap's refusals hold, with nothing written.
  #
  # Re-checks: the fact is active, the relation active and of its type. An ended relation answers
  # success with nothing written; a part_of swapped meanwhile ends its depends_on; any other gone
  # edge is an error asking to dismiss the row. Undo is the generic audit undo.
  #
  # Payload keys: `relation_id`, `relation_type`, `from_entity_id`, `from_name`, `to_entity_id`,
  # `to_name`, `evidence` (`observation_id`, `entity_id`, `entity_name`, `excerpt`) and `reason`.
  # One row per (relation, fact): the signature is "relation_review|<relation id>|<observation id>".
  #
  #   RelationReview.item(relation, fact)
  #   # => { kind: "relation_review", relation_id: 41, relation_type: "depends_on", from_name: "SynthApp", ... }
  #   RelationReview.apply(effective)
  #   # => { success: true, message: "Ended 'SynthApp' depends_on 'SynthLib' (#41): removal fact #12; ..." }
  module RelationReview
    KIND = "relation_review"
    DEPENDS_ON = RemovalEvidence::DEPENDS_ON

    module_function

    # @param relation [MemoryRelation] a candidate edge (RemovalEvidence.edges), both ends loaded
    # @param fact [MemoryObservation] the removal fact (RemovalEvidence.facts)
    # @return [Hash] the item for CompactionReviewService.seed_report
    def item(relation, fact)
      project, entity = RemovalEvidence.ends(relation)
      owner_name = fact.memory_entity&.name
      { id: SecureRandom.uuid, kind: KIND, relation_id: relation.id, relation_type: relation.relation_type,
        from_entity_id: relation.from_entity_id, from_name: relation.from_entity.name,
        to_entity_id: relation.to_entity_id, to_name: relation.to_entity.name,
        evidence: { observation_id: fact.id, entity_id: fact.memory_entity_id, entity_name: owner_name, excerpt: RemovalEvidence.excerpt(fact) },
        reason: "A fact of '#{project.name}' (##{fact.id} on '#{owner_name}') says '#{entity.name}' was removed, replaced or " \
                "dropped, but '#{project.name}' still #{relation.relation_type == RemovalEvidence::PART_OF ? 'holds it by part_of' : 'depends_on it'}" }
    end

    # @param effective [Hash] the row's effective payload (indifferent access)
    # @return [Hash] `{ success:, message: }` or `{ success: false, error: }`
    def apply(effective)
      plan = plan(effective, lock: true)
      return plan if plan.key?(:success)

      if plan[:refusal]
        RelationRetypeDependency.queue_merge(plan[:merge]) if plan[:merge]
        return { success: false, error: plan[:refusal] }
      end

      plan[:swap] ? swap_and_end!(plan) : end_edge!(plan)
    rescue RelationLifecycle::Refused, ActiveRecord::RecordNotUnique, ProjectMembership::Collision => e
      { success: false, error: "Cannot end relation ##{effective[:relation_id]}: #{e.message}" }
    rescue ActiveRecord::RecordInvalid => e
      { success: false, error: "Cannot end relation ##{effective[:relation_id]}: #{e.record.errors.full_messages.to_sentence}" }
    end

    # @return [Hash] `{ ok:, effects:, warnings:, undo: }` (see Preview): what ends, and what replaced it
    def preview(effective)
      plan = plan(effective, lock: false)
      if plan.key?(:success)
        return plan[:success] ? Preview.result(true, effects: [ plan[:message] ]) : Preview.result(false, warnings: [ plan[:error] ])
      end
      return Preview.result(false, warnings: [ plan[:refusal] ]) if plan[:refusal]

      Preview.result(true, effects: plan[:effects], undo: Preview::UNDO_AUDIT)
    end

    # @return [Hash] a stale answer (`success:` key), a `refusal:`, or the plan: `edge:` (the depends_on
    #   to end, nil for a swap), `swap:` (RelationRetypeDependency's plan, part_of only), `project:`,
    #   `entity:`, `fact:`, `note:` and `effects:`
    def plan(effective, lock:)
      id = effective[:relation_id]
      fact = MemoryObservation.find_by(id: effective.dig(:evidence, :observation_id).to_i)
      unless fact&.active?
        return { success: false, error: "Cannot end relation ##{id}: its removal fact is gone or no longer active; dismiss this row" }
      end

      relation = (lock ? MemoryRelation.lock : MemoryRelation).find_by(id: id.to_i)
      return swapped_plan(effective, fact, lock) if relation.nil? && part_of_row?(effective) && RelationRetypeDependency.swapped?(effective)
      return { success: false, error: "Cannot end relation ##{id}: it no longer exists; dismiss this row" } unless relation
      return { success: true, message: "Nothing to do: relation ##{id} is already ended" } if relation.ended?
      return part_of_plan(effective, relation, fact, lock) if part_of_row?(effective) && MemoryRelation.reads_as_part_of?(relation.relation_type)
      return { success: false, error: "Cannot end relation ##{id}: it is #{relation.relation_type} now; dismiss this row" } if part_of_row?(effective)

      project, entity = RemovalEvidence.ends(relation)
      unless relation.relation_type == DEPENDS_ON && project&.project_root?
        return { success: false, error: "Cannot end relation ##{id}: it is no longer a Project root's depends_on; dismiss this row" }
      end

      end_plan(relation, project, entity, fact)
    end

    def part_of_row?(effective) = MemoryRelation.reads_as_part_of?(effective[:relation_type].to_s)

    # The part_of was swapped meanwhile (R1b): the row ends the Project's depends_on instead.
    def swapped_plan(effective, fact, lock)
      edge = (lock ? MemoryRelation.lock : MemoryRelation)
             .find_by!(from_entity_id: effective[:to_entity_id].to_i, to_entity_id: effective[:from_entity_id].to_i, relation_type: DEPENDS_ON)
      return { success: true, message: "Nothing to do: relation ##{effective[:relation_id]} was swapped (##{edge.id}), already ended" } if edge.ended?

      plan = end_plan(edge, edge.from_entity, edge.to_entity, fact)
      plan.merge(note: "'#{edge.to_entity.name}' part_of '#{edge.from_entity.name}' was swapped (##{edge.id}); ")
    end

    def part_of_plan(effective, relation, fact, lock)
      swap = RelationRetypeDependency.swap_plan(effective, lock: lock)
      return swap if swap.key?(:success) || swap[:refusal]

      project = swap[:project]
      library = swap[:library]
      twin = MemoryRelation.find_by(from_entity_id: project.id, to_entity_id: library.id, relation_type: DEPENDS_ON)
      plan = end_plan(twin || MemoryRelation.new(from_entity: project, to_entity: library, relation_type: DEPENDS_ON), project, library, fact)
      edge_effect = if twin&.ended? then RelationRetypeDependency.ended_twin_note(twin, project, library)
      else "#{twin ? 'Ends the existing' : 'Creates, ended,'} '#{project.name}' depends_on '#{library.name}'"
      end
      details = twin&.ended? ? [] : plan[:effects].drop(1) # an ended twin stays as it is: no date, no link
      plan.merge(edge: nil, swap: swap, effects: [ swap[:effects].first, edge_effect, *details, swap[:effects].last ])
    end

    # @return [Hash] the end of `edge`: its reason, world date and replacement, with their effect lines
    def end_plan(edge, project, entity, fact)
      reason = "removal fact ##{fact.id} on '#{fact.memory_entity&.name}': #{RemovalEvidence.excerpt(fact)}".truncate(255)
      # The fact's valid_from says when the removal happened (its created_at, when it was learned); one
      # before the relation's own valid_from would be refused, so it is left out then.
      valid_until = fact.valid_from if fact.valid_from && (edge.valid_from.nil? || fact.valid_from >= edge.valid_from)
      replacement = replacement_edge(fact, project, entity)
      effects = [ "Ends '#{project.name}' depends_on '#{entity.name}'#{" (##{edge.id})" if edge.persisted?}: #{reason}" ]
      effects << "Valid until #{valid_until.to_date} (the removal fact's valid_from)" if valid_until
      effects << "Replaced by '#{project.name}' depends_on '#{replacement.to_entity.name}' (##{replacement.id})" if replacement
      { edge: edge, project: project, entity: entity, reason: reason, valid_until: valid_until, replacement: replacement, effects: effects }
    end

    # The Project's active depends_on to the entity the fact names as the replacement, or nil.
    def replacement_edge(fact, project, entity)
      named = RemovalEvidence::ObjectParse.call(fact.content, entity: entity, project: project).replacement
      named && MemoryRelation.active.find_by(from_entity_id: project.id, to_entity_id: named.id, relation_type: DEPENDS_ON)
    end

    def end_edge!(plan)
      RelationLifecycle.end!(plan[:edge], reason: plan[:reason], valid_until: plan[:valid_until], superseded_by: plan[:replacement])
      ended = ended_message(plan[:edge], plan)
      { success: true, message: plan[:note] ? "#{plan[:note]}#{ended}" : ended.upcase_first }
    end

    def swap_and_end!(plan)
      swap = plan[:swap]
      ended_now = false
      edge = RelationRetypeDependency.swap_edges!(swap[:relation], swap[:library], swap[:project]) do |depends_on|
        ended_now = RelationLifecycle.end!(depends_on, reason: plan[:reason], valid_until: plan[:valid_until], superseded_by: plan[:replacement])
      end
      ended = ended_now ? ended_message(edge, plan) : RelationRetypeDependency.ended_twin_note(edge, swap[:project], swap[:library]).downcase_first
      { success: true, message: "Relation ##{swap[:relation].id} '#{swap[:library].name}' part_of '#{swap[:project].name}' swapped; " \
                                "#{ended}; #{RelationRetypeDependency.scope_effect(swap[:library], swap[:project].id)}" }
    end

    def ended_message(edge, plan)
      replaced = plan[:replacement] ? "; replaced by '#{plan[:project].name}' depends_on '#{plan[:replacement].to_entity.name}' (##{plan[:replacement].id})" : ""
      "ended '#{plan[:project].name}' depends_on '#{plan[:entity].name}' (##{edge.id})#{replaced}"
    end
  end
end
