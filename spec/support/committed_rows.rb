# frozen_string_literal: true

# Specs that commit their rows (InnoDB FULLTEXT sees no others: `use_transactional_tests = false`) remove them
# themselves, and also the audit rows their writes left (Auditable writes one per create, update and destroy):
# no transaction rolls those back, and specs that count audit rows would see them.
#
#   ids = entities.map(&:id)
#   MemoryEntity.where(id: ids).delete_all
#   CommittedRows.delete_audit_rows!(entity_ids: ids)
module CommittedRows
  module_function

  # @param entity_ids [Array<Integer>]
  # @param observation_ids [Array<Integer>]
  # @param relation_ids [Array<Integer>]
  # @return [Integer] audit rows deleted
  def delete_audit_rows!(entity_ids:, observation_ids: [], relation_ids: [])
    AuditLog.where(auditable_type: "MemoryEntity", auditable_id: entity_ids)
            .or(AuditLog.where(auditable_type: "MemoryObservation", auditable_id: observation_ids))
            .or(AuditLog.where(auditable_type: "MemoryRelation", auditable_id: relation_ids))
            .delete_all
  end
end
