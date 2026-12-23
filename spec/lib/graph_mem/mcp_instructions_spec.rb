# frozen_string_literal: true

require "rails_helper"

RSpec.describe GraphMem::McpInstructions do
  it "fits the 2,048-char limit and names the workflow on write profiles" do
    %i[default maintenance].each do |profile|
      text = described_class.for(profile)

      expect(text.length).to be <= 2048
      expect(text).to include("orient", "search", "persist")
    end
  end

  it "drops the persist sentence on the readonly profile" do
    text = described_class.for(:readonly)

    expect(text.length).to be <= 2048
    expect(text).to include("orient", "search")
    expect(text).not_to include("persist", "graph_write", "graph_edit")
  end

  it "opens every profile's text with the repo-agnostic trigger, before any step" do
    GraphMem::McpProfile::NAMES.each do |profile|
      expect(described_class.for(profile).lines.first).to start_with("Use graph_mem in EVERY coding task in ANY repository")
    end
  end

  it "sends every profile to the project's topics on read, and the write profiles on write" do
    read = "If `get_context` lists `topics`, load Conventions with `get_entities` and the `topics` this task needs: " \
           "a `search` that includes observations returns every fact."
    write = "If `get_context` lists `topics`, give the rule the ones that fit as `topics`."

    expect(GraphMem::McpProfile::NAMES.map { |profile| described_class.for(profile) }).to all(include(read))
    expect(%i[default maintenance].map { |profile| described_class.for(profile) }).to all(include(write))
    expect(described_class.for(:readonly)).not_to include(write)
  end

  it "names only tools advertised on each profile" do
    GraphMem::McpToolRegistry.load_all!
    tool_names = GraphMem::McpToolRegistry.tool_classes.map(&:tool_name)

    GraphMem::McpProfile::NAMES.each do |profile|
      advertised = GraphMem::McpToolRegistry.tool_classes_for(profile).select(&:mcp_advertised?).map(&:tool_name)
      named = described_class.for(profile).scan(/`([a-z_]+)`/).flatten & tool_names

      expect(named).to all(be_in(advertised)), "#{profile}: #{(named - advertised).inspect}"
    end
  end

  it "accepts profile strings and rejects unknown profiles" do
    expect(described_class.for("readonly")).to eq(described_class.for(:readonly))
    expect { described_class.for(:bogus) }.to raise_error(GraphMem::McpProfile::InvalidProfile)
  end
end
