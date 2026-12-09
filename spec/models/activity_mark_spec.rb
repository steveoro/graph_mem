# frozen_string_literal: true

require "rails_helper"

# Dream State R3-3b: the operator UI's and the REST API's latest activity, for the idle trigger.
RSpec.describe ActivityMark, type: :model do
  include ActiveSupport::Testing::TimeHelpers

  let(:start) { Time.zone.local(2026, 12, 9, 10, 0, 0) }

  before { described_class.reset_stamps! }
  after { described_class.reset_stamps! }

  def stamp_of(source) = described_class.find_by(source: source)&.active_at

  def tool_call(at)
    ToolInvocation.create!(tool_name: "search", client_id: "synth-client", outcome: "ok", duration_ms: rand(1..50),
                           argument_keys: [ "query" ], created_at: at)
  end

  it "writes a source's stamp at most once a minute per process, one row per source" do
    expect(described_class.stamp!("ui", at: start)).to be(true)
    expect(described_class.stamp!("ui", at: start + 59.seconds)).to be(false)
    expect(stamp_of("ui")).to eq(start)

    expect(described_class.stamp!("api", at: start + 30.seconds)).to be(true)
    expect(described_class.stamp!("ui", at: start + 1.minute)).to be(true)

    expect(stamp_of("ui")).to eq(start + 1.minute)
    expect(stamp_of("api")).to eq(start + 30.seconds)
    expect(described_class.count).to eq(2)
  end

  it "never moves a stamp back (another process's newer stamp stays)" do
    described_class.stamp!("ui", at: start + 5.minutes)
    described_class.reset_stamps! # another process, which hasn't stamped yet

    expect(described_class.stamp!("ui", at: start)).to be(true)
    expect(stamp_of("ui")).to eq(start + 5.minutes)
  end

  it "refuses an unknown source" do
    expect { described_class.stamp!("mcp") }.to raise_error(ArgumentError, /unknown activity source/)
  end

  it "reads the latest activity from the stamps and the MCP tool calls" do
    expect(described_class.latest_activity_at).to be_nil

    tool_call(start + 3.minutes)
    described_class.stamp!("api", at: start + 1.minute)
    expect(described_class.latest_activity_at).to eq(start + 3.minutes)

    described_class.stamp!("ui", at: start + 7.minutes)
    expect(described_class.latest_activity_at).to eq(start + 7.minutes)
  end

  # Graphy #238: the starter's last tick and the last wake live here too, and are never activity.
  it "keeps the starter's own marks, which never move back and never count as activity" do
    described_class.stamp!("ui", at: start)
    described_class.starter_mark!("starter", start + 10.minutes)
    described_class.starter_mark!("wake", start + 10.minutes)
    described_class.starter_mark!("starter", start + 5.minutes) # a tick a backlog performed out of order
    described_class.starter_mark!("starter", start + 15.minutes)

    expect(described_class.starter_mark("starter")).to eq(start + 15.minutes)
    expect(described_class.starter_mark("wake")).to eq(start + 10.minutes)
    expect(described_class.latest_activity_at).to eq(start)
    expect { described_class.starter_mark!("ui", start) }.to raise_error(ArgumentError, /unknown starter mark/)
    expect { described_class.stamp!("wake") }.to raise_error(ArgumentError, /unknown activity source/)
  end
end
