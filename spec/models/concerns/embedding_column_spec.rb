# frozen_string_literal: true

require "rails_helper"

# 1.98.0, step 4 of docs/plans/done/mariadb-vector-search-plan.md: default loads leave the 3 KB vector out,
# a reader that forgets fails loudly instead of reading nil, the explicit reads return the stored
# bytes, an INSERT still gets the zero-vector placeholder, and the JSON doesn't change.
RSpec.describe EmbeddingColumn do
  include_context "zero-vector placeholders"

  let(:entity) { assign_test_embedding!(MemoryEntity.create!(name: "SynthEntity1", entity_type: "Task"), 0.6, 0.8) }
  let(:observation) { MemoryObservation.create!(memory_entity: entity, content: "SynthFact1") }

  # @return [Array<String>] the SQL the block ran, schema queries left out
  def statements(&block)
    sql = []
    callback = ->(*, payload) { sql << payload[:sql].to_s unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
    sql
  end

  # A statement that reads the vector: names the column, or selects a table's every column.
  def reads_vector?(sql) = sql.match?(/\bembedding\b|\.\*|SELECT \*/i)

  it "is included by both vector models" do
    expect([ MemoryEntity, MemoryObservation ]).to all(satisfy { |model| model.include?(described_class) && model.ignored_columns.include?("embedding") })
  end

  describe "default loads" do
    it "never select the vector" do
      observation
      loads = {
        "find" => -> { MemoryEntity.find(entity.id) },
        "where.to_a" => -> { MemoryEntity.where(entity_type: "Task").to_a },
        "find_each" => -> { MemoryEntity.where(id: entity.id).find_each.to_a },
        "has_many" => -> { MemoryEntity.find(entity.id).memory_observations.to_a },
        "scoped has_many" => -> { MemoryEntity.find(entity.id).active_memory_observations.to_a },
        "preload" => -> { MemoryEntity.includes(:memory_observations).where(id: entity.id).to_a },
        "belongs_to" => -> { MemoryObservation.find(observation.id).memory_entity },
        "reload" => -> { entity.reload && observation.reload },
        "lock!" => -> { MemoryEntity.transaction { entity.lock! } }
      }

      loads.each do |label, load|
        selects = statements(&load).grep(/\ASELECT/i)
        expect(selects).not_to be_empty, label
        expect(selects.select { |sql| reads_vector?(sql) }).to be_empty, "#{label} read the vector"
      end
    end

    it "serialize as the full row did (as_json always left the vector out)" do
      { MemoryEntity => entity, MemoryObservation => observation }.each do |model, record|
        full_row = model.select("#{model.table_name}.*").find(record.id)

        expect(full_row[:embedding].bytesize).to eq(768 * 4)
        expect(model.find(record.id).as_json).to eq(full_row.as_json)
      end
    end
  end

  describe "a reader that forgets" do
    it "fails loudly instead of reading nil" do
      [ MemoryEntity.find(entity.id), MemoryObservation.find(observation.id) ].each do |record|
        expect { record.embedding }.to raise_error(NoMethodError, /embedding/)
        expect { record[:embedding] }.to raise_error(ActiveModel::MissingAttributeError, /stored_vector\(id\) or pluck\(:embedding\)/)
        expect { record.read_attribute("embedding") }.to raise_error(ActiveModel::MissingAttributeError)
        expect(record[:embedded_at]).to eq(record.embedded_at)
      end
      expect { MemoryEntity.new(name: "SynthEntity2", entity_type: "Task", embedding: "x") }.to raise_error(ActiveModel::UnknownAttributeError)
    end
  end

  describe "explicit reads" do
    it "return the stored float32 bytes" do
      vector = MemoryEntity.stored_vector(entity.id)

      expect(vector.size).to eq(768)
      expect(vector.first(2)).to contain_exactly(be_within(1e-6).of(0.6), be_within(1e-6).of(0.8))
      expect(vector.drop(2)).to all(eq(0.0))
      expect(MemoryEntity.where(id: entity.id).pluck(:id, :embedding)).to eq([ [ entity.id, vector.pack("e*") ] ])
      expect(MemoryEntity.select("memory_entities.*").find(entity.id).embedding).to eq(vector.pack("e*"))
      expect(MemoryEntity.stored_vector(MemoryEntity.maximum(:id) + 1)).to be_nil
    end

    it "read an unembedded row's zero-vector placeholder" do
      pending_fact = unembedded { MemoryObservation.create!(memory_entity: entity, content: "SynthFact2") }

      expect(MemoryObservation.stored_vector(pending_fact.id)).to eq(Array.new(768, 0.0))
    end
  end

  describe "an INSERT" do
    it "leaves the column out, and the row still gets the zero-vector placeholder" do
      created = nil
      inserts = statements { created = unembedded { [ MemoryEntity.create!(name: "SynthEntity3", entity_type: "Task") ] } }.grep(/\AINSERT INTO `memory_entities`/)
      inserts += statements { unembedded { MemoryObservation.create!(memory_entity: created.first, content: "SynthFact3") } }.grep(/\AINSERT INTO `memory_observations`/)

      expect(inserts.size).to eq(2)
      expect(inserts).to all(satisfy { |sql| !sql.include?("embedding") })
    end
  end
end
