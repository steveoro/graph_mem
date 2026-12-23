# frozen_string_literal: true

require "rails_helper"

RSpec.describe "GraphMem workflow prompts" do
  it "defines orient and persist as static prompts" do
    expect(OrientPrompt.metadata).to include(name: "orient")
    expect(OrientPrompt.new.messages.dig(0, :content, :text)).to include("get_context", "set_context")

    expect(PersistPrompt.metadata).to include(name: "persist")
    expect(PersistPrompt.new.messages.dig(0, :content, :text)).to include("graph_write", "possible_duplicate")
  end

  it "defines recall with a required topic" do
    expect(RecallPrompt.metadata[:arguments]).to include(
      name: "topic",
      description: "Keywords or subject to recall",
      required: true
    )
    expect(RecallPrompt.new.messages(topic: "GraphMem").dig(0, :content, :text)).to include(
      "GraphMem",
      "search",
      "get_entities"
    )
  end

  it "points orient at the memory homes" do
    expect(OrientPrompt.new.messages.dig(0, :content, :text)).to include("Conventions", "User Preferences")
  end

  it "makes recall search by file paths and resolve missing values" do
    expect(RecallPrompt.new.messages(topic: "SynthWidget").dig(0, :content, :text)).to include(
      "file paths",
      "find that value"
    )
  end

  it "makes persist supersede old rules and record provenance" do
    expect(PersistPrompt.new.messages.dig(0, :content, :text)).to include("supersede: true", "valid_until", "source")
  end

  it "names the project's topics in every workflow prompt" do
    texts = [ OrientPrompt.new.messages, RecallPrompt.new.messages(topic: "SynthWidget"), PersistPrompt.new.messages ].map { |messages| messages.dig(0, :content, :text) }

    expect(texts[0]).to include("If get_context listed topics, pass the ones this task needs as topics.")
    expect(texts[1]).to include("For an entity with a topic_outline, pass the topics this task needs.")
    expect(texts[2]).to include("If get_context listed topics, add the ones that fit as topics (at most 2 aspects and 3 themes)",
                                "never the name of a file, class, setting or project")
  end

  it "gives every workflow prompt a situational description" do
    expect(OrientPrompt.metadata[:description]).to start_with("Run at the start of a task")
    expect(RecallPrompt.metadata[:description]).to start_with("Run before choosing a convention")
    expect(PersistPrompt.metadata[:description]).to start_with("Run before your final reply")
  end

  describe "ApplicationPrompt.mcp_metadata" do
    it "raises ArgumentError for unknown profile names" do
      klass = Class.new(ApplicationPrompt)
      expect { klass.mcp_metadata(profiles: %i[default bogus]) }
        .to raise_error(ArgumentError, /Unknown MCP profiles: bogus/)
    end

    it "raises ArgumentError for an empty profile list" do
      klass = Class.new(ApplicationPrompt)
      expect { klass.mcp_metadata(profiles: []) }
        .to raise_error(ArgumentError, /At least one MCP profile is required/)
    end

    it "inherits mcp_profiles from the superclass" do
      parent = Class.new(ApplicationPrompt)
      parent.mcp_metadata(profiles: %i[default maintenance])
      child = Class.new(parent)

      expect(child.mcp_profiles).to eq(%i[default maintenance])
    end

    it "defaults an undeclared subclass to all profiles via ApplicationPrompt" do
      undeclared = Class.new(ApplicationPrompt)
      expect(undeclared.mcp_profiles).to eq(GraphMem::McpProfile::NAMES)
    end
  end
end
