# frozen_string_literal: true

require "rails_helper"

# The per-day counters of the usage card, and their breakdown by failure class and refusal reason.
RSpec.describe Llm::Usage do
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:day) { Llm::Budget.today }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  def count(outcome: "error", failure_class: nil, refused: nil, provider: "agent_cli", task: "scan", **extra)
    described_class.count({ task: task, provider: provider, outcome: outcome, failure_class: failure_class, refused: refused,
                            est_in_tokens: 10, est_out_tokens: 0 }.compact.merge(extra))
  end

  it "counts errors per failure class and refusals per reason, per task and provider" do
    2.times { count(failure_class: "bridge_unreachable") }
    2.times { count(failure_class: "bridge_busy") }
    count(failure_class: "agent_cli_timeout")
    count(failure_class: "provider_unavailable", provider: "ollama")
    count(failure_class: "bridge_busy", task: "judge")
    count(failure_class: "cloud_not_allowed", refused: "cloud_not_allowed")
    2.times { count(failure_class: "budget_exhausted", refused: "budget_exhausted") }
    count(outcome: "ok")

    table = described_class.day(day, breakdown: true)

    expect(table["scan"]["agent_cli"]).to include(calls: 6, ok: 1, errors: 5, refused: 3,
                                                  error_classes: { "bridge_busy" => 2, "bridge_unreachable" => 2, "agent_cli_timeout" => 1 },
                                                  refusals: { "cloud_not_allowed" => 1, "budget_exhausted" => 2 })
    expect(table["scan"]["ollama"]).to include(errors: 1, error_classes: { "provider_unavailable" => 1 }, refusals: {})
    expect(table["judge"]["agent_cli"]).to include(errors: 1, error_classes: { "bridge_busy" => 1 })
  end

  it "lists the classes in the fixed vocabulary's order" do
    count(failure_class: "agent_cli_timeout")
    count(failure_class: "bridge_busy")

    expect(described_class.day(day, breakdown: true)["scan"]["agent_cli"][:error_classes].keys).to eq(%w[bridge_busy agent_cli_timeout])
  end

  it "counts an unlisted or missing failure class as 'other', and leaves an unlisted refusal out of the breakdown" do
    count(failure_class: "zq7_unlisted")
    count
    count(refused: "zq7_unlisted_reason")

    pair = described_class.day(day, breakdown: true)["scan"]["agent_cli"]
    expect(pair).to include(errors: 2, refused: 1, error_classes: { "other" => 2 }, refusals: {})
  end

  it "keeps the plain shape without a breakdown, and reads each shape with one read_multi" do
    count(failure_class: "bridge_busy")
    allow(cache).to receive(:read_multi).and_call_original

    expect(described_class.day(day)["scan"]["agent_cli"].keys).to eq(described_class::FIELDS)
    expect(described_class.day(day, breakdown: true)["scan"]["agent_cli"].keys).to eq(described_class::FIELDS + %i[error_classes refusals])
    expect(cache).to have_received(:read_multi).twice
  end

  it "counts nothing for a provider or task it doesn't know, and shows zeros without a readable cache" do
    count(failure_class: "bridge_busy", provider: "zq7_other")
    count(failure_class: "bridge_busy", task: "zq7_task")
    expect(described_class.day(day, breakdown: true)).to eq({})

    allow(cache).to receive(:read_multi).and_raise(StandardError)
    expect(described_class.day(day, breakdown: true)).to eq({})
  end

  it "counts what Llm::UsageLog writes" do
    provider = FakeProvider.new(name: "agent_cli")
    Llm::UsageLog.record(task: :scan, provider: provider, inline: false, prompt: "zq7", result: { ok: false, error: "agent_cli_timeout" })
    Llm::UsageLog.record(task: :scan, provider: provider, inline: false, prompt: "", result: { ok: false, error: "budget_exhausted" }, cloud: { refused: "budget_exhausted" })

    expect(described_class.day(day, breakdown: true)["scan"]["agent_cli"]).to include(errors: 1, refused: 1, error_classes: { "agent_cli_timeout" => 1 },
                                                                                     refusals: { "budget_exhausted" => 1 })
  end
end
