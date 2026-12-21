# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1b, plan item 5 (Explore): GET /api/v1/graph_data with a topic marks how each node carries it, and
# topic_mode=filter keeps only those entities and the part_of ancestors that join them to the view.
RSpec.describe "API V1 Graph Data: topics", type: :request do
  let!(:synth_app) { fs_project!("SynthApp") }
  let!(:controller) { fs_member!(synth_app, "SynthController") }
  let!(:layout) { fs_member!(controller, "SynthLayout") }
  let!(:model) { fs_member!(synth_app, "SynthModel") }
  let!(:store) { fs_member!(synth_app, "SynthStore") }

  before do
    TopicLabelSeed.ensure!
    kc_assign!(controller, "testing", source: "operator")
    kc_assign!(fs_observe!(model, "Model specs use factories."), "testing", source: "pass")
  end

  def nodes = response.parsed_body["elements"].select { |element| element["group"] == "nodes" }
  def matches = nodes.to_h { |node| [ node.dig("data", "label"), node.dig("data", "topic_match") ] }

  it "highlights: every node of the view, each matching one marked own, inherited or by a fact" do
    get "/api/v1/graph_data", params: { project_id: synth_app.id, topic: "Testing" }

    expect(response).to have_http_status(:ok)
    expect(matches).to eq("SynthApp" => nil, "SynthController" => "own", "SynthLayout" => "inherited", "SynthModel" => "facts", "SynthStore" => nil)
    expect(response.parsed_body["topic"]).to eq("id" => TopicLabel.find_by!(key: "testing").id, "label" => "testing", "group" => "aspect",
                                                "mode" => "highlight", "matched" => 3)
  end

  it "filters: only the matching entities and their part_of ancestors in the view, and the relations among them" do
    get "/api/v1/graph_data", params: { project_id: synth_app.id, topic: TopicLabel.find_by!(key: "testing").id, topic_mode: "filter" }

    expect(matches).to eq("SynthApp" => nil, "SynthController" => "own", "SynthLayout" => "inherited", "SynthModel" => "facts")
    edges = response.parsed_body["elements"].select { |element| element["group"] == "edges" }
    expect(edges.map { |edge| edge.dig("data", "source") }).to contain_exactly(controller.id.to_s, layout.id.to_s, model.id.to_s)
  end

  it "reads a variant's name as its canonical label, and refuses an unknown or ignored topic and a bad mode" do
    flag = TopicLabel.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "learned")
    TopicLabel.create!(label: "feature toggle", label_group: "theme", status: "variant", source: "learned", variant_of: flag)
    TopicLabel.create!(label: "synth noise", label_group: "theme", status: "ignored", source: "learned")
    kc_assign!(store, "feature flag", source: "operator")

    get "/api/v1/graph_data", params: { project_id: synth_app.id, topic: "feature toggles", topic_mode: "filter" }
    expect(matches).to eq("SynthApp" => nil, "SynthStore" => "own")

    [ { topic: "no such label" }, { topic: "synth noise" }, { topic: "testing", topic_mode: "dim" } ].each do |params|
      get "/api/v1/graph_data", params: params
      expect(response).to have_http_status(:unprocessable_content), params.inspect
    end
  end

  it "leaves the body as it was without a topic" do
    get "/api/v1/graph_data", params: { project_id: synth_app.id }

    expect(nodes.map { |node| node["data"].key?("topic_match") }).to all(be(false))
    expect(response.parsed_body).not_to have_key("topic")
  end
end
