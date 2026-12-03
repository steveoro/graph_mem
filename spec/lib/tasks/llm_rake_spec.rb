# frozen_string_literal: true

require "rails_helper"
require "rake"

# Agent-CLI PR4, step T: bin/rails llm:bridge_probe.
RSpec.describe "llm:bridge_probe", type: :task do
  # Other specs run Rails.application.load_tasks again and again, which appends the task's action each
  # time: start from one definition.
  before do
    Rails.application.load_tasks unless Rake::Task.task_defined?("environment")
    Rake::Task["llm:bridge_probe"].clear if Rake::Task.task_defined?("llm:bridge_probe")
    load Rails.root.join("lib/tasks/llm.rake")
    Rake::Task["llm:bridge_probe"].reenable
  end

  def probe_output = capture_stdout { Rake::Task["llm:bridge_probe"].invoke }

  def capture_stdout
    output = StringIO.new
    saved = $stdout
    $stdout = output
    yield
    output.string
  ensure
    $stdout = saved
  end

  it "prints one line per profile, no path or token" do
    start_bridge_stub do
      [ 200, { bridge_version: "1.0.0", profiles: { claude: { cli_ok: true, cli_realpath: "/path/to/zq7/claude", cli_version: "0.0.2 (Zq7 CLI)",
                                                              gate: { result: "PASS", passed_on: "2026-11-04", cli_version: "0.0.1 (Zq7 CLI)" }, gate_ok: true, tripped: false },
                                                     devin: { cli_ok: true, gate: nil, gate_ok: false, tripped: true, reason: "tripped" },
                                                     zq7cli: { cli_ok: true, gate: nil, gate_ok: false, tripped: false, reason: "features_missing",
                                                               missing_flags: [ "--sandbox", "--config" ] } } } ]
    end

    text = probe_output

    expect(text.lines.map(&:chomp)).to eq([ "bridge: reachable (version 1.0.0)",
                                            "  claude: cli found (0.0.2 (Zq7 CLI)), gate PASS (passed on 2026-11-04 with 0.0.1 (Zq7 CLI)), usable",
                                            "  devin: cli found (?), gate none, not usable (tripped), TRIPPED",
                                            "  zq7cli: cli found (?), gate none, not usable (features_missing: --sandbox --config)" ])
    expect(text).not_to include("/path/to", bridge_token)
  end

  it "says when it isn't configured" do
    saved = ENV.delete("LLM_BRIDGE_URL")

    expect(probe_output).to eq("bridge: not configured (url_unset)\n")
  ensure
    ENV["LLM_BRIDGE_URL"] = saved if saved
  end
end
