# frozen_string_literal: true

require "rails_helper"

# Settings › Summaries › Host setup (2026-12-03): the host command for the chains' profiles and models,
# the .env lines, and what still keeps calls off the bridge.
RSpec.describe Llm::HostSetup do
  let(:env) { {} }

  before do
    AppSettings.clear_cache
    AppSettings.llm_profile_claude_model = "zq7-claude"
    AppSettings.llm_profile_claude_backup_models = "zq7-claude-b1"
    AppSettings.llm_profile_devin_model = "zq7-devin"
    AppSettings.llm_profile_devin_backup_models = "zq7-devin-b1,zq7-devin,zq7-devin-b1"
  end

  after { AppSettings.clear_cache }

  def setup(**options) = described_class.new(env: env, container: false, root: "/path/to/graph_mem", **options)

  it "is unused while every chain is Ollama only" do
    expect(setup).to have_attributes(used?: false, profiles: {})
  end

  it "lists each profile once, in chain order, with its models and backups without repeats" do
    AppSettings.llm_chain_summary = "devin,claude,ollama"
    AppSettings.llm_chain_scan = "claude,ollama"
    AppSettings.llm_chain_judge = "devin"

    expect(setup.profiles).to eq("devin" => %w[zq7-devin zq7-devin-b1], "claude" => %w[zq7-claude zq7-claude-b1])
    expect(setup.command).to eq("cd /path/to/graph_mem && script/llm_bridge/setup.sh --profile devin:zq7-devin,zq7-devin-b1 " \
                                "--profile claude:zq7-claude,zq7-claude-b1")
  end

  it "resolves agent_cli to its profile and model, and keeps a profile with no model as a bare name" do
    AppSettings.llm_chain_scan = "agent_cli,ollama"
    AppSettings.llm_agent_cli_profile = "devin"
    AppSettings.llm_agent_cli_model = "zq7-legacy"
    AppSettings.llm_profile_devin_model = ""
    AppSettings.llm_chain_judge = "claude"
    AppSettings.llm_profile_claude_model = ""

    expect(setup.profiles).to eq("devin" => %w[zq7-legacy], "claude" => [])
    expect(setup.command).to end_with("--profile devin:zq7-legacy --profile claude")
    expect(setup.warnings).to include([ :blank_model, { profile: "claude" } ])
  end

  it "escapes the checkout, adds a non-default port, and drops the cd in the container" do
    AppSettings.llm_chain_scan = "claude"
    env["LLM_BRIDGE_URL"] = "http://127.0.0.1:8790"

    expect(setup(root: "/path/to/my graph_mem").command)
      .to eq("cd /path/to/my\\ graph_mem && script/llm_bridge/setup.sh --profile claude:zq7-claude,zq7-claude-b1 --port 8790")
    expect(setup(container: true).command).to eq("script/llm_bridge/setup.sh --profile claude:zq7-claude,zq7-claude-b1 --port 8790")
    expect(setup.env_lines.first).to eq("LLM_BRIDGE_URL=http://127.0.0.1:8790")
  end

  it "gives the .env lines for the host home, the container's from GRAPH_MEM_HOST_HOME" do
    expect(setup.env_lines).to eq([ "LLM_BRIDGE_URL=http://127.0.0.1:8765", "LLM_BRIDGE_TOKEN_FILE=#{Dir.home}/.local/state/agent-cli/bridge.token" ])

    env["GRAPH_MEM_HOST_HOME"] = "/path/to/host-home"
    expect(setup(container: true).env_lines.last).to eq("LLM_BRIDGE_TOKEN_FILE=/path/to/host-home/.local/state/agent-cli/bridge.token")
    env.delete("GRAPH_MEM_HOST_HOME")
    expect(setup(container: true).env_lines.last).to eq("LLM_BRIDGE_TOKEN_FILE=~/.local/state/agent-cli/bridge.token")
  end

  it "warns while summaries skip the bridge, no project has Cloud on, or graph_mem has no bridge URL" do
    AppSettings.llm_chain_summary = "claude,ollama"

    expect(setup.warnings).to eq([ [ :inline_off, {} ], [ :no_cloud_project, {} ], [ :bridge_unset, {} ] ])

    AppSettings.llm_inline_cloud_tasks = "summary"
    MemoryEntity.create!(name: "Gadget Project", entity_type: "Project", cloud_allowed: true)
    env["LLM_BRIDGE_URL"] = "http://127.0.0.1:8765"
    expect(setup.warnings).to be_empty
  end
end
