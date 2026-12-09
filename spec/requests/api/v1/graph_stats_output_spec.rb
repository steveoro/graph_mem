# frozen_string_literal: true

require "rails_helper"

# Pins, byte for byte, what the get_graph_stats tool and GET /api/v1/maintenance/stats answer on a fixed
# synthetic graph at a frozen time: key order, ordering of every list, timestamp format. Both read the
# same numbers through GraphStats, so this is the guard that the output didn't move when they shared it.
#
# The graph has no ties in any ordering that the output depends on (entity types, degrees, update times,
# report times), so the expected text doesn't rest on how the database orders equal rows.
RSpec.describe "Graph stats output", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:now) { Time.utc(2026, 3, 1, 12, 0, 0) }
  let(:graph) { {} }

  # 1 hub (degree 101), 9 spines (degrees 2..10), 137 leaves, 2 projects, 3 tasks, 4 components; one ended
  # relation, two entities with neither facts nor relations, three facts, four maintenance reports.
  before do
    travel_to(now)
    EmbeddingService.suppress_inline_embeddings { build_graph }
  end

  after { travel_back }

  def build_graph
    hub = MemoryEntity.create!(name: "SynthHub", entity_type: "Hub")
    spines = (1..9).map { |k| MemoryEntity.create!(name: "SynthSpine#{k}", entity_type: "Spine") }
    leaf_ids = insert_leaves((1..9).sum { |k| k } + 92)
    spine_leaf_ids = leaf_ids.first(45)
    target_ids = leaf_ids.last(92)

    relation_rows = spines.map { |spine| edge(hub.id, spine.id) } + target_ids.map { |id| edge(hub.id, id) }
    cursor = 0
    spines.each_with_index do |spine, index|
      spine_leaf_ids[cursor, index + 1].each { |id| relation_rows << edge(spine.id, id) }
      cursor += index + 1
    end
    MemoryRelation.insert_all!(relation_rows)

    project = MemoryEntity.create!(name: "SynthProject", entity_type: "Project")
    project_two = MemoryEntity.create!(name: "SynthProjectTwo", entity_type: "Project")
    orphan = MemoryEntity.create!(name: "SynthOrphan", entity_type: "Task")
    task_a = MemoryEntity.create!(name: "SynthTaskA", entity_type: "Task")
    task_b = MemoryEntity.create!(name: "SynthTaskB", entity_type: "Task")
    components = (1..4).map { |k| MemoryEntity.create!(name: "SynthComponent#{k}", entity_type: "Component") }

    MemoryObservation.create!(memory_entity: project, content: "SynthFact one")
    MemoryObservation.create!(memory_entity: project, content: "SynthFact two")
    MemoryObservation.create!(memory_entity: task_a, content: "SynthFact three")
    MemoryRelation.create!(from_entity: project, to_entity: task_a, relation_type: "depends_on")
    MemoryRelation.create!(from_entity: task_b, to_entity: components[0], relation_type: "uses")
    MemoryRelation.create!(from_entity: components[1], to_entity: components[2], relation_type: "uses",
                           status: "ended", ended_at: now, ended_reason: "SynthReason")
    MemoryObservation.create!(memory_entity: components[3], content: "SynthFact four")

    stamp_updates([ hub, project, task_a, components[0], components[1], components[2], task_b, orphan, project_two,
                    spines[8], spines[7], spines[6], components[3] ])
    create_reports
  end

  def insert_leaves(count)
    rows = Array.new(count) { |i| { name: "SynthLeaf#{i}", entity_type: "Leaf", created_at: now, updated_at: now - (i + 1).hours } }
    MemoryEntity.insert_all!(rows)
    MemoryEntity.where(entity_type: "Leaf").order(:id).pluck(:id)
  end

  def edge(from_id, to_id)
    { from_entity_id: from_id, to_entity_id: to_id, relation_type: "calls", created_at: now, updated_at: now }
  end

  # The first ten of the list are the newest, one minute apart; everything else is older.
  def stamp_updates(newest_first)
    MemoryEntity.where.not(id: newest_first.map(&:id)).where(updated_at: now).update_all(updated_at: now - 30.days)
    newest_first.each_with_index { |entity, index| entity.update_columns(updated_at: now - index.minutes) }
  end

  def create_reports
    MaintenanceReport.create!(report_type: "orphans", data: { count: 1, entities: [] }, created_at: now - 3.hours)
    MaintenanceReport.create!(report_type: "orphans", data: { count: 2, entities: [] }, created_at: now - 1.hour)
    MaintenanceReport.create!(report_type: "compaction_review", data: { count: 5 }, created_at: now - 2.hours)
    MaintenanceReport.create!(report_type: "scan_review", data: {}, created_at: now - 5.hours)
  end

  def ids = MemoryEntity.where(name: %w[SynthHub SynthSpine9 SynthSpine8 SynthSpine7 SynthSpine6 SynthSpine5 SynthSpine4
                                       SynthSpine3 SynthSpine2 SynthSpine1 SynthProject SynthTaskA SynthComponent1
                                       SynthComponent2 SynthComponent3 SynthTaskB SynthOrphan SynthProjectTwo SynthComponent4])
                         .pluck(:name, :id).to_h

  def iso(offset) = (now - offset).iso8601

  def expected_stats
    id = ids
    degrees = [ [ "SynthHub", 101 ] ] + (1..9).to_a.reverse.map { |k| [ "SynthSpine#{k}", k + 1 ] }
    connected = degrees.map { |name, count| { id: id[name], name: name, entity_type: name == "SynthHub" ? "Hub" : "Spine", relation_count: count } }
    newest = [ "SynthHub", "SynthProject", "SynthTaskA", "SynthComponent1", "SynthComponent2", "SynthComponent3", "SynthTaskB",
               "SynthOrphan", "SynthProjectTwo", "SynthSpine9" ]
    types = { "SynthProject" => "Project", "SynthProjectTwo" => "Project", "SynthHub" => "Hub", "SynthSpine9" => "Spine",
              "SynthTaskA" => "Task", "SynthTaskB" => "Task", "SynthOrphan" => "Task", "SynthComponent1" => "Component",
              "SynthComponent2" => "Component", "SynthComponent3" => "Component" }
    {
      totals: { entities: 156, observations: 4, relations: 101 + 45 + 3, ended_relations: 1, audit_logs: AuditLog.count },
      entity_type_distribution: { "Leaf" => 137, "Spine" => 9, "Component" => 4, "Task" => 3, "Project" => 2, "Hub" => 1 },
      orphan_count: 2,
      most_connected: connected,
      god_nodes: [ connected.first ],
      god_node_count: 1,
      recently_updated: newest.each_with_index.map do |name, index|
        { id: id[name], name: name, entity_type: types.fetch(name), updated_at: iso(index.minutes) }
      end
    }
  end

  it "keeps the get_graph_stats tool's JSON exactly" do
    latest = {
      "orphans" => { created_at: iso(1.hour), count: 2 },
      "compaction_review" => { created_at: iso(2.hours), count: 5 },
      "scan_review" => { created_at: iso(5.hours), count: nil }
    }
    expect(JSON.generate(GetGraphStatsTool.new.call)).to eq(JSON.generate(expected_stats.merge(latest_maintenance: latest)))
  end

  it "keeps GET /api/v1/maintenance/stats' JSON exactly (no latest_maintenance)" do
    get "/api/v1/maintenance/stats"

    expect(response).to have_http_status(:ok)
    expect(response.body).to eq(expected_stats.to_json)
  end
end
