# frozen_string_literal: true

# The one writer of a relation's `status`, `ended_at` and `ended_reason` (relation lifecycle plan,
# item 2). Both operations are ordinary audited updates (Auditable): the audit row keeps the old and
# the new values, the open change set's generic undo inverts them, and `updated_at` moves (the SQL
# exchange's newer-wins reads it). Neither takes the membership lock: an ended relation is never
# part_of (item 3).
#
#   RelationLifecycle.end!(edge, reason: "SynthLib was replaced by SynthParser", valid_until: Time.utc(2026, 3, 31))
#   # => true (false: it was ended already, nothing written)
#   RelationLifecycle.reactivate!(edge)
#   # => { ended_at: <Time>, ended_reason: "SynthLib was replaced by SynthParser", valid_until: <Time> } (nil: it was active)
module RelationLifecycle
  # An end the lifecycle refuses: a part_of, a blank reason, a valid_until before valid_from.
  class Refused < StandardError; end

  module_function

  # Ends an active relation: `ended`, `ended_at` now, the reason (cut to the column's 255
  # characters), `valid_until` when given (else it stays as stored) and the replacement when given.
  #
  # @param relation [MemoryRelation]
  # @param reason [String] why it ended (required)
  # @param valid_until [Time, nil] when it stopped holding in the world
  # @param superseded_by [MemoryRelation, nil] the active relation of the same from and type that replaced it
  # @return [Boolean] true when it ended now, false when it was ended already (nothing written)
  # @raise [Refused] a part_of, a blank reason, or a valid_until before valid_from
  # @raise [ActiveRecord::RecordInvalid] a replacement the model refuses
  def end!(relation, reason:, valid_until: nil, superseded_by: nil)
    if MemoryRelation.part_of_type?(relation.relation_type)
      raise Refused, "relation ##{relation.id} is #{relation.relation_type}: a part_of is never ended; move the entity instead"
    end
    raise Refused, "a reason is required to end relation ##{relation.id}" if reason.blank?
    return false if relation.ended?
    if valid_until && relation.valid_from && valid_until < relation.valid_from
      raise Refused, "valid_until must be on or after the relation's valid_from (#{relation.valid_from.iso8601})"
    end

    relation.status = MemoryRelation::ENDED_STATUS
    relation.ended_at = Time.current
    relation.ended_reason = reason.to_s.squish.truncate(255)
    relation.valid_until = valid_until if valid_until
    relation.superseded_by = superseded_by if superseded_by
    relation.save!
    true
  end

  # Reactivates an ended relation: `active`, no end and no replacement; `valid_until` takes the
  # write's value (else it is cleared), `valid_from` takes the write's value when given (else it is
  # kept). One row holds one period: the audit row keeps the earlier one.
  #
  # @param relation [MemoryRelation]
  # @param valid_from [Time, nil]
  # @param valid_until [Time, nil]
  # @return [Hash{Symbol => Object}, nil] the end it undid (`ended_at`, `ended_reason`, `valid_until`),
  #   nil when the relation was active (nothing written)
  # @raise [ActiveRecord::RecordInvalid] a valid_until before valid_from
  def reactivate!(relation, valid_from: nil, valid_until: nil)
    return nil if relation.active?

    undone = { ended_at: relation.ended_at, ended_reason: relation.ended_reason, valid_until: relation.valid_until }
    relation.assign_attributes(status: MemoryRelation::ACTIVE_STATUS, ended_at: nil, ended_reason: nil,
                               superseded_by_id: nil, valid_until: valid_until)
    relation.valid_from = valid_from if valid_from
    relation.save!
    undone
  end
end
