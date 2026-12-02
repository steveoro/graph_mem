# frozen_string_literal: true

class ExploreEdits
  # Add and remove relations from the canvas (drag menu, edge menu) and the panel; since R2-3 (the
  # relation lifecycle) also end and reactivate them from the panel. Adding an ended relation again
  # reactivates it (graph_write's rule), with the dates the dialog gives.
  module Relations
    UNKNOWN_RELATION_TYPE = "Pick a relation type from the list."
    DUPLICATE_RELATION = "That relation already exists."
    REASON_REQUIRED = "Say why the relation ended."
    BAD_DATE = "Dates are days, as YYYY-MM-DD."

    # @param from [MemoryEntity]
    # @param to [MemoryEntity]
    # @param relation_type [String] one of GraphVocabulary::RELATION_TYPES
    # @param valid_from [String, nil] YYYY-MM-DD: when it started to hold (optional)
    # @param valid_until [String, nil] YYYY-MM-DD: when it stops holding (optional)
    # @return [Hash]
    def add_relation(from, to, relation_type, valid_from: nil, valid_until: nil)
      relation_type = relation_type.to_s
      return refused(UNKNOWN_RELATION_TYPE) unless GraphVocabulary::RELATION_TYPES.include?(relation_type)
      # A part_of edge from a root would put it under a parent: the same as a move.
      return refused(ROOT_MOVE) if relation_type == "part_of" && project_root?(from)

      existing = MemoryRelation.find_by(from_entity_id: from.id, to_entity_id: to.id, relation_type: relation_type)
      return refused(DUPLICATE_RELATION) if existing&.active?

      dates = { valid_from: day(valid_from), valid_until: day(valid_until) }.compact
      RelationSemantics.validate_create!(from_entity_id: from.id, to_entity_id: to.id, relation_type: relation_type) unless existing
      label = "#{from.name} #{relation_type} #{to.name}"
      record(existing ? "explore.relation_reactivate" : "explore.relation_add", from, "#{existing ? 'reactivated' : 'added'} '#{label}'") do
        GraphWriteService.execute_one("create_relation", { from_entity_id: from.id, to_entity_id: to.id, relation_type: relation_type, **dates })
        done(existing ? "Reactivated '#{label}' (it had ended: #{existing.ended_reason})." : "Added '#{label}'.", from, changed: [ from.id, to.id ])
      end
    rescue Date::Error
      refused(BAD_DATE)
    rescue RelationSemantics::ValidationError => e
      refused(e.message)
    rescue ActiveRecord::RecordNotUnique
      refused(DUPLICATE_RELATION)
    end

    # Ends an active relation (RelationLifecycle.end!): it stays as history, hidden from default reads.
    #
    # @param relation [MemoryRelation]
    # @param reason [String] why it ended (required)
    # @param valid_until [String, nil] YYYY-MM-DD: when it stopped holding (optional)
    # @return [Hash]
    def end_relation(relation, reason:, valid_until: nil)
      label = relation_label(relation)
      return refused("'#{label}' is already ended.") if relation.ended?
      return refused(REASON_REQUIRED) if reason.blank?

      until_time = day(valid_until)
      record("explore.relation_end", relation.from_entity, "ended '#{label}'") do
        RelationLifecycle.end!(relation, reason: reason, valid_until: until_time)
        done("Ended '#{label}'.", relation.from_entity, changed: [ relation.from_entity_id, relation.to_entity_id ])
      end
    rescue Date::Error
      refused(BAD_DATE)
    rescue RelationLifecycle::Refused => e
      refused(e.message)
    end

    # Makes an ended relation active again (RelationLifecycle.reactivate!): no end, no valid_until.
    #
    # @param relation [MemoryRelation]
    # @return [Hash]
    def reactivate_relation(relation)
      label = relation_label(relation)
      return refused("'#{label}' is active.") if relation.active?

      record("explore.relation_reactivate", relation.from_entity, "reactivated '#{label}'") do
        RelationLifecycle.reactivate!(relation)
        done("Reactivated '#{label}'.", relation.from_entity, changed: [ relation.from_entity_id, relation.to_entity_id ])
      end
    end

    # Undo re-creates the relation with its original id (the audit row's snapshot).
    #
    # @param relation [MemoryRelation]
    # @return [Hash]
    def remove_relation(relation)
      from = relation.from_entity
      to = relation.to_entity
      label = "#{from.name} #{relation.relation_type} #{to.name}"
      record("explore.relation_remove", from, "removed '#{label}'") do
        GraphDeleteService.execute_one("delete_relation", { relation_id: relation.id })
        done("Removed '#{label}'.", from, changed: [ from.id, to.id ])
      end
    end

    private

    def relation_label(relation) = "#{relation.from_entity.name} #{relation.relation_type} #{relation.to_entity.name}"

    # @return [ActiveSupport::TimeWithZone, nil] the day's start; nil when blank
    # @raise [Date::Error] not a YYYY-MM-DD day, or a year the column can't hold (RelationDates::YEARS)
    def day(value)
      return if value.blank?

      date = Date.iso8601(value.to_s)
      raise Date::Error, "year out of range" unless RelationDates::YEARS.cover?(date.year)

      date.in_time_zone
    end
  end
end
