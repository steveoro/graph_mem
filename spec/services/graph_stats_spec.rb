# frozen_string_literal: true

require "rails_helper"

RSpec.describe GraphStats do
  subject(:stats) { described_class.new }

  def entity(name, type = "Component") = MemoryEntity.create!(name: name, entity_type: type)

  def hub_with(degree)
    EmbeddingService.suppress_inline_embeddings do
      hub = entity("SynthHub#{SecureRandom.hex(3)}", "Hub")
      rows = Array.new(degree) { |i| { name: "SynthTarget#{hub.id}-#{i}", entity_type: "Leaf", created_at: Time.current, updated_at: Time.current } }
      MemoryEntity.insert_all!(rows)
      MemoryRelation.insert_all!(MemoryEntity.where(name: rows.map { |row| row[:name] }).pluck(:id).map do |id|
        { from_entity_id: hub.id, to_entity_id: id, relation_type: "calls", created_at: Time.current, updated_at: Time.current }
      end)
      hub
    end
  end

  it "keeps the god node threshold in one place, for the tool's readers too" do
    expect(described_class::GOD_NODE_DEGREE_THRESHOLD).to eq(100)
    expect(GetGraphStatsTool::GOD_NODE_DEGREE_THRESHOLD).to eq(described_class::GOD_NODE_DEGREE_THRESHOLD)
  end

  it "counts totals, ended relations included" do
    a = entity("SynthA")
    b = entity("SynthB")
    MemoryRelation.create!(from_entity: a, to_entity: b, relation_type: "uses", status: "ended", ended_at: Time.current, ended_reason: "SynthReason")

    expect(stats.totals).to include(entities: 2, observations: 0, relations: 1, ended_relations: 1)
  end

  it "reads the degrees once per instance" do
    hub = hub_with(101)
    allow(MemoryRelation).to receive(:group).and_call_original

    stats.most_connected
    stats.god_nodes
    stats.god_node_count

    expect(MemoryRelation).to have_received(:group).twice
    expect(stats.god_nodes.map { |row| row[:id] }).to eq([ hub.id ])
    expect(stats.god_node_count).to eq(1)
  end

  it "has a god node only above the threshold" do
    hub_with(described_class::GOD_NODE_DEGREE_THRESHOLD)

    expect(stats.god_nodes).to eq([])
    expect(stats.god_node_count).to eq(0)
  end
end
