# frozen_string_literal: true

require "rails_helper"

# Steve, 2026-12-02: a relation date is a date alone (midnight UTC) or a date-time; any other value is
# refused rather than stored as no date.
RSpec.describe RelationDates do
  it "takes a date alone as midnight UTC, and a date-time as given" do
    {
      "2026-06-15" => Time.utc(2026, 6, 15),
      " 2026-06-15 " => Time.utc(2026, 6, 15),
      "2026-06-15T15:35:00Z" => Time.utc(2026, 6, 15, 15, 35),
      "2026-06-15T15:35:00+02:00" => Time.utc(2026, 6, 15, 13, 35),
      "2026-06-15T15:35" => Time.utc(2026, 6, 15, 15, 35),
      "2026-06-15 15:35:00 UTC" => Time.utc(2026, 6, 15, 15, 35),
      "2026-02-28T23:59:59.5Z" => Time.utc(2026, 2, 28, 23, 59, 59.5),
      "2026-06-15T10:00:00+14:00" => Time.utc(2026, 6, 14, 20),
      "2026-06-15T10:00:00-12" => Time.utc(2026, 6, 15, 22),
      "2026-06-15T10:00:00+0530" => Time.utc(2026, 6, 15, 4, 30)
    }.each { |value, time| expect(described_class.cast!(value, "valid_until")).to eq(time), value }
    expect(described_class.cast!(Time.utc(2026, 6, 15), "valid_until")).to eq(Time.utc(2026, 6, 15))
    expect(described_class.cast!(Date.new(2026, 6, 15), "valid_until")).to eq(Time.utc(2026, 6, 15))
  end

  it "reads a blank value as no date" do
    expect(described_class.cast!(nil, "valid_from")).to be_nil
    expect(described_class.cast!("", "valid_from")).to be_nil
  end

  it "refuses a value that isn't a date, naming the field: no roll-over, no other notation, nothing the column can't hold" do
    [ "soon", "March", "2026-13-45", "2026-02-30", "2026-06-31", "2026-166", "2026-W24-1", "15/06/2026", "June 15 2026", "20260615",
      "2026-06-15T25:00:00Z", "2026-06-15Tnoon", "2026-06-15T10:00:00+99:00", "2026-06-15T10:00:00+15:00", "2026-06-15T10:00:00+05:60", "99999-01-01", "0999-12-31",
      "9999-12-31T23:00:00-02:00", "1000-01-01T00:30:00+01:00", 1_781_481_600, { "x" => 1 }, [ "2026-06-15" ], {} ].each do |value|
      expect { described_class.cast!(value, "valid_until") }
        .to raise_error(described_class::Invalid, "valid_until must be a date (YYYY-MM-DD) or an ISO 8601 date-time"), value
    end
  end
end
