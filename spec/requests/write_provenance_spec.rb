# frozen_string_literal: true

require "rails_helper"

# R2-2 (docs/plans/done/relation-lifecycle-plan.md, item 9, answer 12): change sets and audit rows keep the
# MCP tool and the request id of the write. Internal only: nothing a tool returns changes.
RSpec.describe "Write provenance", type: :request do
  def mcp_headers = { "CONTENT_TYPE" => "application/json", "HTTP_ACCEPT" => "application/json, text/event-stream" }

  before do
    host! "localhost"
    GraphMem::OfficialMcp.reset!
  end

  after do
    GraphMem::OfficialMcp.reset!
    AgentContext.delete_all
  end

  def mcp_post(payload, session_id: nil, headers: {})
    extra = session_id ? { "Mcp-Session-Id" => session_id } : {}
    post "/mcp", params: payload.to_json, headers: mcp_headers.merge(extra).merge(headers)
  end

  it "stores the tool name and the request's X-Request-Id, cut to 255 characters, on an MCP write's rows" do
    mcp_post({ jsonrpc: "2.0", id: 1, method: "initialize",
               params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "SynthClient", version: "1" } } })
    session_id = response.headers["Mcp-Session-Id"]
    long_id = "synth-#{'r' * 294}"

    mcp_post({ jsonrpc: "2.0", id: 2, method: "tools/call",
               params: { name: "graph_write", arguments: { operations: [ { type: "create_entity", name: "SynthService", entity_type: "Service" } ] } } },
             session_id: session_id, headers: { "X-Request-Id" => long_id })

    expect(response.parsed_body.dig("result", "isError")).to be(false)
    expect(response.parsed_body.dig("result", "structuredContent").to_json).not_to include(long_id.first(40))
    set = ChangeSet.order(:id).last
    expect(set).to have_attributes(kind: "graph.write", tool_name: "graph_write", request_id: long_id.first(255))
    expect(AuditLog.where(change_set_id: set.id).pluck(:tool_name, :request_id).uniq).to eq([ [ "graph_write", long_id.first(255) ] ])
  end

  it "gives a call with no HTTP request (stdio) one fresh id for all of its rows, and clears it after the call" do
    GraphWriteTool.new.call_with_schema_validation!(
      operations: [ { type: "create_entity", name: "SynthLib", entity_type: "Library", observations: [ "SynthLib parses synthetic files." ] } ]
    )

    rows = AuditLog.order(:id).pluck(:tool_name, :request_id)
    expect(rows.size).to eq(2)
    expect(rows.map(&:first).uniq).to eq([ "graph_write" ])
    expect(rows.map(&:last).uniq.size).to eq(1)
    expect(rows.first.last).to match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)
    expect([ Current.tool_name, Current.request_id ]).to eq([ nil, nil ])
  end

  it "stores the request id, and no tool name, on a REST write's rows" do
    sign_in_operator
    post "/api/v1/memory_entities", params: { memory_entity: { name: "SynthParser", entity_type: "Library" } }, as: :json,
                                    headers: { "X-Request-Id" => "synth-rest-request-1" }

    expect(response).to have_http_status(:created)
    expect(AuditLog.order(:id).last).to have_attributes(tool_name: nil, request_id: "synth-rest-request-1")
  end
end
