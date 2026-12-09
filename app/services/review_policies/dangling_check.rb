# frozen_string_literal: true

module ReviewPolicies
  # Why a review row no longer applies, per kind (nil = it still does). Reads the payload shapes
  # the generators write, nested "payload" included.
  module DanglingCheck
    extend self

    # @param row [MaintenanceReportRow]
    # @return [String, nil] e.g. "entity #12 gone", "relation already exists"
    def reason(row)
      payload = row.effective_payload.to_h.deep_stringify_keys
      nested = payload["payload"].is_a?(Hash) ? payload["payload"] : {}
      field = ->(key) { payload[key].presence || nested[key].presence }
      send(:"#{row.kind}_reason", payload, field) if respond_to?(:"#{row.kind}_reason")
    end

    def entity_merge_reason(payload, _field)
      gone_entity(payload.dig("entity_a", "entity_id") || payload["source_id"], payload.dig("entity_b", "entity_id") || payload["target_id"])
    end

    # R3-3a: a mention row (`rule: "mention"`) is done once any edge links the two, either way, any type.
    def relationship_proposal_reason(payload, field)
      from = field.call("from_entity_id") || field.call("from_id")
      to = field.call("to_entity_id") || field.call("to_id")
      type = MemoryRelation.canonical_relation_type(field.call("relation_type").to_s)
      return gone_entity(from, to) || mention_linked(from, to) if payload["rule"] == CompactionReviewService::Signatures::MENTION_RULE

      gone_entity(from, to) ||
        ("relation already exists" if MemoryRelation.exists?(from_entity_id: from, to_entity_id: to, relation_type: type))
    end

    def mention_linked(from, to)
      "an edge links the two" if MemoryRelation.where(from_entity_id: [ from, to ], to_entity_id: [ from, to ]).exists?
    end

    # 1.86.2: also the chosen (edited or stored) parent gone, or no suggested parent left.
    def orphan_parent_reason(_payload, field)
      entity_id = field.call("entity_id")
      gone_entity(entity_id) ||
        ("entity already has a parent" if MemoryRelation.exists?(from_entity_id: entity_id, relation_type: "part_of")) ||
        orphan_parent_gone(field)
    end

    def orphan_parent_gone(field)
      parent_id = field.call("parent_id")
      return ("parent ##{parent_id.to_i} gone" unless MemoryEntity.exists?(id: parent_id.to_i)) if parent_id

      ids = Array(field.call("suggested_parents")).filter_map { |parent| parent["project_id"]&.to_i if parent.is_a?(Hash) }
      "no suggested parent left" unless ids.any? && MemoryEntity.exists?(id: ids)
    end

    def reparent_entity_reason(_payload, field)
      entity_id = field.call("entity_id") || field.call("node_id")
      parent_id = field.call("parent_id")
      gone_entity(entity_id, parent_id) ||
        ("entity already under the parent" if MemoryRelation.exists?(from_entity_id: entity_id, to_entity_id: parent_id, relation_type: "part_of"))
    end

    %w[delete_entity entity_error embedding_backfill_failed].each do |kind|
      define_method(:"#{kind}_reason") { |_payload, field| gone_entity(field.call("entity_id")) }
    end

    def delete_relation_reason(_payload, field)
      relation_id = field.call("relation_id")
      "relation ##{relation_id} gone" unless MemoryRelation.exists?(id: relation_id)
    end

    # R1a: the relation is gone, already the new type, has a twin of the new type (the next sweep
    # merges into it), or its stored type no longer maps to the new type (a mapping changed).
    # R1b: a "swap" row whose part_of is gone or no longer part_of, an "add" row whose endpoint is
    # gone or whose depends_on exists.
    def relation_retype_reason(payload, field)
      case field.call("operation").to_s
      when "retype" then relation_retype_retype_reason(payload, field)
      when CompactionReviewApplier::RelationRetypeDependency::SWAP then relation_retype_swap_reason(field)
      when CompactionReviewApplier::RelationRetypeDependency::ADD then relation_retype_add_reason(field)
      end
    end

    def relation_retype_swap_reason(field)
      relation = MemoryRelation.find_by(id: field.call("relation_id"))
      return "relation ##{field.call('relation_id')} gone" unless relation

      "relation ##{relation.id} is no longer part_of" unless MemoryRelation.reads_as_part_of?(relation.relation_type)
    end

    def relation_retype_add_reason(field)
      from = field.call("from_entity_id")
      to = field.call("to_entity_id")
      gone_entity(from, to) ||
        ("relation already exists" if MemoryRelation.exists?(from_entity_id: from, to_entity_id: to,
                                                             relation_type: CompactionReviewApplier::RelationRetypeDependency::NEW_TYPE))
    end

    def relation_retype_retype_reason(_payload, field)
      relation = MemoryRelation.find_by(id: field.call("relation_id"))
      return "relation ##{field.call('relation_id')} gone" unless relation
      return "relation ##{relation.id} ended" if relation.ended?

      new_type = field.call("new_type").to_s
      return "relation already #{new_type}" if RelationTypeSweep.stored_as?(relation.id, new_type)
      if RelationTypeSweep.twin_id(relation.from_entity_id, relation.to_entity_id, new_type, except_id: relation.id)
        return "#{new_type} relation already exists"
      end

      target = RelationTypeSweep.target_type(relation.relation_type)
      "no longer flagged: '#{relation.relation_type}' maps to #{target}" unless
        MemoryRelation.fold_relation_type(target) == MemoryRelation.fold_relation_type(new_type)
    end

    # R1c: the relation is gone or ended (R2-2), or its removal fact is gone or no longer active. A
    # part_of row whose R1b swap was applied meanwhile stays live while the Project's depends_on is
    # active: its apply ends that one.
    def relation_review_reason(payload, field)
      relation_id = field.call("relation_id")
      relation = MemoryRelation.find_by(id: relation_id)
      return "relation ##{relation_id} ended" if relation&.ended?
      return "relation ##{relation_id} gone" unless relation || swapped_depends_on_active?(field)

      evidence = payload["evidence"].is_a?(Hash) ? payload["evidence"] : {}
      inactive_observation([ evidence["observation_id"] || 0 ], any: true)
    end

    def swapped_depends_on_active?(field)
      from = field.call("from_entity_id")
      to = field.call("to_entity_id")
      MemoryRelation.reads_as_part_of?(field.call("relation_type").to_s) &&
        CompactionReviewApplier::RelationRetypeDependency.swapped?({ from_entity_id: from, to_entity_id: to }) &&
        MemoryRelation.active.exists?(from_entity_id: to, to_entity_id: from, relation_type: RemovalEvidence::DEPENDS_ON)
    end

    def relation_integrity_reason(_payload, field)
      keep_id = field.call("keep_id")
      delete_ids = Array(field.call("delete_ids") || field.call("delete_id"))
      return "relation ##{keep_id} gone" unless MemoryRelation.exists?(id: keep_id)

      "duplicates already removed" unless MemoryRelation.exists?(id: delete_ids)
    end

    def delete_observation_reason(_payload, field)
      inactive_observation([ field.call("observation_id") ], any: true)
    end

    # The observation is gone, or no longer has any lifecycle issue (Repair would say "already consistent").
    def lifecycle_corruption_reason(_payload, field)
      observation = MemoryObservation.find_by(id: field.call("observation_id"))
      return "observation ##{field.call('observation_id')} gone" unless observation

      "observation ##{observation.id} #{CompactionReviewApplier::LifecycleCorruption::ALREADY_CONSISTENT}" unless
        CompactionReviewApplier::LifecycleCorruption.live_issue(observation)
    end

    def move_observation_reason(_payload, field)
      observation_id = field.call("observation_id")
      target_id = field.call("target_entity_id") || field.call("target_id")
      inactive_observation([ observation_id ], any: true) || gone_entity(target_id) ||
        ("observation already on the target" if MemoryObservation.exists?(id: observation_id, memory_entity_id: target_id))
    end

    def stale_memory_reason(payload, field)
      gone_entity(field.call("entity_id")) || inactive_observation(Array(payload["observation_ids"]), any: false)
    end

    def contradiction_reason(payload, _field)
      inactive_observation([ payload["observation_id_1"], payload["observation_id_2"] ], any: true)
    end

    # The fact or the observation is gone or inactive, or the fact lost its tag.
    # A contradiction-fallback row (1.85.0) has a newer observation as its fact, never a tagged one.
    def fact_supersede_reason(payload, _field)
      inactive_observation([ payload["fact_observation_id"], payload["observation_id"] ], any: true) ||
        ("observation ##{payload['fact_observation_id']} is no longer a source fact" unless
          payload["origin"] == FactSupersede::ContradictionFallback::ORIGIN ||
          MemoryObservation.fact_tagged.exists?(id: payload["fact_observation_id"].to_i))
    end

    # @return [String, nil] the first referenced entity that no longer exists
    def gone_entity(*ids)
      ids = ids.compact.map(&:to_i)
      missing = ids - MemoryEntity.where(id: ids).pluck(:id)
      "entity ##{missing.first} gone" if missing.any?
    end

    # any: true -> a reason when any observation is gone or inactive; false -> only when all are.
    def inactive_observation(ids, any:)
      ids = ids.compact.map(&:to_i)
      return nil if ids.empty?

      active = MemoryObservation.active.where(id: ids).pluck(:id)
      inactive = ids - active
      return nil if inactive.empty? || (!any && active.any?)

      any ? "observation ##{inactive.first} gone or no longer active" : "observations no longer active"
    end
  end
end
