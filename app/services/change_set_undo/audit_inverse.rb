# frozen_string_literal: true

class ChangeSetUndo
  # Inverts a change set's audit rows, newest first: a create is destroyed, an update gets its
  # `from` values back, a relation delete is re-inserted with its original id, and so is a deleted
  # entity with its facts (EntityRestore, 1.103.0). Runs inside ChangeSetUndo's lock and transaction;
  # every problem is collected and raised as one Conflict.
  class AuditInverse
    # Derived or bookkeeping columns: never written back. 1.84.0: a fact's keyword path and LLM words
    # too (FactKeywordsJob recomputes them; the restored text re-pends them).
    IGNORED = %w[
      updated_at embedded_at trust_score memory_observations_count project_id project_scope
      keywords keywords_at llm_keywords llm_keywords_at
    ].freeze
    MODELS = { "MemoryEntity" => MemoryEntity, "MemoryObservation" => MemoryObservation, "MemoryRelation" => MemoryRelation,
               "TopicAssignment" => TopicAssignment, "FactResolution" => FactResolution }.freeze
    # Dream State R4-1a: rows only ever created or deleted (labels and "fixed by" links). A later change to one is
    # a removal (or the re-creation of the same row), which never blocks the set: an undo skips a row removed since,
    # and re-creates a removed one unless its target is gone or its pair is held again.
    REMOVABLE = { "TopicAssignment" => %w[topic_label_id memory_observation_id memory_entity_id],
                  "FactResolution" => %w[issue_observation_id fix_observation_id] }.freeze

    # @param change_set [ChangeSet] the set being undone
    # @param context [ChangeSet::Context] the undo set being recorded
    # @param effects [ChangeSetUndo::Effects]
    def initialize(change_set, context, effects)
      @change_set = change_set
      @context = context
      @effects = effects
      @restore = EntityRestore.new(change_set, effects)
      @conflicts = []
    end

    # @raise [ChangeSetUndo::Conflict]
    def call
      rows = @change_set.audit_logs.order(id: :desc).to_a
      check_later_changes!(rows)
      rows.each { |row| invert(row) }
      finish_entity_restore if @restore.any? && @conflicts.empty?
      note_skipped_removable
      sync_memberships
      recount_observations
      raise Conflict, @conflicts if @conflicts.any?
    end

    private

    # All-or-nothing: refuse when any touched record has an audit row newer than this set's own,
    # written by anything other than this set (or an earlier undo of it). A later change that no longer
    # stands doesn't count (ChangeSet#cancelled_out?): two deletes undone in reverse order both come back.
    def check_later_changes!(rows)
      return if rows.empty?

      own_ids = [ @change_set.id ] + @change_set.undos.pluck(:id)
      newest = rows.group_by { |row| [ row.auditable_type, row.auditable_id ] }.transform_values { |list| list.map(&:id).max }
      newest.keys.group_by(&:first).each do |type, keys|
        next if REMOVABLE.key?(type)

        AuditLog.where(auditable_type: type, auditable_id: keys.map(&:last))
                .where("id > ?", rows.map(&:id).min)
                .where("change_set_id IS NULL OR change_set_id NOT IN (?)", own_ids)
                .includes(:change_set).order(:id).each do |later|
          next unless later.id > newest[[ type, later.auditable_id ]]
          next if later.change_set&.cancelled_out?

          @conflicts << "Can't undo: #{label(type, later.auditable_id, later)} changed since " \
                        "(by #{later.actor || 'unknown'} at #{later.created_at.in_time_zone(TIME_ZONE).strftime('%Y-%m-%d %H:%M %Z')})"
        end
      end
      raise Conflict, @conflicts.uniq if @conflicts.any?
    end

    def invert(row)
      model = MODELS[row.auditable_type]
      return @conflicts << "Can't undo a #{row.auditable_type} change" unless model

      case row.action
      when "create" then invert_create(model, row)
      when "update" then invert_update(model, row)
      when "delete" then invert_delete(model, row)
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotDestroyed, ActiveRecord::RecordNotUnique,
           RelationSemantics::ValidationError => e
      @conflicts << "Can't undo #{label(row.auditable_type, row.auditable_id, row)}: #{e.message}"
    end

    def invert_create(model, row)
      record = model.lock.find_by(id: row.auditable_id)
      return skip_removable(row.auditable_type) if record.nil? && REMOVABLE.key?(row.auditable_type)
      return @conflicts << "#{label(row.auditable_type, row.auditable_id, row)} no longer exists" unless record

      note_touched(record)
      case record
      when MemoryObservation
        # A replacement others point at can't vanish: retire it instead.
        return record.mark_obsolete!(reason: "undone") if MemoryObservation.exists?(superseded_by_id: record.id)
      when MemoryEntity
        return @conflicts << "Can't undo: #{label(row.auditable_type, record.id, row)} now has observations or relations" if in_use?(record)
      end
      record.destroy!
    end

    def invert_update(model, row)
      changes = row.changed_fields.to_h.except(*IGNORED)
      return if changes.empty?

      record = model.lock.find_by(id: row.auditable_id)
      return @conflicts << "#{label(row.auditable_type, row.auditable_id, row)} no longer exists" unless record

      drifted = changes.keys.reject { |field| same_value?(record[field], changes[field]["to"]) }
      if drifted.any?
        return @conflicts << "Can't undo: #{label(row.auditable_type, record.id, row)} no longer holds the changed #{drifted.join(', ')}"
      end

      note_touched(record) # the type before the undo: a retype into part_of syncs the child back out
      record.assign_attributes(changes.transform_values { |change| change["from"] })
      # A relation type comes back as it was stored (a relation_retype kept as relates_to restores
      # its variant), not canonicalized again, and a replacement link as it was (restoring_link).
      record.keep_stored_type = record.restoring_link = true if record.is_a?(MemoryRelation)
      # The undo of a lifecycle repair writes back the inconsistent state it fixed, as it was.
      record.restoring_audited_state = true if record.is_a?(MemoryObservation) && lifecycle_repair?
      @effects.reembed!(record) if record.respond_to?(:embedded_at) && (record.changed & model::EMBEDDING_FIELDS).any?
      record.save!
      note_touched(record)
    end

    # Relation deletes reach here, assignment and link deletes (R4-1a, restore_removable), and since 1.103.0 an entity's
    # with its facts' (EntityRestore); a fact deleted on its own makes the set not undoable.
    # The relation comes back with its stored type as it was (keep_stored_type): canonicalizing it
    # on the way back would turn the variant a relation_retype apply deleted into a second copy of
    # the edge that replaced it (R1a). Its replacement link comes back as it was, or NULL when that
    # relation is gone (restoring_link).
    def invert_delete(model, row)
      attrs = row.changed_fields.to_h
      return restore_removable(model, attrs) if REMOVABLE.key?(row.auditable_type)
      return @conflicts.concat(@restore.entity(attrs)) if model == MemoryEntity
      return @conflicts.concat(@restore.fact(attrs)) if model == MemoryObservation

      restore_relation(attrs.slice(*MemoryRelation.column_names))
    end

    def restore_relation(attrs)
      return if @restore.refused?(attrs["from_entity_id"], attrs["to_entity_id"])

      problem = relation_restore_problem(attrs)
      return @conflicts << "Can't re-create relation ##{attrs['id']} (#{attrs['relation_type']}): #{problem}" if problem

      relation = MemoryRelation.create!(attrs) { |record| record.keep_stored_type = record.restoring_link = true }
      @restore.relation(attrs)
      note_touched(relation)
    end

    # The undo brought an entity back: undoing that would be a delete with nothing saved, so it isn't offered.
    def finish_entity_restore
      @restore.finish { |model, attrs| restore_removable(model, attrs) }
      @context.not_undoable!("entity_restored")
    end

    # 1.86.0: the set applied (or undid, or redid) a lifecycle_corruption review row. Such a row is
    # applied one by one (never bulk or group), so the set touches only that row's observation.
    # @return [Boolean]
    def lifecycle_repair?
      return @lifecycle_repair if defined?(@lifecycle_repair)

      row_ids = @change_set.section(:review_rows).filter_map { |entry| entry["id"] }
      @lifecycle_repair = row_ids.any? && MaintenanceReportRow.where(id: row_ids, kind: "lifecycle_corruption").exists?
    end

    # R4-1a: an assignment or a link comes back with its id, unless its fact or entity is gone or its pair is held
    # again (a later pass, the operator, an agent or an import gave it since): then it is skipped, never a conflict.
    def restore_removable(model, attrs)
      attrs = attrs.slice(*model.column_names)
      pair = attrs.slice(*REMOVABLE.fetch(model.name))
      present = pair.except("topic_label_id").compact.all? do |column, id|
        (column == "memory_entity_id" ? MemoryEntity : MemoryObservation).exists?(id: id)
      end
      return skip_removable(model.name) if !present || model.exists?(id: attrs["id"]) || model.exists?(pair)

      model.create!(attrs)
    end

    def skip_removable(type)
      (@skipped_removable ||= Hash.new(0))[type] += 1
    end

    def note_skipped_removable
      @skipped_removable&.each do |type, count|
        @effects.skipped << "#{count} #{type.underscore.humanize(capitalize: false).pluralize(count)} changed since"
      end
    end

    def relation_restore_problem(attrs)
      return "its id is taken" if MemoryRelation.exists?(id: attrs["id"])
      ends = attrs.values_at("from_entity_id", "to_entity_id")
      gone = (ends - MemoryEntity.where(id: ends).ids).first
      return gone_entity(gone) if gone
      if MemoryRelation.exists?(attrs.slice("from_entity_id", "to_entity_id", "relation_type"))
        return "the same relation exists again"
      end
      return "it would create a part_of cycle" if MemoryRelation.reads_as_part_of?(attrs["relation_type"]) &&
                                                  RelationSemantics.would_create_cycle?(attrs["from_entity_id"], attrs["to_entity_id"])

      nil
    end

    # @return [String] what became of an entity a relation needs, and which change to undo first when one can be
    def gone_entity(id)
      deletion = AuditLog.where(auditable_type: "MemoryEntity", auditable_id: id, action: "delete").order(:id).last
      name = deletion&.changed_fields.to_h["name"]
      gone = "entity #{"'#{name}' " if name}##{id} is gone"
      later = deletion&.change_set
      later&.undoable? ? "#{gone}, removed by change #{later.uuid} (#{later.kind}); undo #{later.uuid} first" : gone
    end

    def in_use?(entity)
      entity.memory_observations.exists? ||
        MemoryRelation.where(from_entity_id: entity.id).or(MemoryRelation.where(to_entity_id: entity.id)).exists?
    end

    # Values come back from JSON (times at millisecond precision): compare in that form.
    def same_value?(current, stored)
      current.as_json == stored
    end

    def note_touched(record)
      case record
      when MemoryEntity then @effects.entity_ids << record.id
      when MemoryObservation then @effects.entity_ids.merge([ record.memory_entity_id, record.memory_entity_id_before_last_save ].compact)
      when MemoryRelation
        # A parked reference stub isn't owned by its parent (ProjectMembership::OWNED_EDGE_SQL): it stays global.
        owned = MemoryRelation.reads_as_part_of?(record.relation_type) && record.properties.to_h["reference_stub"].to_s != "true"
        @effects.part_of_entity_ids << record.from_entity_id if owned
      end
    end

    def sync_memberships
      @effects.part_of_entity_ids.each do |entity_id|
        entity = MemoryEntity.find_by(id: entity_id)
        ProjectMembership.sync!(entity) if entity
      rescue ProjectMembership::Collision => e
        @conflicts << "Can't undo: #{e.message}"
      end
    end

    def recount_observations
      @effects.entity_ids.each do |entity_id|
        MemoryEntity.where(id: entity_id).update_all(memory_observations_count: MemoryObservation.where(memory_entity_id: entity_id).count)
      end
    end

    def label(type, id, row)
      record = MODELS[type]&.find_by(id: id)
      fields = row.respond_to?(:changed_fields) ? row.changed_fields.to_h : {}
      name = case type
      when "MemoryEntity" then record&.name || fields["name"] || fields.dig("name", "from")
      when "MemoryObservation" then (record&.content || fields["content"]).to_s.truncate(40)
      when "MemoryRelation" then relation_name(record&.attributes || fields)
      end
      name.present? ? "#{type} '#{name}'" : "#{type} ##{id}"
    end

    # @return [String, nil] "12 part_of 4"; nil for a deleted relation whose row holds only a change
    def relation_name(attrs)
      parts = attrs.values_at("from_entity_id", "relation_type", "to_entity_id")
      parts.join(" ") if parts.all? { |part| part.is_a?(String) || part.is_a?(Integer) }
    end
  end
end
