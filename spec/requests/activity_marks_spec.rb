# frozen_string_literal: true

require "rails_helper"

# Dream State R3-3b: operator-UI and REST API requests are activity for the idle trigger (ActivityMark);
# their live polls aren't (answer 18 of docs/plans/done/relation-discovery-plan.md).
RSpec.describe "Activity stamps", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:turbo) { { "Accept" => "text/vnd.turbo-stream.html" } }
  let(:json) { { "Accept" => "application/json" } }

  before { ActivityMark.reset_stamps! }
  after { ActivityMark.reset_stamps! }

  def stamps = ActivityMark.pluck(:source, :active_at).to_h

  context "signed in as the operator" do
    before { sign_in_operator }

    it "stamps a page as ui and a REST call as api, once a minute per source" do
      get review_path
      expect(stamps.keys).to eq(%w[ui])
      first = stamps["ui"]

      travel 30.seconds do
        get system_jobs_path
        expect(stamps["ui"]).to eq(first)
      end

      get "/api/v1/status", headers: json
      expect(response).to have_http_status(:ok)
      expect(stamps.keys).to contain_exactly("ui", "api")

      travel 61.seconds do
        get system_jobs_path
        expect(stamps["ui"]).to be > first
      end
    end

    it "never stamps a poll: the Background jobs cards, Review's live rail, a scan's progress" do
      scan = OperationProgress.start!(operation_type: "project_scan", total_count: rand(1..9))

      get system_jobs_cards_path, headers: turbo
      expect(response).to have_http_status(:ok)
      get review_live_path, headers: turbo
      expect(response).to have_http_status(:ok)
      get "/api/v1/scan/#{scan.operation_id}", headers: json
      expect(response).to have_http_status(:ok)

      expect(stamps).to be_empty
    end
  end

  it "never stamps a request that isn't signed in: the sign-in page, a page sent to it, a refused API call" do
    get operator_login_path
    get review_path
    expect(response).to redirect_to(operator_login_path)
    get "/api/v1/status", headers: json
    expect(response).to have_http_status(:unauthorized)

    expect(stamps).to be_empty
  end

  it "stamps an API call made with the bearer token" do
    ENV["GRAPH_MEM_MCP_TOKEN"] = "synthetic-token"
    get "/api/v1/status", headers: json.merge("Authorization" => "Bearer synthetic-token")

    expect(response).to have_http_status(:ok)
    expect(stamps.keys).to eq(%w[api])
  ensure
    ENV.delete("GRAPH_MEM_MCP_TOKEN")
  end
end
