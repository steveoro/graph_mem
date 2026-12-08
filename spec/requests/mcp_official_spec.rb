# frozen_string_literal: true

require "rails_helper"

# MCP over Streamable HTTP on the official MCP Ruby SDK (docs/guides/migrating-fast-mcp-to-mcp-gem.md):
# profile gating, access control, the tool error envelope, sessions and the success metadata.
# Synthetic data only.
RSpec.describe "MCP on the official SDK", type: :request do
  profile_tool_counts = { "/mcp" => 12, "/mcp/readonly" => 9, "/mcp/maintenance" => 22 }

  def request_headers = { "CONTENT_TYPE" => "application/json", "HTTP_ACCEPT" => "application/json, text/event-stream" }

  before do
    host! "localhost"
    GraphMem::OfficialMcp.reset!
  end

  after do
    GraphMem::OfficialMcp.reset!
    AgentContext.delete_all
  end

  # Sets ENV for the block and rebuilds the access policy and transports around it.
  def with_env(vars)
    saved = vars.keys.to_h { |key| [ key, ENV[key] ] }
    vars.each { |key, value| ENV[key] = value }
    GraphMem::OfficialMcp.reset!
    yield
  ensure
    saved.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    GraphMem::OfficialMcp.reset!
  end

  def initialize_session(path = "/mcp", version: "2025-11-25", headers: {})
    post path,
      params: { jsonrpc: "2.0", id: 1, method: "initialize",
                params: { protocolVersion: version, capabilities: {}, clientInfo: { name: "SynthClient", version: "1" } } }.to_json,
      headers: request_headers.merge(headers)
    response.headers["Mcp-Session-Id"]
  end

  def rpc(path, session_id, method, params: nil, id: 2, headers: {})
    payload = { jsonrpc: "2.0", id: id, method: method }
    payload[:params] = params if params
    post path, params: payload.to_json, headers: request_headers.merge("Mcp-Session-Id" => session_id).merge(headers)
    response.parsed_body
  end

  def tool_call(path, session_id, name, arguments = {}, headers: {})
    rpc(path, session_id, "tools/call", params: { name: name, arguments: arguments }, headers: headers)
  end

  def envelope(body)
    expect(body.dig("result", "isError")).to be(true)
    JSON.parse(body.dig("result", "content", 0, "text"))
  end

  describe "initialize" do
    { "/mcp" => :default, "/mcp/readonly" => :readonly, "/mcp/maintenance" => :maintenance }.each do |path, profile|
      it "sends the #{profile} instructions and only the capabilities graph_mem delivers on #{path}" do
        expect(initialize_session(path)).to be_present
        result = response.parsed_body["result"]

        expect(result["protocolVersion"]).to eq("2025-11-25")
        expect(result["instructions"]).to eq(GraphMem::McpInstructions.for(profile))
        expect(result["capabilities"]).to eq(GraphMem::OfficialMcp::ServerFactory.capabilities(apps_enabled: GraphMem::McpApps.enabled?).deep_stringify_keys)
        expect(result["serverInfo"]).to include("name" => "graph-mem", "version" => GraphMem::VERSION)
      end
    end

    it "echoes an older supported version and answers 2025-11-25 to an unsupported one" do
      initialize_session("/mcp", version: "2024-11-05")
      expect(response.parsed_body.dig("result", "protocolVersion")).to eq("2024-11-05")

      initialize_session("/mcp", version: "1999-01-01")
      expect(response.parsed_body.dig("result", "protocolVersion")).to eq("2025-11-25")
    end
  end

  describe "profile gating" do
    profile_tool_counts.each do |path, count|
      it "lists #{count} tools on #{path}" do
        session_id = initialize_session(path)
        names = rpc(path, session_id, "tools/list").dig("result", "tools").map { |tool| tool["name"] }

        profile = GraphMem::OfficialMcp::Router.profile_for(path)
        expect(names).to match_array(GraphMem::McpToolRegistry.tool_classes_for(profile).map(&:tool_name))
        expect(names.size).to eq(count)
      end
    end

    it "advertises every tool's annotations" do
      session_id = initialize_session("/mcp/maintenance")
      tools = rpc("/mcp/maintenance", session_id, "tools/list").dig("result", "tools").index_by { |tool| tool["name"] }

      expect(tools.values).to all(include("annotations" => include("readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint")))
      expect(tools.dig("summarize", "annotations")).to include("readOnlyHint" => true, "openWorldHint" => true)
      expect(tools.dig("graph_delete", "annotations")).to include("destructiveHint" => true, "idempotentHint" => false)
    end

    it "refuses a write tool on /mcp/readonly and writes nothing" do
      session_id = initialize_session("/mcp/readonly")

      expect {
        body = tool_call("/mcp/readonly", session_id, "graph_write",
                         { operations: [ { type: "create_entity", name: "SynthWidget Readonly", entity_type: "Task" } ] })
        expect(body.dig("error", "code")).to eq(-32_602)
      }.not_to change(MemoryEntity, :count)
    end

    it "refuses a maintenance tool on /mcp and serves it on /mcp/maintenance" do
      session_id = initialize_session("/mcp")
      expect(tool_call("/mcp", session_id, "dream_state_status").dig("error", "code")).to eq(-32_602)

      session_id = initialize_session("/mcp/maintenance")
      body = tool_call("/mcp/maintenance", session_id, "dream_state_status")
      expect(body.dig("result", "isError")).not_to be(true)
    end

    it "deletes an empty Project through graph_delete only on the maintenance profile" do
      project = MemoryEntity.create!(name: "SynthProject #{SecureRandom.hex(3)}", entity_type: "Project")
      delete_project = { operations: [ { type: "delete_entity", entity_id: project.id } ] }

      session_id = initialize_session("/mcp")
      expect(envelope(tool_call("/mcp", session_id, "graph_delete", delete_project))).to include("code" => "project_delete_needs_maintenance")
      expect(MemoryEntity.exists?(project.id)).to be(true)

      session_id = initialize_session("/mcp/maintenance")
      expect(tool_call("/mcp/maintenance", session_id, "graph_delete", delete_project).dig("result", "isError")).not_to be(true)
      expect(MemoryEntity.exists?(project.id)).to be(false)
    end

    it "lists no persist prompt on /mcp/readonly and refuses to render it there" do
      session_id = initialize_session("/mcp/readonly")
      expect(rpc("/mcp/readonly", session_id, "prompts/list").dig("result", "prompts").pluck("name")).to contain_exactly("orient", "recall")
      expect(rpc("/mcp/readonly", session_id, "prompts/get", params: { name: "persist", arguments: {} }).dig("error", "code")).to eq(-32_602)
    end

    it "lists and renders the workflow prompts on /mcp" do
      session_id = initialize_session("/mcp")
      prompts = rpc("/mcp", session_id, "prompts/list").dig("result", "prompts")
      expect(prompts.pluck("name")).to contain_exactly("orient", "recall", "persist")
      expect(prompts.find { |prompt| prompt["name"] == "recall" }["arguments"]).to include(
        "name" => "topic", "description" => "Keywords or subject to recall", "required" => true
      )

      text = rpc("/mcp", session_id, "prompts/get", params: { name: "recall", arguments: { topic: "SynthWidget" } }).dig("result", "messages", 0, "content", "text")
      expect(text).to include("SynthWidget", "search", "get_entities")
    end

    it "lists the four resource templates and reads one" do
      entity = MemoryEntity.create!(name: "SynthWidget Resource", entity_type: "Component")
      session_id = initialize_session("/mcp")

      templates = rpc("/mcp", session_id, "resources/templates/list").dig("result", "resourceTemplates")
      expect(templates.pluck("name")).to contain_exactly("MemoryEntities", "MemoryGraph", "MemoryObservations", "MemoryRelations")

      contents = rpc("/mcp", session_id, "resources/read", params: { uri: "memory_graph?entity_id=#{entity.id}" }).dig("result", "contents")
      expect(contents.first).to include("uri" => "memory_graph?entity_id=#{entity.id}", "mimeType" => "application/json")
      expect(JSON.parse(contents.first["text"])).to include("name" => "SynthWidget Resource")
    end

    # MCP Apps (1.87.0): the view travels over Streamable HTTP like any resource.
    it "lists and serves the ui://graph-mem/graph view over HTTP" do
      session_id = initialize_session("/mcp/readonly")

      expect(rpc("/mcp/readonly", session_id, "resources/list").dig("result", "resources").pluck("uri")).to eq([ "ui://graph-mem/graph" ])
      content = rpc("/mcp/readonly", session_id, "resources/read", params: { uri: "ui://graph-mem/graph" }).dig("result", "contents").sole
      expect(content).to include("mimeType" => "text/html;profile=mcp-app", "_meta" => { "ui" => { "prefersBorder" => true } })
      expect(content["text"]).to start_with("<!doctype html>")
    end
  end

  describe "access control" do
    it "answers a missing or wrong bearer token with 401 and WWW-Authenticate, and serves the right one" do
      with_env("GRAPH_MEM_MCP_TOKEN" => "synthetic-token") do
        initialize_session("/mcp")
        expect(response).to have_http_status(:unauthorized)
        expect(response.headers["WWW-Authenticate"]).to eq('Bearer realm="graph_mem"')

        initialize_session("/mcp", headers: { "HTTP_AUTHORIZATION" => "Bearer wrong-token" })
        expect(response).to have_http_status(:unauthorized)

        expect(initialize_session("/mcp", headers: { "HTTP_AUTHORIZATION" => "Bearer synthetic-token" })).to be_present
      end
    end

    it "answers an IP outside GRAPH_MEM_MCP_ALLOWED_IPS with 403" do
      with_env("GRAPH_MEM_MCP_ALLOWED_IPS" => "10.9.9.9") do
        initialize_session("/mcp")
        expect(response).to have_http_status(:forbidden)
      end
    end

    it "judges the peer address too: a forwarded allowed address doesn't get another private client in" do
      with_env("GRAPH_MEM_MCP_ALLOWED_IPS" => "127.0.0.0/8,::1,192.168.0.0/24", "GRAPH_MEM_MCP_TOKEN" => "synthetic-token") do
        bearer = { "HTTP_AUTHORIZATION" => "Bearer synthetic-token" }
        spoofed = bearer.merge("REMOTE_ADDR" => "10.9.9.9", "HTTP_X_FORWARDED_FOR" => "192.168.0.21")

        initialize_session("/mcp", headers: spoofed)
        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body.dig("error", "message")).to eq("Forbidden: Remote IP not allowed")
        get "/api/v1/memory_entities", headers: spoofed
        expect(response).to have_http_status(:forbidden)

        direct = bearer.merge("REMOTE_ADDR" => "192.168.0.21")
        expect(initialize_session("/mcp", headers: direct)).to be_present
        get "/api/v1/memory_entities", headers: direct
        expect(response).to have_http_status(:ok)
      end
    end

    it "answers a foreign Host or Origin with 403, and accepts a host listed in GRAPH_MEM_MCP_ALLOWED_HOSTS" do
      host! "rebinding.example"
      initialize_session("/mcp")
      expect(response).to have_http_status(:forbidden)

      host! "localhost"
      initialize_session("/mcp", headers: { "HTTP_ORIGIN" => "http://rebinding.example" })
      expect(response).to have_http_status(:forbidden)

      with_env("GRAPH_MEM_MCP_ALLOWED_HOSTS" => "graphmem.lan") do
        host! "graphmem.lan"
        expect(initialize_session("/mcp")).to be_present
      end
    end

    it "accepts an Origin listed in GRAPH_MEM_MCP_ALLOWED_ORIGINS" do
      with_env("GRAPH_MEM_MCP_ALLOWED_ORIGINS" => "http://synth-ui.localhost:3001") do
        expect(initialize_session("/mcp", headers: { "HTTP_ORIGIN" => "http://synth-ui.localhost:3001" })).to be_present
      end
    end

    it "records the X-MCP-Client on the tool_invocations row, and the default client without one" do
      session_id = initialize_session("/mcp")
      tool_call("/mcp", session_id, "get_current_time", {}, headers: { "X-MCP-Client" => "synth-client" })
      tool_call("/mcp", session_id, "get_current_time")

      expect(ToolInvocation.where(tool_name: "get_current_time").pluck(:client_id)).to include("synth-client", GraphMemContext::DEFAULT_CLIENT_ID)
      expect(AgentContext.find_by(client_id: "synth-client")).to be_present
    end
  end

  describe "tool error envelope" do
    it "answers invalid arguments with the validation envelope" do
      session_id = initialize_session("/mcp")
      payload = envelope(tool_call("/mcp", session_id, "graph_write", { operations: [ { type: "bogus" } ] }))

      expect(payload).to include("error" => true, "category" => "validation", "retriable" => false, "tool" => "graph_write")
    end

    it "answers a scan_project refusal with its code" do
      session_id = initialize_session("/mcp/maintenance")
      payload = envelope(tool_call("/mcp/maintenance", session_id, "scan_project", { project_root: "/nonexistent/synth-root", dry_run: true }))

      expect(payload).to include("category" => "validation", "code" => "not_mounted", "tool" => "scan_project")
    end

    it "answers an ambiguous name in a graph_write batch with ambiguous_name and the candidates" do
      name = "SynthMember #{SecureRandom.hex(3)}"
      2.times do |n|
        project = MemoryEntity.create!(name: "SynthProject #{n} #{SecureRandom.hex(3)}", entity_type: "Project")
        fs_member!(project, name, "Task")
      end
      session_id = initialize_session("/mcp")
      payload = envelope(tool_call("/mcp", session_id, "graph_write", { operations: [ { type: "create_observation", entity_name: name, text_content: "synthetic" } ] }))

      expect(payload).to include("category" => "ambiguous_name", "tool" => "graph_write")
      expect(payload["message"]).to start_with("create_observation[0]: Name '#{name}' is ambiguous")
    end

    it "answers an unknown id with the not_found envelope and no backtrace" do
      session_id = initialize_session("/mcp/maintenance")
      body = tool_call("/mcp/maintenance", session_id, "scan_project_status", { scan_id: "synthetic-unknown-scan" })

      expect(body.dig("result", "content", 0, "text")).not_to include("app/tools")
      expect(envelope(body)).to include("error" => true, "category" => "not_found", "retriable" => false, "tool" => "scan_project_status")
    end
  end

  describe "success metadata" do
    it "adds the version, next_move, context banner and _meta" do
      session_id = initialize_session("/mcp")
      result = tool_call("/mcp", session_id, "get_current_time")["result"]

      expect(JSON.parse(result.dig("content", 0, "text"))).to eq(result["structuredContent"])
      expect(result["structuredContent"]).to include(
        "version" => GraphMem::VERSION, "next_move" => include("timestamp"), "context" => include("status" => "none")
      )
      expect(result["_meta"]).to eq("graphMemVersion" => GraphMem::VERSION, "contextStatus" => "none")
    end
  end

  # UI-2a: Settings › MCP access additions reach the access policy, the transport and CORS on the
  # next request, with no restart. The settings rows roll back with the example's transaction.
  describe "allowlist changes from System › Access" do
    def save_mcp_access(**settings)
      sign_in_operator
      patch system_access_path, params: { tab: "access", settings: settings.transform_keys(&:to_s) }
      expect(response).to redirect_to(system_access_path)
    end

    def preflight(origin)
      options "/mcp", headers: { "HTTP_ORIGIN" => origin, "HTTP_ACCESS_CONTROL_REQUEST_METHOD" => "POST",
                                 "HTTP_ACCESS_CONTROL_REQUEST_HEADERS" => "content-type" }
      response.headers["access-control-allow-origin"]
    end

    it "accepts an added host on the next initialize" do
      host! "synth-lan.test"
      initialize_session("/mcp")
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body.dig("error", "message")).to eq("Forbidden: Invalid Host header")

      host! "localhost"
      save_mcp_access(mcp_extra_allowed_hosts: "synth-lan.test")

      host! "synth-lan.test"
      expect(initialize_session("/mcp")).to be_present
    end

    it "keeps CORS and the transport in agreement when an origin is added and removed" do
      added = "http://synth-ui.localhost:3002"
      with_env("GRAPH_MEM_MCP_ALLOWED_ORIGINS" => "http://localhost:3001") do
        initialize_session("/mcp", headers: { "HTTP_ORIGIN" => added }) # builds the transport before the change
        expect(response).to have_http_status(:forbidden)

        save_mcp_access(mcp_extra_allowed_origins: added)
        expect(preflight(added)).to eq(added)
        expect(initialize_session("/mcp", headers: { "HTTP_ORIGIN" => added })).to be_present

        save_mcp_access(mcp_extra_allowed_origins: "")
        expect(preflight(added)).to be_nil
        initialize_session("/mcp", headers: { "HTTP_ORIGIN" => added })
        expect(response).to have_http_status(:forbidden)

        expect(preflight("http://localhost:3001")).to eq("http://localhost:3001")
        expect(initialize_session("/mcp", headers: { "HTTP_ORIGIN" => "http://localhost:3001" })).to be_present
      end
    end

    it "answers CORS from the transports' snapshot, with no settings query per request" do
      AppSettings.mcp_extra_allowed_origins = "http://synth-ui.localhost:3002"
      allow(AppSettings).to receive(:uncached_string).and_call_original

      3.times { expect(preflight("http://synth-ui.localhost:3002")).to eq("http://synth-ui.localhost:3002") }
      expect(initialize_session("/mcp", headers: { "HTTP_ORIGIN" => "http://synth-ui.localhost:3002" })).to be_present

      expect(AppSettings).to have_received(:uncached_string).with("mcp_extra_allowed_origins").once
    end

    it "doesn't keep a failed settings read: the policy and the transports pick the entries up once it works" do
      AppSettings.mcp_extra_allowed_hosts = "synth-lan.test"
      AppSettings.mcp_extra_allowed_ips = "10.8.0.0/24"
      failing = true
      allow(AppSettings).to receive(:uncached_string).and_wrap_original do |original, *args|
        raise ActiveRecord::ConnectionNotEstablished, "synthetic outage" if failing

        original.call(*args)
      end

      with_env("GRAPH_MEM_MCP_ALLOWED_IPS" => "127.0.0.1") do
        host! "synth-lan.test"
        initialize_session("/mcp")
        expect(response).to have_http_status(:forbidden) # the transport was built from ENV alone
        initialize_session("/mcp", headers: { "REMOTE_ADDR" => "10.8.0.5" })
        expect(response).to have_http_status(:forbidden)

        failing = false
        expect(initialize_session("/mcp")).to be_present
        expect(initialize_session("/mcp", headers: { "REMOTE_ADDR" => "10.8.0.5" })).to be_present
      end
    end

    it "rebuilds a transport whose hosts read failed even when the origins read right after it works" do
      AppSettings.mcp_extra_allowed_hosts = "synth-lan.test"
      failures = { "mcp_extra_allowed_hosts" => 1 }
      allow(AppSettings).to receive(:uncached_string).and_wrap_original do |original, key|
        if failures[key].to_i.positive?
          failures[key] -= 1
          raise ActiveRecord::ConnectionNotEstablished, "synthetic outage"
        end

        original.call(key)
      end

      host! "synth-lan.test"
      initialize_session("/mcp")
      expect(response).to have_http_status(:forbidden)

      expect(initialize_session("/mcp")).to be_present
    end

    it "closes open sessions on a hosts or origins change, and keeps them on an IPs-only change" do
      kept = initialize_session("/mcp")
      save_mcp_access(mcp_extra_allowed_ips: "10.8.0.0/24")
      rpc("/mcp", kept, "tools/list")
      expect(response).to have_http_status(:ok)

      save_mcp_access(mcp_extra_allowed_hosts: "synth-lan.test")
      rpc("/mcp", kept, "tools/list")
      expect(response).to have_http_status(:not_found)

      dropped = initialize_session("/mcp")
      save_mcp_access(mcp_extra_allowed_origins: "http://synth-ui.localhost:3002")
      rpc("/mcp", dropped, "tools/list")
      expect(response).to have_http_status(:not_found)
    end

    it "applies added IPs to /mcp and to bearer /api/v1 requests alike" do
      with_env("GRAPH_MEM_MCP_ALLOWED_IPS" => "127.0.0.1", "GRAPH_MEM_MCP_TOKEN" => "synthetic-token") do
        bearer = { "HTTP_AUTHORIZATION" => "Bearer synthetic-token", "REMOTE_ADDR" => "10.8.0.5" }
        initialize_session("/mcp", headers: bearer)
        expect(response).to have_http_status(:forbidden)
        get "/api/v1/memory_entities", headers: bearer
        expect(response).to have_http_status(:forbidden)

        save_mcp_access(mcp_extra_allowed_ips: "10.8.0.0/24")
        reset! # drop the operator session: the /api/v1 call below must go through the bearer path
        host! "localhost"

        expect(initialize_session("/mcp", headers: bearer)).to be_present
        get "/api/v1/memory_entities", headers: bearer
        expect(response).to have_http_status(:ok)
      end
    end
  end

  describe "sessions" do
    it "ends a session on DELETE" do
      session_id = initialize_session("/mcp")
      delete "/mcp", headers: { "Mcp-Session-Id" => session_id }
      expect(response).to have_http_status(:ok)

      rpc("/mcp", session_id, "tools/list")
      expect(response).to have_http_status(:not_found)
    end

    it "answers a new initialize with 503 once GRAPH_MEM_MCP_MAX_SESSIONS sessions are open" do
      with_env("GRAPH_MEM_MCP_MAX_SESSIONS" => "2") do
        2.times { expect(initialize_session("/mcp")).to be_present }

        initialize_session("/mcp")
        expect(response).to have_http_status(:service_unavailable)
      end
    end
  end

  # mcp 1.8.2 (#629), unchanged through 1.13.1: a reply that can't be generated as JSON gets -32603 with the request id, not HTTP 500.
  # Up to 1.12.0 an invalid UTF-8 tool name was the one-request trigger (the gem echoed it in "Tool not found"); 1.13.0 (#734)
  # scrubs error texts, so here a tool result carries the invalid byte. A result with `content` passes ToolWrapper.format as is.
  describe "a reply that can't be encoded as JSON" do
    %w[/mcp /mcp/readonly].each do |path|
      it "answers -32603 with the id on #{path} and reports the JSON::GeneratorError" do
        allow_any_instance_of(GetCurrentTimeTool).to receive(:call_with_schema_validation!)
          .and_return([ { content: [ { type: "text", text: "synth-\xFF" } ] }, {} ])
        allow(Rails.error).to receive(:report).and_call_original
        session_id = initialize_session(path)

        tool_call(path, session_id, "get_current_time")

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include("id" => 2, "error" => include("code" => -32_603))
        expect(Rails.error).to have_received(:report).with(an_instance_of(JSON::GeneratorError), any_args).at_least(:once)
      end
    end
  end

  # mcp 1.13.0 (#734): an error text that quotes bytes that aren't valid UTF-8 has them replaced with U+FFFD and keeps its
  # code, so an invalid UTF-8 tool name is -32602 "Tool not found" with the id. Up to 1.12.0 it was -32603 (#629, above).
  describe "a tool name that is not valid UTF-8" do
    # Built as bytes: to_json would refuse the raw 0xFF in the tool name.
    let(:body) { %({"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"synth-\xFF","arguments":{}}}).b }

    %w[/mcp /mcp/readonly].each do |path|
      it "answers -32602 with the id and the name scrubbed on #{path}, and reports no JSON::GeneratorError" do
        allow(Rails.error).to receive(:report).and_call_original
        session_id = initialize_session(path)

        post path, params: body, headers: request_headers.merge("Mcp-Session-Id" => session_id)

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include("id" => 7, "error" => include("code" => -32_602, "data" => "Tool not found: synth-\u{FFFD}"))
        expect(Rails.error).not_to have_received(:report).with(an_instance_of(JSON::GeneratorError), any_args)
      end
    end
  end

  # mcp 1.10.0 (#672): a method name that is not valid UTF-8 is refused before dispatch as an invalid request.
  # Before 1.10.0 it was -32603 "Internal error" with the id.
  describe "a method name that is not valid UTF-8" do
    # Built as bytes: to_json would refuse the raw 0xFF in the method name.
    let(:body) { %({"jsonrpc":"2.0","id":8,"method":"tools/\xFFlist"}).b }

    %w[/mcp /mcp/readonly].each do |path|
      it "answers -32600 with the id on #{path} and reports nothing" do
        allow(Rails.error).to receive(:report).and_call_original
        session_id = initialize_session(path)

        post path, params: body, headers: request_headers.merge("Mcp-Session-Id" => session_id)

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include("id" => 8, "error" => include("code" => -32_600))
        expect(Rails.error).not_to have_received(:report)
      end
    end
  end

  # mcp 1.11.0 (#687): resources/read checks its params (an object with a string uri) before graph_mem's read
  # handler runs. Before 1.11.0: -32603 "Internal error" without params (the handler's NoMethodError reached
  # Rails.error), and "Resource not found: 123" (-32602) for a non-string uri.
  describe "resources/read without a string uri" do
    {
      "without params" => %({"jsonrpc":"2.0","id":9,"method":"resources/read"}),
      "with a non-string uri" => %({"jsonrpc":"2.0","id":9,"method":"resources/read","params":{"uri":123}})
    }.each do |label, body|
      %w[/mcp /mcp/readonly].each do |path|
        it "answers -32602 with the id #{label} on #{path}, before the read handler runs" do
          allow(Rails.error).to receive(:report).and_call_original
          session_id = initialize_session(path)

          post path, params: body, headers: request_headers.merge("Mcp-Session-Id" => session_id)

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).to include("id" => 9, "error" => include("code" => -32_602, "data" => "Missing or invalid uri"))
          # The one report is the gem's own refusal (every RequestHandlerError reaches Rails.error as handled,
          # like "Resource not found"), not an error raised in graph_mem's handler.
          expect(Rails.error).to have_received(:report).once
          expect(Rails.error).to have_received(:report)
            .with(an_instance_of(MCP::Server::RequestHandlerError).and(having_attributes(message: "Missing or invalid uri")), any_args)
        end
      end
    end
  end

  # mcp 1.11.0 (#688): the transport refuses an integer id beyond 128 bits before graph_mem sees the request
  # (writing a huge integer back costs CPU). Before 1.11.0 the request was answered with the id echoed.
  describe "an integer id beyond 128 bits" do
    it "answers HTTP 400 -32600 without an id for 2**128 on /mcp" do
      session_id = initialize_session("/mcp")

      post "/mcp", params: %({"jsonrpc":"2.0","id":340282366920938463463374607431768211456,"method":"ping"}),
                   headers: request_headers.merge("Mcp-Session-Id" => session_id)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to include("error" => include("code" => -32_600))
      expect(response.parsed_body).not_to have_key("id")
    end

    it "still answers 2**128 - 1 (128 bits) with the id on /mcp" do
      session_id = initialize_session("/mcp")

      post "/mcp", params: %({"jsonrpc":"2.0","id":340282366920938463463374607431768211455,"method":"ping"}),
                   headers: request_headers.merge("Mcp-Session-Id" => session_id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("id" => (2**128) - 1, "result" => {})
    end
  end

  # mcp 1.12.0: tools/call and prompts/get check that their params (and their arguments) are an object before any
  # handler runs. Before 1.12.0 a missing or array `params` was -32603 "Internal error", and `arguments` that were
  # not an object were a tool result with isError (tools/call) or -32603 (prompts/get). logging/setLevel gets the
  # same check in the gem, but graph_mem declares no logging, so it stays -32601 and is not pinned here.
  describe "tools/call and prompts/get with params or arguments that are not an object" do
    {
      "tools/call without params" => %({"jsonrpc":"2.0","id":10,"method":"tools/call"}),
      "tools/call with array params" => %({"jsonrpc":"2.0","id":10,"method":"tools/call","params":[]}),
      "tools/call with array arguments" => %({"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"get_current_time","arguments":[1]}}),
      "prompts/get without params" => %({"jsonrpc":"2.0","id":10,"method":"prompts/get"}),
      "prompts/get with array arguments" => %({"jsonrpc":"2.0","id":10,"method":"prompts/get","params":{"name":"orient","arguments":[1]}})
    }.each do |label, body|
      %w[/mcp /mcp/readonly].each do |path|
        it "answers -32602 with the id for #{label} on #{path}" do
          session_id = initialize_session(path)

          post path, params: body, headers: request_headers.merge("Mcp-Session-Id" => session_id)

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).to include("id" => 10, "error" => include("code" => -32_602))
        end
      end
    end
  end

  # mcp 1.13.1 (#758): a list cursor of `false` is refused like any other non-string cursor, -32602 with the id.
  # Up to 1.13.0 it read as absent and the full list came back. `null` still reads as absent.
  describe "list requests with a false cursor" do
    %w[tools/list prompts/list resources/list resources/templates/list].each do |method|
      it "answers -32602 with the id for #{method}, and serves a null cursor" do
        session_id = initialize_session("/mcp")

        expect(rpc("/mcp", session_id, method, params: { cursor: false }, id: 11)).to include("id" => 11, "error" => include("code" => -32_602))
        expect(rpc("/mcp", session_id, method, params: { cursor: nil }, id: 12)).to include("id" => 12, "result" => be_a(Hash))
      end
    end
  end

  # /mcp CORS comes from GRAPH_MEM_MCP_ALLOWED_ORIGINS, the transport's own Origin list (mcp-sdk-1.8.2 plan B1).
  # rack-cors answers every preflight 200 and sends the CORS headers only for a listed origin.
  describe "CORS preflight (rack-cors)" do
    def preflight(path, origin)
      options path, headers: { "HTTP_ORIGIN" => origin, "HTTP_ACCESS_CONTROL_REQUEST_METHOD" => "POST",
                               "HTTP_ACCESS_CONTROL_REQUEST_HEADERS" => "content-type,mcp-session-id,x-mcp-client" }
    end

    %w[/mcp /mcp/readonly /mcp/maintenance].each do |path|
      it "grants a listed origin CORS on #{path}" do
        with_env("GRAPH_MEM_MCP_ALLOWED_ORIGINS" => "http://localhost:3001") do
          preflight(path, "http://localhost:3001")

          expect(response).to have_http_status(:ok)
          expect(response.headers["access-control-allow-origin"]).to eq("http://localhost:3001")
          expect(response.headers["access-control-allow-methods"]).to include("POST")
          expect(response.headers["access-control-expose-headers"]).to include("Mcp-Session-Id")
        end
      end
    end

    it "lets a listed host-name origin complete the preflight and open a session" do
      with_env("GRAPH_MEM_MCP_ALLOWED_ORIGINS" => "http://synth-ui.localhost:3001") do
        preflight("/mcp", "http://synth-ui.localhost:3001")
        expect(response.headers["access-control-allow-origin"]).to eq("http://synth-ui.localhost:3001")

        expect(initialize_session("/mcp", headers: { "HTTP_ORIGIN" => "http://synth-ui.localhost:3001" })).to be_present
        expect(response.headers["access-control-allow-origin"]).to eq("http://synth-ui.localhost:3001")
      end
    end

    %w[http://localhost:5173 http://192.168.1.20:3000].each do |origin|
      it "grants an unlisted #{origin} no CORS, and the POST gets 403" do
        with_env("GRAPH_MEM_MCP_ALLOWED_ORIGINS" => "http://synth-ui.localhost:3001") do
          preflight("/mcp", origin)
          expect(response).to have_http_status(:ok)
          expect(response.headers).not_to have_key("access-control-allow-origin")

          initialize_session("/mcp", headers: { "HTTP_ORIGIN" => origin })
          expect(response).to have_http_status(:forbidden)
          expect(response.headers).not_to have_key("access-control-allow-origin")
          expect(response.headers["vary"]).to include("Origin")
        end
      end
    end

    it "leaves /api CORS as it was: localhost on any port still gets its headers" do
      preflight("/api/v1/memory_entities", "http://localhost:5173")

      expect(response.headers["access-control-allow-origin"]).to eq("http://localhost:5173")
      expect(response.headers["access-control-expose-headers"]).to include("X-Total-Count")
    end
  end
end
