# frozen_string_literal: true

# The one rule for a relation's dates (`valid_from`, `valid_until`) on every write path (Steve,
# 2026-12-02): a date alone ("2026-06-15", midnight UTC) or a date-time ("2026-06-15T15:35:00Z", with an
# offset, or with no zone for UTC; a space instead of the "T" and a trailing " UTC" are taken too) is
# taken; any other value ("soon", "2026-02-30", "15/06/2026", a number) is refused, never stored as no
# date or as another day. The year, in UTC, stays within the column's range (1000-9999), and an offset
# is at most 14:59 either way (real ones run -12:00..+14:00; all within the bound are applied). A nil or blank string
# means no date. Used by graph_write's create_relation and reactivation, graph_delete's end_relation
# and the REST relation endpoints; Explore and the sweep pass times, which are taken as they are.
#
#   RelationDates.cast!("2026-06-15", "valid_until") # => Mon, 15 Jun 2026 00:00:00 UTC +00:00
#   RelationDates.cast!("", "valid_until")           # => nil
#   RelationDates.cast!("2026-02-30", "valid_until") # raises RelationDates::Invalid
module RelationDates
  # A value that isn't a date; the message names the field.
  class Invalid < ArgumentError; end

  TYPE = ActiveModel::Type::DateTime.new
  DAY = /\A(\d{4})-(\d{2})-(\d{2})/
  # An offset is at most 14:59 either way (real ones run -12:00..+14:00); an impossible one (+99:00,
  # +05:60) would be dropped by the cast.
  DATE_TIME = /\A\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d{1,9})?)?(?:Z|[+-](?:0\d|1[0-4])(?::?[0-5]\d)?| ?UTC)?\z/i
  YEARS = 1000..9999

  module_function

  # @param value [String, Time, ActiveSupport::TimeWithZone, Date, nil]
  # @param name [String, Symbol] the field, for the message
  # @return [ActiveSupport::TimeWithZone, Time, nil] nil for nil or a blank string
  # @raise [Invalid] for any other value that isn't a date or a date-time by the rule above
  def cast!(value, name)
    return nil if value.nil? || (value.is_a?(String) && value.strip.empty?)

    time =
      case value
      when ::Time, ActiveSupport::TimeWithZone, ::DateTime then value
      when ::Date then value.in_time_zone("UTC")
      when ::String then from_string(value.strip)
      end
    # The year as stored, in UTC (getutc leaves a caller's Time as it is).
    return time if time && YEARS.cover?(time.getutc.year)

    raise Invalid, "#{name} must be a date (YYYY-MM-DD) or an ISO 8601 date-time"
  end

  # A real calendar day first (no roll-over, no ordinal or week dates), then the date-time's shape.
  # @return [ActiveSupport::TimeWithZone, nil]
  def from_string(string)
    year, month, day = string.match(DAY)&.captures&.map(&:to_i)
    return nil unless year && Date.valid_date?(year, month, day)
    return ActiveSupport::TimeZone["UTC"].local(year, month, day) if string.length == 10

    TYPE.cast(string) if string.match?(DATE_TIME)
  end
end
