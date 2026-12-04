# frozen_string_literal: true

require "rails_helper"

# The failure class of an [llm] line (Llm::FailureClass): a code from a fixed list, "other" for
# anything else, and never an error message. Every value is synthetic.
RSpec.describe Llm::UsageLog do
  let(:provider) { FakeProvider.new(name: "ollama") }

  def line_for(result, **extra)
    llm_usage_lines { described_class.record(task: :scan, provider: provider, inline: false, prompt: "zq7 prompt", result: result, **extra) }.sole
  end

  def failed(error) = { ok: false, text: nil, error: error, latency_ms: 1.0 }

  it "records no failure class for a call that worked" do
    expect(line_for({ ok: true, text: "fine", error: nil, latency_ms: 1.0 })).not_to have_key("failure_class")
  end

  {
    "the bridge's request errors" => %w[bridge_busy bridge_unauthorized bridge_bad_request bridge_error],
    "the bridge's own states" => %w[bridge_unreachable bridge_bad_response bridge_not_configured],
    "a 503 gate class" => %w[bridge_gate_stale bridge_features_missing bridge_tripped bridge_cli_missing],
    "an agent CLI failure" => %w[agent_cli_timeout agent_cli_quota agent_cli_rate_limited agent_cli_tool_use agent_cli_invalid_json],
    "a failed round trip or a too-long prompt" => %w[anonymization_round_trip_failed prompt_too_long],
    "Ollama" => %w[provider_unavailable]
  }.each do |kind, codes|
    it "records #{kind} as its own code" do
      expect(codes.map { |code| line_for(failed(code))["failure_class"] }).to eq(codes)
    end
  end

  it "records Ollama's two plain-text errors as codes" do
    expect([ "empty response", "prompt is blank" ].map { |error| line_for(failed(error))["failure_class"] }).to eq(%w[empty_response prompt_blank])
  end

  it "records a refusal's reason" do
    expect(Llm::CloudCall::REFUSALS.map { |reason| line_for(failed(reason), cloud: { refused: reason })["failure_class"] }).to eq(Llm::CloudCall::REFUSALS)
    expect(line_for(failed("inline_skipped"), cloud: { refused: "inline_skipped" })).to include("failure_class" => "inline_skipped", "refused" => "inline_skipped")
  end

  it "records 'other' for a code that isn't on the list, and for a call that raised" do
    expect([ "zq7_unlisted_code", nil, "", :bridge_busy_zq7 ].map { |error| line_for(failed(error))["failure_class"] }).to all(eq("other"))
    expect(line_for(nil)).to include("outcome" => "error", "failure_class" => "other")
  end

  it "never records an error message, a class name or a path" do
    messages = [ "Errno::ECONNREFUSED: connection refused to zq7-host", "/srv/zq7canary/app.rb: no such file", "bridge_busy: Zq7CanaryWidget failed" ]
    lines = messages.map { |message| line_for(failed(message)) }

    expect(lines.map { |line| line["failure_class"] }).to all(eq("other"))
    expect(lines.map(&:to_json).join).not_to match(/zq7-host|zq7canary|Zq7Canary|ECONNREFUSED|no such file/i)
  end

  it "keeps every code in the fixed list free of spaces, so a code can't carry text" do
    expect(Llm::FailureClass::ALL).to all(match(/\A[a-z_]+\z/))
    expect(Llm::FailureClass::ALL.uniq).to eq(Llm::FailureClass::ALL)
  end
end
