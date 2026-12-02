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

  describe ".ann_k" do
    it "is max(limit × 4, 100) plus the rows the outer filter drops, at most 1,000" do
      expect(described_class.ann_k(10)).to eq(100)
      expect(described_class.ann_k(40)).to eq(160)
      expect(described_class.ann_k(40, dropped: 55)).to eq(215)
      expect(described_class.ann_k(200, dropped: 300)).to eq(1_000)
    end

    it "never asks for fewer rows than the limit" do
      expect(described_class.ann_k(1_500)).to eq(1_500)
    end
  end

  describe ".nearest_sql" do
    it "orders the whole table by the distance alias, with no WHERE, so MariaDB can read the VECTOR KEY" do
      expect(described_class.nearest_sql(:memory_observations, "x'00'", k: 160))
        .to eq("SELECT id, VEC_DISTANCE_COSINE(embedding, x'00') AS vec_distance FROM memory_observations ORDER BY vec_distance LIMIT 160")
    end

    it "takes only a table with a vector index" do
      expect { described_class.nearest_sql("users; --", "x'00'", k: 1) }.to raise_error(ArgumentError, /no vector index/)
    end
  end

  describe ".capped_count" do
    it "counts up to MAX_K" do
      relation = MemoryEntity.where(name: "SynthNoSuchEntity")
      expect(described_class.capped_count(relation)).to eq(0)
      stub_const("VectorQuery::MAX_K", 2)
      3.times { |index| MemoryEntity.create!(name: "SynthCapped#{index}", entity_type: "Component") }
      expect(described_class.capped_count(MemoryEntity.where("name LIKE 'SynthCapped%'"))).to eq(2)
    end
  end
end
