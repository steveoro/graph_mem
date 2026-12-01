# frozen_string_literal: true

require "rails_helper"

# R2-2 (docs/plans/done/relation-lifecycle-plan.md, items 4 and 6): what MCP reads of an ended relation.
# Hidden by default; `include_ended` on traverse_graph and get_entities; no parameter elsewhere. The
# payload keys appear only on an ended or dated relation; get_entities caps relations per entity.
RSpec.describe "Ended relations over MCP" do
  let!(:app_root) { fs_project!("SynthApp") }
  let!(:lib) { MemoryEntity.create!(name: "SynthLib", entity_type: "Library") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Library") }
  let!(:old_edge) { MemoryRelation.create!(from_entity: app_root, to_entity: lib, relation_type: "depends_on") }
  let!(:new_edge) { MemoryRelation.create!(from_entity: app_root, to_entity: parser, relation_type: "depends_on") }
  let(:march) { Time.utc(2026, 3, 31) }

  before { RelationLifecycle.end!(old_edge, reason: "SynthLib was replaced by SynthParser", valid_until: march, superseded_by: new_edge) }

  def ids(relations) = relations.map { |relation| relation[:relation_id] }

  describe "the relation payload" do
    it "adds the end, the replacement and the dates to an ended relation only, and nothing to an active undated one" do
      ended = GraphTraversalSerializer.relation_json(old_edge.reload)
      active = GraphTraversalSerializer.relation_json(new_edge.reload)

      expect(ended).to include(status: "ended", ended_at: old_edge.ended_at.iso8601, ended_reason: "SynthLib was replaced by SynthParser",
                               superseded_by_id: new_edge.id, valid_until: march.iso8601)
      expect(ended).not_to have_key(:valid_from)
      expect(active.keys).to eq(%i[relation_id from_entity_id to_entity_id relation_type weight confidence properties created_at updated_at])

      new_edge.update!(valid_from: march)
      expect(GraphTraversalSerializer.relation_json(new_edge)).to include(valid_from: march.iso8601).and(satisfy { |json| !json.key?(:status) })
    end
  end

  describe "traverse_graph" do
    let(:tool) { TraverseGraphTool.new }

    it "hides an ended edge from the expansion, and returns and walks it with include_ended" do
      MemoryRelation.create!(from_entity: lib, to_entity: MemoryEntity.create!(name: "SynthCodec", entity_type: "Library"), relation_type: "depends_on")

      hidden = tool.call(start_entity_id: app_root.id, max_depth: 2)
      shown = tool.call(start_entity_id: app_root.id, max_depth: 2, include_ended: true)

      expect(ids(hidden[:relations])).to eq([ new_edge.id ])
      expect(hidden[:entities].map { |entity| entity[:name] }).to contain_exactly("SynthApp", "SynthParser")
      expect(shown[:entities].map { |entity| entity[:name] }).to contain_exactly("SynthApp", "SynthLib", "SynthParser", "SynthCodec")
      expect(shown[:relations].find { |relation| relation[:relation_id] == old_edge.id }).to include(status: "ended")
    end

    it "hides it from a direct relation query unless include_ended" do
      expect(ids(tool.call(from_entity_id: app_root.id)[:relations])).to eq([ new_edge.id ])
      expect(ids(tool.call(from_entity_id: app_root.id, include_ended: true)[:relations])).to eq([ old_edge.id, new_edge.id ])
    end
  end

  it "find_shortest_path never goes through an ended edge" do
    result = FindShortestPathTool.new.call(from_entity_id: app_root.id, to_entity_id: lib.id)

    expect(result).to include(found: false, relations: [])
  end

  describe "get_entities" do
    let(:tool) { GetEntitiesTool.new }

    it "hides an ended relation unless include_ended" do
      expect(ids(tool.call(entity_ids: [ app_root.id ])[:relations])).to eq([ new_edge.id ])
      expect(ids(tool.call(entity_ids: [ app_root.id ], include_ended: true)[:relations])).to eq([ old_edge.id, new_edge.id ])
    end

    it "returns at most 100 relations per requested entity, active first, and says so on the entity past the cap" do
      stub_const("EntitiesFetchService::RELATION_LIMIT", 2)
      codec_edge = MemoryRelation.create!(from_entity: app_root, to_entity: MemoryEntity.create!(name: "SynthCodec", entity_type: "Library"),
                                          relation_type: "depends_on")

      result = tool.call(entity_ids: [ app_root.id, parser.id ], relations: "all", include_ended: true)

      root, other = result[:entities]
      expect(ids(result[:relations])).to eq([ new_edge.id, codec_edge.id ])
      expect(root).to include(relations_truncated: true, relations_total: 3)
      expect(other).not_to have_key(:relations_truncated)
      expect(result[:next_move]).to include("traverse_graph")
      expect(tool.call(entity_ids: [ parser.id ])).not_to have_key(:next_move)
    end
  end

  it "search's subgraph mode returns no ended relation" do
    relations = SubgraphSearchService.new(query: "SynthApp").send(:relations_for, [ app_root.id, lib.id, parser.id ])

    expect(ids(relations)).to eq([ new_edge.id ])
  end

  it "get_graph_stats counts every relation, and the ended ones apart" do
    totals = GetGraphStatsTool.new.call[:totals]

    expect(totals).to include(relations: 2, ended_relations: 1)
  end

  describe "the resources" do
    it "memory_relations and memory_entities' relations leave the ended relation out" do
      relations = JSON.parse(MemoryRelationResource.new(from_entity_id: app_root.id.to_s).content)["relations"]
      entities = JSON.parse(MemoryEntityResource.new(id: app_root.id.to_s, include_relations: "true").content)
      entity_relations = Array(entities["entities"] || entities).first["relations"]

      expect(relations.map { |relation| relation["id"] }).to eq([ new_edge.id ])
      expect(entity_relations["outgoing"].map { |relation| relation["id"] }).to eq([ new_edge.id ])
    end

    it "memory_graph walks active edges only" do
      graph = JSON.parse(MemoryGraphResource.new(entity_id: app_root.id.to_s, include_relations: "true").content)

      expect(graph["outgoing_relations"].map { |relation| relation["id"] }).to eq([ new_edge.id ])
    end
  end
end
