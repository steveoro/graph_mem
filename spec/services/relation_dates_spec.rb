# frozen_string_literal: true

require "rails_helper"

# Steve, 2026-12-02: a relation date is a date alone (midnight UTC) or a date-time; any other value is
# refused rather than stored as no date.
RSpec.describe RelationDates do
  it "takes a date alone as midnight UTC, and a date-time as given" do
    expect(described_class.cast!("2026-06-15", "valid_until")).to eq(Time.utc(2026, 6, 15))
    expect(described_class.cast!("2026-06-15T15:35:00Z", "valid_until")).to eq(Time.utc(2026, 6, 15, 15, 35))
    expect(described_class.cast!("2026-06-15 15:35:00 UTC", "valid_until")).to eq(Time.utc(2026, 6, 15, 15, 35))
    expect(described_class.cast!(Time.utc(2026, 6, 15), "valid_until")).to eq(Time.utc(2026, 6, 15))
  end

  it "reads a blank value as no date" do
    expect(described_class.cast!(nil, "valid_from")).to be_nil
    expect(described_class.cast!("", "valid_from")).to be_nil
  end

  it "refuses a value that isn't a date, naming the field" do
    %w[soon March 2026-13-45].each do |value|
      expect { described_class.cast!(value, "valid_until") }
        .to raise_error(described_class::Invalid, "valid_until must be a date (YYYY-MM-DD) or an ISO 8601 date-time"), value
    end
  end
end
