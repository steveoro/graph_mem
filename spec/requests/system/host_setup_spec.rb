# frozen_string_literal: true

require "rails_helper"

# Settings › Summaries › Host setup (2026-12-03): a closed accordion with the host command, only while a
# chain uses the bridge.
RSpec.describe "System › Settings › Host setup", type: :request do
  def block = Nokogiri::HTML(response.body).at_css("[data-testid='settings-host-setup']")

  after { AppSettings.clear_cache }

  context "as the operator" do
    before do
      sign_in_operator
      AppSettings.clear_cache
    end

    it "says there is nothing to set up while every chain is Ollama only" do
      get system_settings_path(tab: "summaries")

      expect(block.at_css("details")).to be_nil
      expect(block.at_css("[data-testid='host-setup-unused']").text).to include("No chain here uses the host bridge")
    end

    it "shows the command for the chains' profiles and models, the .env lines and the warnings, closed, with a copy button" do
      AppSettings.llm_chain_summary = "devin,claude,ollama"
      AppSettings.llm_profile_devin_model = "zq7-devin"
      AppSettings.llm_profile_claude_model = "zq7-claude"

      get system_settings_path(tab: "summaries")

      details = block.at_css("details")
      expect(details["open"]).to be_nil
      expect(details.at_css("summary").text).to eq("Host setup")
      expect(details.at_css("[data-testid='host-setup-command']").text)
        .to end_with("script/llm_bridge/setup.sh --profile devin:zq7-devin --profile claude:zq7-claude")
      expect(details.at_css("[data-controller='clipboard'] [data-action='clipboard#copy']").text).to eq("Copy")
      expect(details.at_css("[data-testid='host-setup-env']").text).to start_with("LLM_BRIDGE_URL=http://127.0.0.1:")
      expect(details.css("[data-testid^='host-setup-warning-']").map { |item| item["data-testid"] })
        .to include("host-setup-warning-inline_off", "host-setup-warning-no_cloud_project")
    end
  end

  it "refuses a guest (403)" do
    enable_guest!
    sign_in_guest
    get system_settings_path(tab: "summaries")

    expect(response).to have_http_status(:forbidden)
  end
end
