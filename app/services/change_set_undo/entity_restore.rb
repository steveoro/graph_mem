# frozen_string_literal: true

class ChangeSetUndo
  # Puts a deleted entity back (1.103.0), for AuditInverse, which meets the delete's audit rows newest first: the
  # entity, then its relations (AuditInverse re-creates those itself), then its facts, each with its id. Once every row
  # is back, #finish writes what points from one row to another, and what the audit rows miss (EntityDeleteSnapshot).
  #
  #   restore = EntityRestore.new(change_set, effects)
  #   restore.entity(attrs)   # => [] or the refusals
  #   restore.fact(attrs)
  #   restore.finish
  class EntityRestore
    # Recomputed, never written back. A fact's LLM words are: they depend on its text and its entity only.
    ENTITY_DERIVED = %w[embedded_at memory_observations_count project_scope updated_at].freeze
    FACT_DERIVED = %w[embedded_at keywords keywords_at trust_score updated_at].freeze
    # Written by #finish: the row a link names may come back after the one that holds it.
    FACT_LINKS = %w[superseded_by_id outdated_by_id].freeze

    # @param change_set [ChangeSet] the set being undone
    # @param effects [ChangeSetUndo::Effects]
    def initialize(change_set, effects)
      @steps = change_set.section(:entity_deletes)
      @effects = effects
      @restored = Set.new
      @refused = Set.new
      @fact_links = FACT_LINKS.index_with { [] }
      @relation_links = []
    end

    # @return [Boolean] whether the undo brought an entity back
    def any? = @restored.any?

    # @param entity_ids [Array<Integer>]
    # @return [Boolean] whether one of them couldn't come back: its facts and relations are left out, so the
    #   refusal is said once
    def refused?(*entity_ids) = entity_ids.any? { |id| @refused.include?(id) }

    # A project comes back with its Cloud switch off: the operator turns that on by hand, an undo never does.
    # @param attrs [Hash{String => Object}] the entity's columns, from its delete's audit row
    # @return [Array<String>] why it can't come back; empty when it did
    # @raise [ActiveRecord::RecordInvalid]
    def entity(attrs)
      @refused << attrs["id"]
      refusals = EntityScope.refusals(attrs)
      return refusals if refusals.any?

      entity = MemoryEntity.create!(attrs.slice(*MemoryEntity.column_names).except(*ENTITY_DERIVED, *MemoryEntity::CLOUD_COLUMNS))
      @refused.delete(entity.id)
      @restored << entity.id
      @effects.entity_ids << entity.id
      @effects.part_of_entity_ids << entity.id
      @effects.reembed!(entity)
      @effects.skipped << "Cloud access of '#{entity.name}' stays off" if attrs.values_at(*MemoryEntity::CLOUD_COLUMNS).any?
      []
    end

    # @param attrs [Hash{String => Object}] the fact's columns, from its delete's audit row
    # @return [Array<String>] why it can't come back; empty when it did, or when its entity couldn't
    # @raise [ActiveRecord::RecordInvalid]
    def fact(attrs)
      return [] if refused?(attrs["memory_entity_id"])
      return [ "Can't re-create fact ##{attrs['id']}: its entity is gone" ] unless @restored.include?(attrs["memory_entity_id"])

      fact = MemoryObservation.new(attrs.slice(*MemoryObservation.column_names).except(*FACT_DERIVED, *FACT_LINKS))
      fact.restoring_audited_state = true # a superseded fact has no link until #finish
      fact.save!
      FACT_LINKS.each { |column| @fact_links[column] << [ fact.id, attrs[column] ] if attrs[column] }
      @effects.reembed!(fact)
      []
    end

    # A re-created relation: its replacement may not be back yet, and then the link was cleared
    # (MemoryRelation#restoring_link).
    # @param attrs [Hash{String => Object}] the relation's columns, from its delete's audit row
    def relation(attrs)
      @relation_links << [ attrs["id"], attrs["superseded_by_id"] ] if attrs["superseded_by_id"]
    end

    # The links between rows, then the labels and "fixed by" links, once every row is back.
    # @yieldparam model [Class] TopicAssignment or FactResolution
    # @yieldparam attrs [Hash{String => Object}] one row to re-create (AuditInverse's rules for such rows)
    def finish
      link(MemoryObservation.where(status: MemoryObservation::SUPERSEDED_STATUS), "superseded_by_id",
           @fact_links["superseded_by_id"] + pairs("superseded_facts"))
      link(MemoryObservation.inactive, "outdated_by_id", @fact_links["outdated_by_id"] + pairs("outdated_facts"))
      link(MemoryRelation.ended, "superseded_by_id", @relation_links + pairs("superseded_relations"))
      { "labels" => TopicAssignment, "fixes" => FactResolution }.each do |section, model|
        @steps.each { |step| Array(step[section]).each { |attrs| yield model, attrs } }
      end
    end

    private

    def pairs(section) = @steps.flat_map { |step| Array(step[section]) }

    # Writes a reference only where it is still empty and its target exists. update_all, like the database's own
    # SET NULL it reverses: neither has an audit row.
    def link(scope, column, pairs)
      present = scope.klass.where(id: pairs.map(&:last)).ids.to_set
      pairs.each do |id, target|
        scope.where(id: id, column => nil).update_all(column => target) if present.include?(target)
      end
    end
  end
end
