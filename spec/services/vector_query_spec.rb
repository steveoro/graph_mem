# frozen_string_literal: true

require "rails_helper"

RSpec.describe VectorQuery do
  describe ".literal" do
    it "packs the vector as little-endian float32 in an SQL hex literal" do
      expect(described_class.literal([ 1.0, -2.5, 0 ])).to eq("x'0000803f000020c000000000'")
    end

    it "refuses an element that isn't a number" do
      expect { described_class.literal([ 1.0, "1); DROP TABLE x; --" ]) }.to raise_error(TypeError)
    end
  end
end
