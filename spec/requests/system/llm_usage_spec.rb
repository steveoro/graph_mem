# frozen_string_literal: true

require "rails_helper"

# Agent-CLI PR5, step U: the usage card in Settings › Summaries: per-day counts per task and
# provider, and each task's budget left. Numbers only: no prompt text, name or path.
RSpec.describe "System › Settings › LLM usage", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let!(:project) { MemoryEntity.create!(name: "Zq7Canary Project", entity_type: "Project", cloud_allowed: true) }
  let!(:widget) { fs_member!(project, "Zq7CanaryWidget", "Component") }
  let(:local) { FakeProvider.new(name: "ollama", result: { ok: true, text: "Zq7CanaryWidget answer", error: nil, latency_ms: 1.0 }) }

  before do
    allow(Rails).to receive(:cache).and_return(cache)
    AppSettings.clear_cache
    AppSettings.llm_profile_claude_model = "zq7-claude"
    allow(SummaryGenerationClient).to receive(:reset_instance!)
  end

  after { AppSettings.clear_cache }

  def card = Nokogiri::HTML(response.body).at_css("[data-testid='settings-llm-usage']")

  def call_judge
    prompt = Llm::Prompt.new.trusted("Judge:\n").data("Zq7CanaryWidget at /srv/zq7canary/app.rb").scoped(Llm::Scope.for_entities([ widget ]))
    with_llm_provider(local) { Llm::Router.generate(:judge, prompt, style: "concise") }
  end

  context "as the operator" do
    before { sign_in_operator }

    it "says there were no calls, and no budget set, by default" do
      get system_settings_path(tab: "summaries")

      expect(card.text).to include("LLM usage", "No LLM calls.", "summary: no budget set.", "judge: no budget set.")
    end

    it "counts calls, fallbacks and refusals per task and provider, today and the day before, with the budget left" do
      start_bridge_stub { [ 200, { ok: false, failure_class: "cli_quota" } ] }
      AppSettings.llm_chain_judge = "claude,ollama"
      AppSettings.llm_budget_judge_calls = 3
      travel_to(Time.zone.local(2026, 11, 3, 12)) { call_judge }
      travel_to(Time.zone.local(2026, 11, 4, 12)) do
        2.times { call_judge }
        AppSettings.llm_budget_judge_calls = 2
        call_judge
        get system_settings_path(tab: "summaries")
      end

      cells = ->(testid) { card.at_css("[data-testid='#{testid}']").css("td").map { |td| (td.at_xpath("./span[@data-testid]") || td).text } }
      # Calls, ok, errors, fallbacks, refused; then the estimated tokens.
      expect(cells.call("llm-usage-2026-11-04-judge-agent_cli").first(7)).to eq(%w[judge agent_cli 2 0 2 0 1])
      expect(cells.call("llm-usage-2026-11-04-judge-ollama").first(7)).to eq(%w[judge ollama 3 3 0 3 0])
      expect(cells.call("llm-usage-2026-11-04-judge-ollama").last.to_i).to be_positive
      expect(cells.call("llm-usage-2026-11-03-judge-agent_cli").drop(2).first).to eq("1")
      expect(card.at_css("[data-testid='llm-budget-judge']").text.squish).to eq("judge: calls 0 of 2 left, tokens - today.")
      expect(card.text).not_to include("Zq7Canary", "zq7canary", "/srv/", "Judge:")
    end

    it "labels each non-zero Errors and Refused cell with its breakdown, and leaves the zero cells alone" do
      line = { task: "scan", provider: "agent_cli", outcome: "error", est_in_tokens: 10, est_out_tokens: 0 }
      2.times { Llm::Usage.count(line.merge(failure_class: "bridge_unreachable")) }
      2.times { Llm::Usage.count(line.merge(failure_class: "bridge_busy")) }
      Llm::Usage.count(line.merge(failure_class: "agent_cli_timeout"))
      Llm::Usage.count(line.merge(failure_class: "budget_exhausted", refused: "budget_exhausted"))
      Llm::Usage.count(line.merge(task: "judge", provider: "ollama", outcome: "ok"))
      day = Llm::Budget.today.iso8601

      get system_settings_path(tab: "summaries")

      errors = card.at_css("[data-testid='setting-tip-llm-usage-#{day}-scan-agent_cli-errors']")
      button = card.at_css("[data-testid='setting-tip-button-llm-usage-#{day}-scan-agent_cli-errors']")
      expect(errors.text.squish).to eq("Bridge busy (too many calls at once) bridge_busy 2 Bridge not reachable bridge_unreachable 2 CLI timed out agent_cli_timeout 1")
      expect(errors.css(".system-info__item").map { |item| item.at_css("code").text }).to eq(%w[bridge_busy bridge_unreachable agent_cli_timeout])
      expect(errors["role"]).to eq("tooltip")
      expect(errors.key?("hidden")).to be(true)
      expect(button["aria-describedby"]).to eq(errors["id"])
      expect(button["aria-label"]).to eq("Errors: breakdown by reason")
      expect(button["type"]).to eq("button")
      expect(card.at_css("[data-testid='setting-tip-llm-usage-#{day}-scan-agent_cli-refused']").text.squish).to eq("Daily cloud budget used up budget_exhausted 1")
      # The fallbacks, the ok and the zero cells have no button, and a pair without failures has none at all.
      expect(card.css("button.system-info__button").size).to eq(2)
      expect(card.at_css("[data-testid='llm-usage-#{day}-judge-ollama']").css("button")).to be_empty
    end
  end

  it "has a label for every failure class and refusal reason" do
    labels = I18n.t("system.settings.summaries.usage.reasons")

    expect(Llm::FailureClass::ALL - labels.keys.map(&:to_s)).to be_empty
    expect(labels.keys.map(&:to_s) - Llm::FailureClass::ALL).to be_empty
  end

  it "refuses a guest (403)" do
    enable_guest!
    sign_in_guest
    get system_settings_path(tab: "summaries")

    expect(response).to have_http_status(:forbidden)
  end
end
