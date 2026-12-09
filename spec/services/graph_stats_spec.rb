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

  describe "#relation_type_counts" do
    it "counts active and ended per type, most first, then by name" do
      a = entity("SynthA")
      b = entity("SynthB")
      c = entity("SynthC")
      MemoryRelation.create!(from_entity: a, to_entity: b, relation_type: "uses")
      MemoryRelation.create!(from_entity: a, to_entity: c, relation_type: "uses", status: "ended", ended_at: Time.current, ended_reason: "SynthReason")
      MemoryRelation.create!(from_entity: b, to_entity: c, relation_type: "calls")
      MemoryRelation.create!(from_entity: c, to_entity: a, relation_type: "affects")

      expect(stats.relation_type_counts).to eq([
        { relation_type: "uses", active: 1, ended: 1 },
        { relation_type: "affects", active: 1, ended: 0 },
        { relation_type: "calls", active: 1, ended: 0 }
      ])
    end

    it "is empty without relations" do
      expect(stats.relation_type_counts).to eq([])
    end
  end

  describe "#fact_status_mix" do
    it "has a count for every status, zeros included" do
      expect(stats.fact_status_mix).to eq("active" => 0, "obsolete" => 0, "superseded" => 0)

      widget = entity("SynthWidget")
      MemoryObservation.create!(memory_entity: widget, content: "SynthFact one")
      MemoryObservation.create!(memory_entity: widget, content: "SynthFact two")
      MemoryObservation.create!(memory_entity: widget, content: "SynthFact three", status: "obsolete", obsoleted_at: Time.current)

      expect(stats.fact_status_mix).to eq("active" => 2, "obsolete" => 1, "superseded" => 0)
      expect(stats.fact_status_mix.keys).to eq(MemoryObservation::STATUSES)
    end
  end

  describe "#per_project" do
    let!(:alpha) { entity("SynthAlpha", "Project") }
    let!(:beta) { entity("SynthBeta", "Project") }
    let!(:alpha_widget) { fs_member!(alpha, "SynthWidget") }
    let!(:alpha_gadget) { fs_member!(alpha, "SynthGadget") }
    let!(:beta_widget) { fs_member!(beta, "SynthWidget") }
    let!(:loose) { entity("SynthLoose") }

    def row(id) = stats.per_project.find { |entry| entry[:id] == id }

    before do
      MemoryObservation.create!(memory_entity: alpha, content: "SynthFact root")
      MemoryObservation.create!(memory_entity: alpha_widget, content: "SynthFact one")
      MemoryObservation.create!(memory_entity: alpha_widget, content: "SynthFact old", status: "obsolete", obsoleted_at: Time.current)
      MemoryObservation.create!(memory_entity: beta_widget, content: "SynthFact two")
      MemoryObservation.create!(memory_entity: loose, content: "SynthFact loose")
      MemoryRelation.create!(from_entity: alpha_widget, to_entity: alpha_gadget, relation_type: "uses")
      MemoryRelation.create!(from_entity: alpha_widget, to_entity: beta_widget, relation_type: "uses")
      MemoryRelation.create!(from_entity: beta_widget, to_entity: loose, relation_type: "uses")
      MemoryRelation.create!(from_entity: alpha_gadget, to_entity: loose, relation_type: "affects", status: "ended",
                             ended_at: Time.current, ended_reason: "SynthReason")
    end

    it "has a row per Project root plus Global, counting a root in its own project" do
      expect(stats.per_project).to eq([
        { id: alpha.id, name: "SynthAlpha", entities: 3, active_facts: 2, active_relations: 4 },
        { id: beta.id, name: "SynthBeta", entities: 2, active_facts: 1, active_relations: 3 },
        { id: nil, name: nil, entities: 1, active_facts: 1, active_relations: 1 }
      ])
    end

    it "counts a relation between two projects in both, and an ended one in none" do
      expect(row(alpha.id)[:active_relations]).to eq(4) # two part_of, widget-gadget, widget-beta widget
      expect(row(beta.id)[:active_relations]).to eq(3)  # part_of, widget-beta widget, beta widget-loose
      expect(row(nil)[:active_relations]).to eq(1)      # beta widget-loose; the ended one doesn't count
      expect(stats.per_project.sum { |entry| entry[:active_relations] }).to be > MemoryRelation.active.count
    end

    it "keeps the Global row, empty, when every entity has a project" do
      loose.destroy!

      expect(row(nil)).to eq(id: nil, name: nil, entities: 0, active_facts: 0, active_relations: 0)
    end

    it "orders by entities, then name, Global last among equals" do
      entity("SynthZebra", "Project")
      entity("SynthAardvark", "Project")

      names = stats.per_project.map { |entry| entry[:name] }
      expect(names.first(2)).to eq(%w[SynthAlpha SynthBeta])
      expect(names.last(3)).to eq([ "SynthAardvark", "SynthZebra", nil ])
    end

    it "reads the same few queries however many projects there are" do
      count = lambda do
        queries = 0
        counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { described_class.new.per_project }
        queries
      end
      before_count = count.call
      5.times { |i| entity("SynthExtra#{i}", "Project") }

      expect(count.call).to eq(before_count)
    end
  end
end
