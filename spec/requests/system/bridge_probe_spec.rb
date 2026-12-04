# frozen_string_literal: true

require "rails_helper"

# Agent-CLI PR4, step T: the "Host bridge" block in Settings › Summaries and its "Check now" button.
RSpec.describe "System › Settings › Host bridge", type: :request do
  let(:health) do
    { bridge_version: "1.0.0", profiles: { claude: { cli_ok: true, cli_realpath: "/path/to/zq7/claude", cli_version: "0.0.2 (Zq7 CLI)", missing_flags: [],
                                                     gate: { result: "PASS", passed_on: "2026-11-04", cli_version: "0.0.1 (Zq7 CLI)" },
                                                     gate_ok: true, tripped: false, reason: nil },
                                           devin: { cli_ok: true, cli_version: "0.0.9 (Zq7 CLI)", missing_flags: [ "--sandbox" ],
                                                    gate: { result: "PASS", passed_on: "2026-11-04", cli_version: "0.0.8 (Zq7 CLI)" },
                                                    gate_ok: false, tripped: false, reason: "features_missing" } } }
  end

  def block = Nokogiri::HTML(response.body).at_css("[data-testid='settings-bridge-probe']")

  context "as the operator" do
    before { sign_in_operator }

    it "shows only 'not configured' while LLM_BRIDGE_URL is unset" do
      saved = ENV.delete("LLM_BRIDGE_URL")
      get system_settings_path(tab: "summaries")

      expect(block.text).to include("Host bridge", "Not configured")
      expect(block.at_css("form")).to be_nil
    ensure
      ENV["LLM_BRIDGE_URL"] = saved if saved
    end

    it "offers Check now, and shows what the bridge said, with no path or token, only after a POST" do
      stub = start_bridge_stub { [ 200, health ] }
      get system_settings_path(tab: "summaries")
      expect(block.text).to include("Not checked yet")
      expect(stub.requests).to be_empty

      post system_bridge_probe_path

      expect(response).to have_http_status(:ok)
      expect(block.at_css("[data-testid='bridge-probe-profile-claude']").text.squish)
        .to eq("claude: CLI found (0.0.2 (Zq7 CLI)), gate PASS (passed on 2026-11-04 with 0.0.1 (Zq7 CLI)), usable.")
      expect(block.at_css("[data-testid='bridge-probe-profile-devin']").text.squish)
        .to eq("devin: CLI found (0.0.9 (Zq7 CLI)), gate PASS (passed on 2026-11-04 with 0.0.8 (Zq7 CLI)), not usable: this CLI build no longer " \
               "lists --sandbox, which the lockdown relies on. Run the host setup command again (Host setup, below): it re-runs the lockdown gate where needed.")
      expect(block.at_css("[data-testid='bridge-probe-rerun-claude']")).to be_nil
      expect(response.body).not_to include("/path/to/zq7", bridge_token)
      expect(stub.requests.size).to eq(1)
    end

    it "answers Turbo (the Check now button) with a stream that replaces only the Host bridge block" do
      stub = start_bridge_stub { [ 200, health ] }
      post system_bridge_probe_path, headers: { "Accept" => "text/vnd.turbo-stream.html, text/html, application/xhtml+xml" }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      streams = Nokogiri::HTML(response.body).css("turbo-stream")
      expect(streams.map { |stream| [ stream["action"], stream["target"] ] }).to eq([ [ "replace", "settings-bridge-probe" ] ])
      replaced = Nokogiri::HTML(streams.first.at_css("template").inner_html).at_css("#settings-bridge-probe")
      expect(replaced["data-testid"]).to eq("settings-bridge-probe")
      expect(replaced.at_css("[data-testid='bridge-probe-profile-claude']").text.squish).to start_with("claude: CLI found (0.0.2 (Zq7 CLI))")
      expect(replaced.at_css("[data-testid='bridge-probe-check']")).to be_present
      expect(response.body).not_to include("/path/to/zq7", bridge_token, "settings-form-summaries") # the block only, not the page
      expect(stub.requests.size).to eq(1)
    end

    it "answers a bare */* (curl, a script) with the Summaries page, not the stream" do
      start_bridge_stub { [ 200, health ] }
      post system_bridge_probe_path, headers: { "Accept" => "*/*" }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("settings-form-summaries")
      expect(block.at_css("[data-testid='bridge-probe-profile-claude']").text.squish).to start_with("claude: CLI found (0.0.2 (Zq7 CLI))")
    end

    it "says why the bridge isn't usable" do
      start_bridge_stub { [ 401, "" ] }
      post system_bridge_probe_path

      expect(block.text).to include("Not usable: bridge_unauthorized.")
    end
  end

  it "refuses a guest (403) without asking the bridge" do
    stub = start_bridge_stub { [ 200, health ] }
    enable_guest!
    sign_in_guest
    post system_bridge_probe_path

    expect(response).to have_http_status(:forbidden)
    expect(stub.requests).to be_empty
  end
end
