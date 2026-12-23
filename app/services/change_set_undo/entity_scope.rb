# frozen_string_literal: true

class ChangeSetUndo
  # Whether a removed entity can come back where it was: asked by the undo of a merge (Merge) and of an entity
  # delete (EntityRestore) before anything is written.
  module EntityScope
    module_function

    # @param attrs [Hash{String => Object}] the entity's stored columns
    # @return [Array<String>] why it can't come back; empty when it can
    def refusals(attrs)
      conflicts = []
      conflicts << "Can't undo: an entity with id #{attrs['id']} exists again" if MemoryEntity.exists?(id: attrs["id"])
      project_id = attrs["project_id"]
      if project_id && !MemoryEntity.exists?(id: project_id, entity_type: NodeOperationsStrategy::PROJECT_ENTITY_TYPE)
        conflicts << "Can't undo: the project ##{project_id} of '#{attrs['name']}' is gone"
      elsif MemoryEntity.where(project_id: project_id, name: attrs["name"]).where.not(id: attrs["id"]).exists?
        conflicts << "Can't undo: an entity named '#{attrs['name']}' exists again in its scope"
      end
      conflicts
    end
  end
end
