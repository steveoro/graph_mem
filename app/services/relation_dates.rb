# frozen_string_literal: true

# The one rule for a relation's dates (`valid_from`, `valid_until`) on every write path (Steve,
# 2026-12-02): a date alone ("2026-06-15", midnight UTC) or a date-time ("2026-06-15T15:35:00Z", or any
# form Rails reads as one) is taken; any other value ("soon") is refused, never stored as no date. A
# blank value means no date. Used by graph_write's create_relation and reactivation, graph_delete's
# end_relation and the REST relation endpoints; Explore's date fields send days only.
#
#   RelationDates.cast!("2026-06-15", "valid_until") # => Mon, 15 Jun 2026 00:00:00 UTC +00:00
#   RelationDates.cast!("", "valid_until")           # => nil
#   RelationDates.cast!("soon", "valid_until")       # raises RelationDates::Invalid
module RelationDates
  # A value that isn't a date; the message names the field.
  class Invalid < ArgumentError; end

  TYPE = ActiveModel::Type::DateTime.new

  module_function

  # @param value [String, Time, nil]
  # @param name [String, Symbol] the field, for the message
  # @return [ActiveSupport::TimeWithZone, nil] nil for a blank value
  # @raise [Invalid] when the value is present but isn't a date
  def cast!(value, name)
    return nil if value.blank?

    TYPE.cast(value) || raise(Invalid, "#{name} must be a date (YYYY-MM-DD) or an ISO 8601 date-time")
  end
end
