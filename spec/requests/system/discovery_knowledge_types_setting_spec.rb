# frozen_string_literal: true

require "rails_helper"

# Dream State R3-1: the knowledge types list on Settings › Review policies, next to the dependency-like types.
RSpec.describe "Settings › Review policies › Knowledge entity types", type: :request do
  let(:default) { "Task, Issue, PossibleSolution, Step, Feature, BestPractice, TaskList, Workflow, ProjectPlan, Error, Documentation" }

  def save(value)
    patch system_settings_path, params: { tab: "review_policies", settings: { "discovery_knowledge_types" => value } }
  end

  before { sign_in_operator }

  it "shows the default with its help text, right after the dependency-like types" do
    get system_settings_path(tab: "review_policies")

    page = Nokogiri::HTML(response.body)
    field = page.at_css("[data-testid='field-discovery_knowledge_types']")
    expect(field.at_css("input")["value"]).to eq(default)
    expect(field.text).to include("Knowledge entity types", "validation")
    testids = page.css("[data-testid^='field-']").map { |node| node["data-testid"] }
    expect(testids.index("field-discovery_knowledge_types")).to eq(testids.index("field-dependency_like_types") + 1)
  end

  it "saves the list normalized, with one audit row, and the next read uses it" do
    save(" Task ,SynthNote,, task ")

    expect(response).to redirect_to(system_settings_path(tab: "review_policies"))
    expect(AppSettings.discovery_knowledge_types_list).to eq("Task, SynthNote")
    expect(DiscoveryKnowledgeTypes.current.match?("synthnote")).to be(true)
    log = AuditLog.find_by!(auditable_type: "AppSettings")
    expect(log.changed_fields).to eq("discovery_knowledge_types" => { "from" => default, "to" => "Task, SynthNote" })
  end

  it "refuses an entry naming Project with 422 and saves nothing" do
    save("Task, Project")

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include("Knowledge entity types not saved: Project")
    expect(AppSettings.discovery_knowledge_types_list).to eq(default)
  end

  it "accepts a blank list" do
    save("")

    expect(AppSettings.discovery_knowledge_types_list).to eq("")
    expect(DiscoveryKnowledgeTypes.current).to be_empty
  end
end
