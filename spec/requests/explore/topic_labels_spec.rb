# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1b, plan item 5 (Explore): the panel's topic labels. Add and remove on an entity and on a fact,
# each an undoable explore.topic_label change set; an add over a pass's or an agent's row replaces it in the same
# set; Relabel clears the state rows and keeps the operator's labels; the guest reads them and can't edit.
RSpec.describe "Explore topic labels", type: :request do
  let(:synth_app) { fs_project!("SynthApp") }
  let(:controller) { fs_member!(synth_app, "SynthController") }
  let!(:layout) { fs_member!(controller, "SynthLayout") }
  let!(:fact) { fs_observe!(layout, "The layout's specs build records with a fixture.") }

  def add(target, name)
    path = target.is_a?(MemoryEntity) ? explore_entity_topic_labels_path(target) : explore_observation_topic_labels_path(target)
    post path, params: { name: name }, headers: stream_headers
  end

  def undo(set) = ChangeSetUndo.call(set.uuid, actor: "operator:synth@127.0.0.1")
  def rows(target) = TopicAssignment.where(target.is_a?(MemoryEntity) ? { memory_entity_id: target.id } : { memory_observation_id: target.id })
  def origins(target) = rows(target).includes(:topic_label).map { |row| [ row.topic_label.label, row.source ] }.sort
  def panel = Nokogiri::HTML(turbo_stream_for("update", "entity-panel").at_css("template").inner_html)

  before { TopicLabelSeed.ensure! }

  it_behaves_like "an operator-only Explore write", -> { post explore_entity_topic_labels_path(layout), params: { name: "view" }, headers: stream_headers }
  it_behaves_like "an operator-only Explore write", -> { post explore_observation_topic_labels_path(fact), params: { name: "fixture" }, headers: stream_headers }
  it_behaves_like "an operator-only Explore write", -> { delete explore_entity_topic_label_path(layout, TopicLabel.find_by!(key: "view")), headers: stream_headers }
  it_behaves_like "an operator-only Explore write", -> { post relabel_explore_entity_path(layout), headers: stream_headers }

  context "as the operator" do
    before { sign_in_operator }

    it "adds a label to an entity and removes it, each in an explore.topic_label set with an Undo" do
      add(layout, "Views")

      expect(response).to have_http_status(:ok)
      expect(toast_text).to include("Label 'view' added to 'SynthLayout'.")
      expect(origins(layout)).to eq([ [ "view", "operator" ] ])
      added = ChangeSet.sole
      expect(added).to have_attributes(kind: "explore.topic_label", subject_id: layout.id)
      expect(added.audit_logs.pluck(:auditable_type, :action)).to eq([ [ "TopicAssignment", "create" ] ])
      expect(panel.at_css("[data-testid='entity-panel-topic-label'][data-label='view']").text).to include("own (yours)")
      expect(graph_changed_payload).to eq("removed" => [], "changed" => [ layout.id.to_s ])

      delete explore_entity_topic_label_path(layout, TopicLabel.find_by!(key: "view")), headers: stream_headers
      expect(toast_text).to include("Label 'view' removed from 'SynthLayout'.")
      expect(rows(layout)).to be_empty
      expect(undo(ChangeSet.order(:id).last)).to be_ok
      expect(origins(layout)).to eq([ [ "view", "operator" ] ])
      expect(undo(added)).to be_ok
      expect(rows(layout)).to be_empty
    end

    it "adds a new theme typed in as the operator's adopted label, and its Undo leaves the label row" do
      add(fact, "Tenant Isolation")

      label = TopicLabel.find_by!(key: "tenant isolation")
      expect(label).to have_attributes(label: "Tenant Isolation", label_group: "theme", status: "adopted", source: "operator")
      expect(origins(fact)).to eq([ [ "Tenant Isolation", "operator" ] ])
      expect(panel.at_css("[data-testid='entity-panel-fact-label'][data-label='Tenant Isolation']")).to be_present

      expect(undo(ChangeSet.sole)).to be_ok
      expect(rows(fact)).to be_empty
      expect(label.reload).to be_persisted
    end

    it "replaces a pass's or an agent's row with the operator's in the same set; the Undo puts it back; Relabel keeps his" do
      kc_assign!(fact, "fixture", source: "pass")
      kc_assign!(layout, "view", source: "agent")
      ConsolidationFact.create!(memory_observation: fact, content_sha: KnowledgeConsolidation.sha(fact.content), classified_at: Time.current)
      ConsolidationEntity.create!(memory_entity: layout, content_sha: "synthetic", classified_at: Time.current)

      add(fact, "fixtures")
      set = ChangeSet.sole
      expect(origins(fact)).to eq([ [ "fixture", "operator" ] ])
      expect(set.audit_logs.order(:id).pluck(:auditable_type, :action)).to eq([ %w[TopicAssignment delete], %w[TopicAssignment create] ])

      expect(undo(set)).to be_ok
      expect(origins(fact)).to eq([ [ "fixture", "pass" ] ])

      add(fact, "fixture")
      add(layout, "view")
      expect(origins(layout)).to eq([ [ "view", "operator" ] ])
      post relabel_explore_entity_path(layout), headers: stream_headers
      expect(toast_text).to include("asks again for 1 facts and 1 entities")
      expect(ConsolidationFact.count).to eq(0)
      expect([ origins(fact), origins(layout) ]).to eq([ [ [ "fixture", "operator" ] ], [ [ "view", "operator" ] ] ])
    end

    it "replaces the row of a variant of the label added, and says an own label is already there" do
      flag = TopicLabel.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "learned")
      TopicLabel.create!(label: "feature toggle", label_group: "theme", status: "variant", source: "learned", variant_of: flag)
      kc_assign!(fact, "feature toggle", source: "pass")

      add(fact, "feature flag")
      expect(origins(fact)).to eq([ [ "feature flag", "operator" ] ])

      expect { add(fact, "Feature Toggles") }.not_to change(ChangeSet, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(toast_text).to include("'feature flag' is already your label here")
    end

    it "refuses a label the rules refuse, an ignored label, and a retired fact" do
      TopicLabel.create!(label: "synth noise", label_group: "theme", status: "ignored", source: "learned")

      add(layout, "a, b")
      expect(toast_text).to include("Not a label")
      add(layout, "synth noise")
      expect(toast_text).to include("'synth noise' is ignored on this server")
      fact.mark_obsolete!(reason: "synthetic")
      add(fact, "fixture")
      expect(toast_text).to include("Only active observations can be changed.")
      expect([ TopicAssignment.count, ChangeSet.count ]).to eq([ 0, 0 ])
    end

    it "refuses to remove a label from a retired fact" do
      kc_assign!(fact, "fixture", source: "pass")
      fact.mark_obsolete!(reason: "synthetic")

      delete explore_observation_topic_label_path(fact, TopicLabel.find_by!(key: "fixture")), headers: stream_headers

      expect(toast_text).to include("Only active observations can be changed.")
      expect([ TopicAssignment.count, ChangeSet.count ]).to eq([ 1, 0 ])
    end

    it "shows the entity's own labels and the inherited ones with where they come from, and each fact's own" do
      kc_assign!(controller, "implementation", source: "operator")
      kc_assign!(layout, "testing", source: "pass")
      kc_assign!(fact, "fixture", source: "pass")

      get entity_panel_path(layout)

      html = Nokogiri::HTML(response.body)
      labels = html.css("[data-testid='entity-panel-topic-label']").to_h { |item| [ item["data-label"], item.text.squish ] }
      expect(labels).to eq("testing" => "testing own (the labelling pass) ×", "implementation" => "implementation from SynthController")
      expect(html.css("[data-testid='entity-panel-fact-label']").map(&:text)).to eq([ "fixture" ])
      expect(html.at_css("[data-testid='entity-panel-relabel']")).to be_present
    end
  end

  it "shows a guest the labels, read-only" do
    kc_assign!(layout, "testing", source: "pass")
    kc_assign!(fact, "fixture", source: "pass")
    enable_guest!
    sign_in_guest

    get entity_panel_path(layout)

    html = Nokogiri::HTML(response.body)
    expect(html.css("[data-testid='entity-panel-topic-label']").map { |item| item["data-label"] }).to eq([ "testing" ])
    expect(html.css("[data-testid='entity-panel-fact-label']").map(&:text)).to eq([ "fixture" ])
    expect(html.css("[data-testid='entity-panel-remove-topic-label'], [data-testid='entity-panel-relabel'], " \
                    "[data-testid='entity-panel-add-topic-label'], [data-testid='entity-panel-remove-fact-label']")).to be_empty
  end
end
