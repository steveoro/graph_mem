# frozen_string_literal: true

require "rails_helper"

RSpec.describe TokenBudget do
  describe ".estimate" do
    it "estimates ~4 chars per token over the JSON form" do
      # "aaaa…" serializes to 42 chars including quotes -> ceil(42/4) = 11
      expect(described_class.estimate("a" * 40)).to eq(11)
    end
  end

  describe ".fit" do
    let(:items) { [ { v: "a" * 40 }, { v: "b" * 40 }, { v: "c" * 40 } ] }

    it "returns all items unmodified when max_tokens is nil" do
      result = described_class.fit(items, max_tokens: nil)
      expect(result.items).to eq(items)
      expect(result.truncated).to be(false)
    end

    it "packs whole items until the next would exceed the budget" do
      result = described_class.fit(items, max_tokens: described_class.estimate(items.first) * 2 + 5)
      expect(result.items.size).to eq(2)
      expect(result.truncated).to be(true)
    end

    # Each item is exactly 4 characters of JSON, 1 token, so rounding up leaves no room for the commas.
    it "counts the commas between the items" do
      result = described_class.fit([ "aa" ] * 40, max_tokens: 40)

      expect(result.truncated).to be(true)
      expect(result.estimated_tokens).to be <= 40
      expect(JSON.generate(result.items).delete_prefix("[").delete_suffix("]").length).to be <= 40 * described_class::CHARS_PER_TOKEN
    end

    it "returns everything when the budget covers all items" do
      result = described_class.fit(items, max_tokens: 1_000_000)
      expect(result.items.size).to eq(3)
      expect(result.truncated).to be(false)
    end

    it "returns an empty truncated result when the first item alone exceeds the budget" do
      result = described_class.fit(items, max_tokens: 1)
      expect(result.items).to eq([])
      expect(result.truncated).to be(true)
    end
  end

  describe ".validate_max_tokens!" do
    it "rejects hex strings, floats, scientific notation and signed strings" do
      [ "0x10", 5.7, "1e3", "+5" ].each do |bad|
        expect { described_class.validate_max_tokens!(bad) }.to raise_error(ArgumentError)
      end
    end

    it "accepts Integers and base-10 digit strings (with surrounding space)" do
      expect(described_class.validate_max_tokens!(" 7 ")).to eq(7)
      expect(described_class.validate_max_tokens!(7)).to eq(7)
      expect(described_class.validate_max_tokens!(nil)).to be_nil
    end
  end

  describe ".fit_with_envelope" do
    it "packs items into the budget left after the envelope" do
      items = [ { "a" => "x" * 40 }, { "b" => "y" * 40 } ]
      envelope = { "mode" => "summary", "results" => [], "retrieval" => { "scope" => "x" * 60 } }
      envelope_cost = described_class.estimate(envelope)

      result = described_class.fit_with_envelope(items, envelope: envelope, max_tokens: envelope_cost + 12)

      expect(result.envelope_tokens).to eq(envelope_cost)
      expect(result.items.size).to be <= 1
      expect(result.estimated_tokens + result.envelope_tokens).to be <= envelope_cost + 12
    end

    it "returns an empty truncated result when the envelope alone exceeds the budget" do
      result = described_class.fit_with_envelope(
        [ { "a" => 1 } ], envelope: { "pad" => "x" * 400 }, max_tokens: 5
      )
      expect(result.items).to eq([])
      expect(result.truncated).to be(true)
    end
  end

  # Dream State R4-3b: the reserve was a fixed 96 characters, and `search`'s hint had grown to 153.
  describe ".wrapper_reserve" do
    it "covers what ToolSuccessResponse adds around any tool's result, with and without a context" do
      ToolSuccessResponse::DEFAULT_HINTS.each_key do |tool|
        [ true, false ].each do |active|
          added, = ToolSuccessResponse.call(tool_name: tool, result: {}, context: double(active?: active))
          reserve = described_class.wrapper_reserve(context_active: active)

          expect(reserve.keys).to match_array(added.keys)
          added.each { |field, value| expect(JSON.generate(value).length).to be <= JSON.generate(reserve[field]).length, "#{tool}'s #{field}" }
        end
      end
    end
  end
end
