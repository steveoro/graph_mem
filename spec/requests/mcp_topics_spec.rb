# frozen_string_literal: true

require "rails_helper"
require "json-schema"

# Dream State R4-3a and R4-3b (docs/plans/done/knowledge-consolidation-plan.md item 5) over HTTP, on the three profiles:
# retrieval by topic, the label lookup, the answers against the output schemas, what an unlabelled graph still answers,
# and an agent's labels and fixes on the facts it writes.
RSpec.describe "MCP retrieval by topic", type: :request do
  let(:paths) { %w[/mcp /mcp/readonly /mcp/maintenance] }
  let(:synth_app) { fs_project!("SynthApp") }
  let(:shop) { fs_project!("SynthShop") }
  let(:blog) { fs_project!("SynthBlog") }

  before do
    host! "localhost"
    GraphMem::OfficialMcp.reset!
  end

  after do
    GraphMem::OfficialMcp.reset!
    AgentContext.delete_all
  end

  def rpc(path, method, params, session: nil)
    headers = { "CONTENT_TYPE" => "application/json", "HTTP_ACCEPT" => "application/json, text/event-stream", "Mcp-Session-Id" => session }.compact
    post path, params: { jsonrpc: "2.0", id: 1, method: method, params: params }.to_json, headers: headers
    response.parsed_body["result"]
  end

  # @return [String] the id of this example's one session on the profile
  def session(path)
    @sessions ||= {}
    @sessions[path] ||= begin
      rpc(path, "initialize", { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "SynthClient", version: "1" } })
      response.headers["Mcp-Session-Id"]
    end
  end

  # @return [Hash] the tool's structured answer, checked against its output schema; the envelope of an error
  def call_tool(path, name, arguments = {})
    result = rpc(path, "tools/call", { name: name, arguments: arguments }, session: session(path))
    return JSON.parse(result.dig("content", 0, "text")) if result["isError"]

    result["structuredContent"].tap { |body| expect(JSON::Validator.fully_validate(GraphMem::McpOutputSchemas.for(name), body)).to eq([]) }
  end

  # Three projects whose factory facts sit on differently named entities, one of them labelled "test factories", which
  # reads as "factory"; each entity also has a nearer fact about something else.
  def three_projects!
    TopicLabelSeed.ensure!
    TopicLabel.create!(label: "test factory", label_group: "theme", status: "variant", source: "learned", variant_of: TopicLabel.find_by!(key: "factory"))
    { [ synth_app, "SynthApp Conventions" ] => "factory", [ shop, "SynthShop Core" ] => "factory", [ blog, "SynthBlog Specs" ] => "test factories" }.map do |(root, name), label|
      entity = fs_member!(root, name)
      facts = [ "The user factory of #{root.name} builds an admin.", "Its traits are few in #{root.name}." ].map { |text| fs_observe!(entity, text) }
      facts.each { |fact| kc_place!(fact, 0.2) && kc_assign!(fact, label, source: "pass") }
      kc_place!(fs_observe!(entity, "Users of #{root.name} sign in by email."), 0.05)
      [ entity, facts ]
    end
  end

  it "compares the user factories of every project with one search and one load, whatever the active context", :with_test_embeddings do
    projects = three_projects!
    fs_member!(synth_app, "User Factory Tour", "Note").tap { |entity| kc_place!(fs_observe!(entity, "Users visit the plant."), 0.01) }
    allow(EmbeddingService.instance).to receive(:embed).and_return(kc_vector(0.0))

    paths.each do |path|
      call_tool(path, "set_context", { entity_id: synth_app.id })
      found = call_tool(path, "search", { query: "User factory", topics: [ "factory" ] })
      expect(found).to include("mode" => "summary", "topics_unknown" => [])
      expect(found["results"].map { |row| [ row["entity_id"], row["project_id"] ] }).to match_array(projects.map { |entity, _facts| [ entity.id, entity.project_id ] })

      loaded = call_tool(path, "get_entities", { entity_ids: found["results"].pluck("entity_id"), topics: [ "factory" ] })
      expect(loaded["entities"].to_h { |row| [ row["entity_id"], row["observations"].pluck("observation_id") ] })
        .to eq(projects.to_h { |entity, facts| [ entity.id, facts.map(&:id) ] })
      expect(loaded["entities"]).to all(include("observations_truncated" => true))
    end
  end

  it "lists by topic, by a subtree given by name, and finds labels, on each profile" do
    projects = three_projects!
    hub = projects.first.first

    paths.each do |path|
      listed = call_tool(path, "search", { topics: [ "Factories" ], include: [ "observations" ] })
      expect(listed["mode"]).to eq("topics")
      expect(listed["results"].map { |row| [ row["name"], row["topic_facts"], row["observations"].size ] })
        .to eq([ [ "SynthApp Conventions", 2, 2 ], [ "SynthBlog Specs", 2, 2 ], [ "SynthShop Core", 2, 2 ] ])
      expect(call_tool(path, "search", { subtree_entity_id: "SynthApp" })["results"].pluck("entity_id")).to eq([ hub.id, synth_app.id ])
      labels = call_tool(path, "search", { list_topics: true, query: "test factories", project_id: blog.id })
      expect(labels["results"].first).to include("label" => "factory", "variants" => [ "test factory" ], "match" => "key", "facts" => 2, "entities" => 1)
      call_tool(path, "set_context", { entity_id: blog.id })
      expect(call_tool(path, "get_context")["topics"]).to eq("aspects" => [], "themes" => [ { "label" => "factory", "facts" => 2, "entities" => 1 } ])
      call_tool(path, "set_context", { entity_id: nil })
    end
  end

  it "answers a wrong argument with a validation error that says what is accepted" do
    [ [ "get_entities", { entity_ids: [ synth_app.id ], kinds: [ "bug" ] }, /kinds must be among rule/ ],
      [ "get_entities", { entity_ids: [ synth_app.id ], topics: Array.new(11) { |index| "label #{index}" } }, /1 to 10 labels/ ],
      [ "search", { list_topics: true, topics: [ "release" ] }, /takes only `query`, `project_id`, `page` and `per_page`/ ],
      [ "search", { topics: [ "release" ], as_of: "2026-12-01" }, /temporal bounds require a query/ ] ].each do |name, arguments, message|
      expect(call_tool("/mcp/readonly", name, arguments)).to include("category" => "validation", "message" => match(message))
    end
  end

  describe "labels on write" do
    let(:hub) { fs_member!(synth_app, "SynthApp Conventions", "BestPractice") }

    before { kc_enable! }

    # @return [Hash] the one fact's result
    def write_fact(path, text, **fields)
      call_tool(path, "graph_write", { operations: [ { type: "create_observation", entity_id: hub.id, text_content: text }.merge(fields) ] })
        .fetch("results").sole.fetch("result")
    end

    it "is offered where graph_write is, on operations and on observations" do
      offered = paths.to_h do |path|
        tool = rpc(path, "tools/list", {}, session: session(path))["tools"].find { |row| row["name"] == "graph_write" }
        [ path, tool && %w[operations observations].map { |key| tool.dig("inputSchema", "properties", key, "items", "properties").keys & %w[topics fixes] } ]
      end
      expect(offered).to eq("/mcp" => [ %w[topics fixes] ] * 2, "/mcp/readonly" => nil, "/mcp/maintenance" => [ %w[topics fixes] ] * 2)
    end

    it "maps an aspect, a seed's plural and a near form, drops an entity's name, and the fact is found by its label", :with_test_embeddings do
      fs_member!(synth_app, "SynthBilling")
      TopicLabelSeed.ensure!
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      frame = ->(form) { format(TopicLabelMatch::FRAME, form) }
      vectors = { frame["changelog"] => kc_vector(0.0), frame["change log file"] => kc_vector(kc_angle(0.04)) }
      allow(EmbeddingService.instance).to receive(:embed_with_retries) { |text, **| vectors.fetch(text) { kc_vector(1.5) } }
      TopicLabelMatch.new(project_id: nil, cloud_capable: false).vector("changelog")

      %w[/mcp /mcp/maintenance].each do |path|
        written = write_fact(path, "Release notes come from factories (#{path}).", topics: [ "release", "Factories", "SynthBilling" ])
        labels = [ { "label" => "release", "group" => "aspect", "from" => "own" }, { "label" => "factory", "group" => "theme", "from" => "own" } ]
        expect(written).to include("topics" => labels, "topics_dropped" => [ { "topic" => "SynthBilling", "reason" => "names an entity, a project or a person" } ])
        expect(written).not_to have_key("topics_mapped")

        near = write_fact(path, "One line per change (#{path}).", topics: [ "change log file" ])
        expect(near).to include("topics" => [ { "label" => "changelog", "group" => "theme", "from" => "own" } ],
                                "topics_mapped" => [ { "given" => "change log file", "used" => "changelog", "by" => "near" } ])

        read = call_tool(path, "get_entities", { entity_ids: [ hub.id ], topics: [ "factory" ] })["entities"].sole["observations"]
        expect(read.pluck("observation_id")).to include(written["observation_id"]).and exclude(near["observation_id"])
      end
      expect(TopicLabel.where(source: "agent")).to be_empty
    end

    it "links a fix to the issue it resolves, reads it back, and refuses a wrong id with nothing written" do
      booking = fs_member!(synth_app, "SynthBooking")
      issue = fs_observe!(booking, "The SynthBooking clash check ignores the assessor.")

      %w[/mcp /mcp/maintenance].each do |path|
        FactResolution.delete_all
        written = write_fact(path, "The SynthBooking clash check now tests the assessor (#{path}).", fixes: [ issue.id ])
        expect(written).to include("fixes_linked" => [ issue.id ])
        expect(FactResolution.sole).to have_attributes(issue_observation_id: issue.id, fix_observation_id: written["observation_id"], source: "agent")
        read = call_tool(path, "get_entities", { entity_ids: [ booking.id ] })["entities"].sole["observations"].sole
        expect(read["fixed_by"].to_s).to include(written["observation_id"].to_s)

        answer = call_tool(path, "graph_write", { operations: [ { type: "create_observation", entity_id: hub.id, text_content: "Synthetic fix.", fixes: [ 0 ] } ] })
        expect(answer).to include("category" => "validation", "retriable" => false, "message" => match(/0 \(no such fact\)/), "next_move" => match(/\ANothing was written/))
      end
      expect(hub.memory_observations.count).to eq(2)
    end

    it "refuses topics of a wrong type with a validation error, and writes nothing" do
      answer = call_tool("/mcp", "graph_write", { operations: [ { type: "create_observation", entity_id: hub.id, text_content: "Synthetic rule.", topics: [ 7 ] } ] })
      expect(answer).to include("category" => "validation", "message" => match(/topics/))
      expect(hub.memory_observations.count).to eq(0)
    end
  end

  it "answers as before R4 on a graph with no labels and links, a work log and a long list included" do
    hub = fs_member!(synth_app, "SynthApp Conventions")
    21.times { |index| fs_observe!(hub, "Synthetic convention #{index}.", perspective: ("experience" if index.zero?)) }
    fact_keys = MemoryObservationSerializer.call(hub.memory_observations.first).keys.map(&:to_s)
    entity_keys = %w[entity_id name entity_type description created_at updated_at observations_truncated observations]
    envelope = %w[version next_move context]

    loaded = call_tool("/mcp", "get_entities", { entity_ids: [ hub.id ] })
    expect(loaded.keys).to match_array(%w[entities relations missing_entity_ids relation_scope] + envelope)
    expect(loaded["entities"].sole.keys).to eq(entity_keys)
    expect(loaded["entities"].sole["observations"].map(&:keys)).to all(eq(fact_keys))
    found = call_tool("/mcp", "search", { query: "convention", include: [ "observations" ] })
    expect(found.keys).to match_array(%w[mode entities pagination retrieval] + envelope)
    expect(found["entities"].sole["observations"].map(&:keys)).to all(eq(fact_keys))
    call_tool("/mcp", "set_context", { entity_id: synth_app.id })
    expect(call_tool("/mcp", "get_context")).not_to have_key("topics")
  end
end
