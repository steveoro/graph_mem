# frozen_string_literal: true

require "rails_helper"

# Relation lifecycle plan, items 4-5, R2-3: the REST API's side. Lists, shows and the entity read
# carry every row (an ended one with status, ended_at and ended_reason, a dated one its dates); the
# reads that answer "what is connected now" hide ended rows unless include_ended asks for them; the
# writers take the dates, reactivate an ended triple, and a PATCH of status goes through
# RelationLifecycle.
RSpec.describe "API V1 relation lifecycle", type: :request do
  let!(:project) { fs_project!("SynthApp") }
  let!(:library) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Gem") }
  let!(:old_edge) { MemoryRelation.create!(from_entity: project, to_entity: library, relation_type: "depends_on") }
  let!(:new_edge) { MemoryRelation.create!(from_entity: project, to_entity: parser, relation_type: "depends_on", valid_from: Time.utc(2026, 4, 1)) }

  before { RelationLifecycle.end!(old_edge, reason: "SynthLib was replaced by SynthParser", valid_until: Time.utc(2026, 3, 31)) }

  def body = response.parsed_body

  describe "GET /api/v1/memory_relations" do
    it "lists every row, with a status filter" do
      get "/api/v1/memory_relations", params: { from_entity_id: project.id }
      expect(body.map { |relation| relation["id"] }).to contain_exactly(old_edge.id, new_edge.id)
      ended = body.find { |relation| relation["id"] == old_edge.id }
      expect(ended).to include("status" => "ended", "ended_reason" => "SynthLib was replaced by SynthParser", "valid_until" => "2026-03-31T00:00:00.000Z")
      expect(body.find { |relation| relation["id"] == new_edge.id }.keys).not_to include("status", "ended_at")

      get "/api/v1/memory_relations", params: { from_entity_id: project.id, status: "ended" }
      expect(body.map { |relation| relation["id"] }).to eq([ old_edge.id ])
      get "/api/v1/memory_relations", params: { from_entity_id: project.id, status: "active" }
      expect(body.map { |relation| relation["id"] }).to eq([ new_edge.id ])

      get "/api/v1/memory_relations", params: { status: "gone" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(body["error"]).to eq("status must be one of: active, ended")
    end
  end

  describe "POST /api/v1/memory_relations" do
    it "takes the dates, and reactivates an ended triple instead of creating it" do
      codec = MemoryEntity.create!(name: "SynthCodec", entity_type: "Gem")
      post "/api/v1/memory_relations", params: { memory_relation: { from_entity_id: project.id, to_entity_id: codec.id, relation_type: "depends_on",
                                                                    valid_from: "2026-01-15T00:00:00Z" } }, as: :json
      expect(response).to have_http_status(:created)
      expect(body).to include("valid_from" => "2026-01-15T00:00:00.000Z")

      post "/api/v1/memory_relations", params: { memory_relation: { from_entity_id: project.id, to_entity_id: library.id, relation_type: "depends_on",
                                                                    valid_from: "2026-11-01T00:00:00Z" } }, as: :json
      expect(response).to have_http_status(:ok)
      expect(body).to include("id" => old_edge.id, "reactivated" => true)
      expect(old_edge.reload).to have_attributes(status: "active", ended_at: nil, valid_until: nil, valid_from: Time.utc(2026, 11, 1))

      post "/api/v1/memory_relations", params: { memory_relation: { from_entity_id: project.id, to_entity_id: parser.id, relation_type: "depends_on" } }, as: :json
      expect(response).to have_http_status(:ok)
      expect(body["id"]).to eq(new_edge.id)
      expect(body).not_to have_key("reactivated")
    end

    it "takes a date alone, and refuses a value that isn't a date with nothing written" do
      codec = MemoryEntity.create!(name: "SynthCodec", entity_type: "Gem")
      create = ->(valid_until) { post "/api/v1/memory_relations", params: { memory_relation: { from_entity_id: project.id, to_entity_id: codec.id, relation_type: "depends_on", valid_until: valid_until } }, as: :json }

      [ "soon", "2026-02-30", 1_781_481_600, "99999-01-01" ].each do |value|
        create.call(value)
        expect(response).to have_http_status(:unprocessable_content), value.inspect
        expect(body["error"]).to eq("valid_until must be a date (YYYY-MM-DD) or an ISO 8601 date-time")
      end
      expect(MemoryRelation.exists?(to_entity_id: codec.id)).to be(false)

      create.call("2027-06-15")
      expect(response).to have_http_status(:created)
      expect(body).to include("valid_until" => "2027-06-15T00:00:00.000Z")
    end

    it "refuses a valid_until before valid_from" do
      post "/api/v1/memory_relations", params: { memory_relation: { from_entity_id: library.id, to_entity_id: parser.id, relation_type: "relates_to",
                                                                    valid_from: "2026-05-01T00:00:00Z", valid_until: "2026-01-01T00:00:00Z" } }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(MemoryRelation.exists?(from_entity_id: library.id, to_entity_id: parser.id)).to be(false)
    end
  end

  describe "PATCH /api/v1/memory_relations/:id" do
    def patch_relation(relation, attributes) = patch("/api/v1/memory_relations/#{relation.id}", params: { memory_relation: attributes }, as: :json)

    it "ends a relation with its reason and valid_until, and reactivates it, through RelationLifecycle" do
      patch_relation(new_edge, status: "ended", ended_reason: "SynthParser was dropped", valid_until: "2026-11-30T00:00:00Z", weight: 0.4)

      expect(response).to have_http_status(:ok)
      expect(body).to include("status" => "ended", "ended_reason" => "SynthParser was dropped", "valid_until" => "2026-11-30T00:00:00.000Z", "weight" => 0.4)
      expect(new_edge.reload.ended_at).to be_present
      audit = AuditLog.where(auditable_type: "MemoryRelation", auditable_id: new_edge.id).order(:id).last
      expect(audit.changed_fields["status"]).to eq("from" => "active", "to" => "ended")

      patch_relation(new_edge, status: "active")

      expect(response).to have_http_status(:ok)
      expect(new_edge.reload).to have_attributes(status: "active", ended_at: nil, ended_reason: nil, valid_until: nil, valid_from: Time.utc(2026, 4, 1))
    end

    it "edits the dates of any row, ended ones included" do
      patch_relation(old_edge, valid_from: "2025-06-01T00:00:00Z")

      expect(response).to have_http_status(:ok)
      expect(old_edge.reload).to have_attributes(status: "ended", valid_from: Time.utc(2025, 6, 1), valid_until: Time.utc(2026, 3, 31))

      patch_relation(old_edge, valid_until: "2025-01-01T00:00:00Z")
      expect(response).to have_http_status(:unprocessable_content)
      expect(old_edge.reload.valid_until).to eq(Time.utc(2026, 3, 31))
    end

    it "refuses an end without a reason, an end of a part_of, and the lifecycle fields it can't take" do
      widget = fs_member!(project, "SynthWidget")
      part_of = MemoryRelation.find_by!(from_entity_id: widget.id, relation_type: "part_of")
      {
        [ new_edge, { status: "ended" } ] => "a reason is required to end relation ##{new_edge.id}",
        [ part_of, { status: "ended", ended_reason: "gone" } ] => "relation ##{part_of.id} is part_of: a part_of is never ended; move the entity instead",
        [ new_edge, { ended_reason: "gone" } ] => "ended_reason is set only when ending a relation (status: ended)",
        [ new_edge, { status: "ended", ended_reason: "gone", relation_type: "uses" } ] => "relation_type can't change with status: send them in two requests",
        [ new_edge, { status: "paused" } ] => "status must be one of: active, ended",
        [ new_edge, { status: "ended", ended_reason: "gone", valid_until: "soon" } ] => "valid_until must be a date (YYYY-MM-DD) or an ISO 8601 date-time",
        [ new_edge, { valid_from: "soon" } ] => "valid_from must be a date (YYYY-MM-DD) or an ISO 8601 date-time"
      }.each do |(relation, attributes), error|
        patch_relation(relation, attributes)

        expect(response).to have_http_status(:unprocessable_content), error
        expect(body["error"]).to eq(error)
        expect(relation.reload).to be_active
      end
    end
  end

  describe "PATCH of status ended on an ended relation" do
    it "writes no new end: a no-op without a reason, a 422 with one, and a date that isn't one never clears a stored date" do
      before_end = old_edge.reload.attributes

      patch("/api/v1/memory_relations/#{old_edge.id}", params: { memory_relation: { status: "ended" } }, as: :json)
      expect(response).to have_http_status(:ok)

      patch("/api/v1/memory_relations/#{old_edge.id}", params: { memory_relation: { status: "ended", valid_until: "soon" } }, as: :json)
      expect(response).to have_http_status(:unprocessable_content)

      patch("/api/v1/memory_relations/#{old_edge.id}", params: { memory_relation: { status: "ended", ended_reason: "another reason" } }, as: :json)
      expect(response).to have_http_status(:unprocessable_content)
      expect(body["error"]).to eq("relation ##{old_edge.id} is already ended: nothing was written (reactivate it to end it again)")
      expect(old_edge.reload.attributes).to eq(before_end)
    end
  end

  describe "POST /api/v1/bulk with a date that isn't one" do
    it "rolls the batch back and names the relation" do
      codec = MemoryEntity.create!(name: "SynthCodec", entity_type: "Gem")
      post "/api/v1/bulk", params: { relations: [ { from_entity_id: project.id, to_entity_id: codec.id, relation_type: "depends_on", valid_from: "soon" } ] }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(body["details"]).to include(include("type" => "relation", "index" => 0, "error" => "valid_from must be a date (YYYY-MM-DD) or an ISO 8601 date-time"))
      expect(MemoryRelation.exists?(to_entity_id: codec.id)).to be(false)
    end
  end

  describe "POST /api/v1/bulk" do
    it "takes the dates and reactivates an ended triple" do
      codec = MemoryEntity.create!(name: "SynthCodec", entity_type: "Gem")
      post "/api/v1/bulk", params: { relations: [
        { from_entity_id: project.id, to_entity_id: codec.id, relation_type: "depends_on", valid_until: "2027-01-01T00:00:00Z" },
        { from_entity_id: project.id, to_entity_id: library.id, relation_type: "depends_on" }
      ] }, as: :json

      expect(response).to have_http_status(:created)
      created, reactivated = body["created_relations"]
      expect(created).to include("relation_type" => "depends_on", "valid_until" => "2027-01-01T00:00:00Z")
      expect(created.keys).not_to include("reactivated")
      expect(reactivated).to include("relation_id" => old_edge.id, "reactivated" => true)
      expect(old_edge.reload).to be_active
    end
  end

  describe "the reads" do
    it "GET /api/v1/memory_entities/:id lists every relation, an ended one with its end and dates" do
      get "/api/v1/memory_entities/#{project.id}"

      relations = body["relations_from"].index_by { |relation| relation["relation_id"] }
      expect(relations[old_edge.id]).to include("status" => "ended", "ended_reason" => "SynthLib was replaced by SynthParser",
                                                "valid_until" => "2026-03-31T00:00:00Z")
      expect(relations[new_edge.id]).to include("valid_from" => "2026-04-01T00:00:00Z")
      expect(relations[new_edge.id].keys).not_to include("status")
    end

    it "POST /api/v1/search/subgraph_by_ids hides ended relations unless include_ended" do
      post "/api/v1/search/subgraph_by_ids", params: { entity_ids: [ project.id, library.id, parser.id ] }, as: :json
      expect(body["relations"].map { |relation| relation["relation_id"] }).to eq([ new_edge.id ])

      post "/api/v1/search/subgraph_by_ids", params: { entity_ids: [ project.id, library.id, parser.id ], include_ended: true }, as: :json
      expect(body["relations"].map { |relation| relation["relation_id"] }).to contain_exactly(old_edge.id, new_edge.id)
      expect(body["relations"].find { |relation| relation["relation_id"] == old_edge.id }).to include("status" => "ended")
    end

    it "GET /api/v1/graph/traverse hides and doesn't walk ended relations unless include_ended" do
      get "/api/v1/graph/traverse", params: { start_entity_id: project.id }
      expect(body["relations"].map { |relation| relation["relation_id"] }).to eq([ new_edge.id ])

      get "/api/v1/graph/traverse", params: { start_entity_id: project.id, include_ended: "true" }
      expect(body["relations"].map { |relation| relation["relation_id"] }).to contain_exactly(old_edge.id, new_edge.id)
      expect(body["entities"].map { |entity| entity["entity_id"] }).to include(library.id)
    end

    it "GET /api/v1/maintenance/stats and System › Background jobs count the ended relations" do
      get "/api/v1/maintenance/stats"
      expect(body["totals"]).to include("relations" => 2, "ended_relations" => 1)

      get system_jobs_path
      expect(Nokogiri::HTML(response.body).at_css("[data-testid='background-jobs-totals']").text).to include("2 relations (1 ended)")
    end

    it "GET /api/v1/graph_data draws ended relations only with include_ended, marked ended" do
      get "/api/v1/graph_data", params: { entity_id: project.id }
      edges = body["elements"].select { |element| element["group"] == "edges" }
      expect(edges.map { |edge| edge.dig("data", "relation_id") }).to eq([ new_edge.id ])
      expect(body["elements"].map { |element| element.dig("data", "id") }).not_to include(library.id.to_s)
      expect(edges.first["data"].keys).not_to include("status")

      get "/api/v1/graph_data", params: { entity_id: project.id, include_ended: "1" }
      edges = body["elements"].select { |element| element["group"] == "edges" }.index_by { |edge| edge.dig("data", "relation_id") }
      expect(edges.keys).to contain_exactly(old_edge.id, new_edge.id)
      expect(edges[old_edge.id]["data"]).to include("status" => "ended", "ended_reason" => "SynthLib was replaced by SynthParser")
    end
  end
end
