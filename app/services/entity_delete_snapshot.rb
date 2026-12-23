# frozen_string_literal: true

# What an entity delete's audit rows miss (1.103.0), so ChangeSetUndo::EntityRestore can put it back. The audit rows
# hold every column of the entity, its facts and its relations; the database removes or clears the rest without one:
# topic labels and "fixed by" links (ON DELETE CASCADE), and the references other rows hold to a deleted fact or
# relation (ON DELETE SET NULL). Called by RelationMembershipWrite::EntityDelete before anything is deleted, inside
# its transaction. The consolidation pass's state rows and summaries aren't kept: the next pass writes them again.
#
#   change_set.within_entity_delete(EntityDeleteSnapshot.build(entity)) { entity.destroy! }
module EntityDeleteSnapshot
  module_function

  # @param entity [MemoryEntity] the entity about to be deleted
  # @return [Hash{String => Object}] one entry of the change set's "entity_deletes" section: `labels` and `fixes`
  #   (whole rows), and three lists of [id, the id it points at] pairs, for the rows that outlive the entity
  def build(entity)
    facts = MemoryObservation.where(memory_entity_id: entity.id).ids
    relations = MemoryRelation.where(from_entity_id: entity.id).or(MemoryRelation.where(to_entity_id: entity.id)).ids
    others = MemoryObservation.where.not(memory_entity_id: entity.id)
    {
      "entity_id" => entity.id,
      "labels" => rows(TopicAssignment.where(memory_entity_id: entity.id).or(TopicAssignment.where(memory_observation_id: facts))),
      "fixes" => rows(FactResolution.where(issue_observation_id: facts).or(FactResolution.where(fix_observation_id: facts))),
      "superseded_facts" => others.where(superseded_by_id: facts).order(:id).pluck(:id, :superseded_by_id),
      "outdated_facts" => others.where(outdated_by_id: facts).order(:id).pluck(:id, :outdated_by_id),
      "superseded_relations" => MemoryRelation.where.not(id: relations).where(superseded_by_id: relations).order(:id).pluck(:id, :superseded_by_id)
    }
  end

  def rows(scope)
    scope.order(:id).map { |record| ChangeSet.snapshot_attributes(record) }
  end
end
