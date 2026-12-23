# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1b, plan item 4 ("The Topic vocabulary page"): the labels by group and status, Rename, Merge into,
# Ignore and Restore on themes (TopicLabelDecision), Add alias on aspects too, no change set; and the Background jobs card.
RSpec.describe "System › Background jobs › Topic vocabulary", type: :request do
  let(:synth_app) { fs_project!("SynthApp") }
  let(:billing) { fs_member!(synth_app, "SynthBilling") }
  let!(:fact) { fs_observe!(billing, "Releases toggle features per tenant.") }
  let!(:toggle) { TopicLabel.create!(label: "feature toggle", label_group: "theme", status: "counting", source: "learned", own_project_ids: [ synth_app.id ]) }

  def html = Nokogiri::HTML(response.body)
  def row(key) = html.at_css("[data-testid='topic-label'][data-key='#{key}']")
  def toast(kind) = html.at_css("[data-testid='toast-#{kind}']")&.text.to_s.squish
  def theme(key) = TopicLabel.find_by!(key: key)
  def reads(target) = TopicLabels::Effective.new.facts([ target ], inherited: false)[target.id].map { |entry| entry.label.label }

  # The answer mapping (KnowledgeConsolidation::Answer#resolve!, through TopicLabelMatch's key step).
  def answer_maps(form)
    answer = KnowledgeConsolidation::Answer.parse({ fact.id.to_s => { aspects: [ "release" ], themes: [ form ], kind: "rule" } }.to_json, [ fact.id ])
    answer.resolve!(name_keys: Set.new, match: TopicLabelMatch.new(project_id: synth_app.id, cloud_capable: false)).entries[fact.id].themes.first
  end

  before do
    TopicLabelSeed.ensure!
    kc_assign!(fact, "feature toggle", source: "pass")
    sign_in_operator
  end

  it "lists the aspects, with Add alias only, and the themes by status, with their counts and aliases, and writes nothing" do
    toggle.update_columns(uses: 4, holders: 2, projects: 1, counted_at: Time.current)
    TopicLabel.create!(label: "feature switch", label_group: "theme", status: "variant", source: "learned", variant_of: toggle)

    expect { get system_topic_labels_path }.not_to(change { [ TopicLabel.count, ChangeSet.count, AuditLog.count ] })

    expect(response).to have_http_status(:ok)
    expect(html.at_css("h1").text).to include("Topic vocabulary")
    expect(html.css("[data-testid='topic-aspects'] [data-testid='topic-label']").size).to eq(16)
    expect(html.css("[data-testid='topic-aspects'] form").map { |form| form["action"] }).to all(end_with("/add_alias"))
    expect(row("testing").at_css("[data-testid='topic-label-aliases']").text.squish).to eq("Also: spec, test, test suite, unit test")
    expect(row("feature toggle").at_css("[data-testid='topic-label-aliases']").text.squish).to eq("Also: feature switch")
    expect(row("doc").at_css("[data-testid='topic-label-canonical']").text.squish).to eq("documentation")
    expect(html.css("#topic-label-targets option").map { |option| option["value"] }).to include("testing", "factory", "feature toggle").and exclude("docs")
    expect(row("feature toggle")["data-status"]).to eq("counting")
    expect(row("feature toggle").text.squish).to include("4 uses · 2 holders · 1 project")
    expect(row("feature toggle").at_css("[data-testid='btn-rename-topic-label']")).to be_present
    expect(row("feature switch").at_css("[data-testid='topic-label-canonical']").text.squish).to eq("feature toggle")
    expect(row("feature switch").at_css("[data-testid='btn-restore-topic-label']")).to be_present
    expect(html.at_css("[data-testid='topic-labels-last-count']").text).to include("Last count")
  end

  describe "Rename" do
    it "is read through by every assignment, keeps the old form as a name, makes no counting row and no change set" do
      expect { patch system_topic_label_path(toggle), params: { label: "Feature flags" } }.not_to(change { [ ChangeSet.count, AuditLog.count ] })
      follow_redirect!

      expect(toast("notice")).to include("every fact and entity now reads Feature flags")
      expect(toggle.reload).to have_attributes(label: "Feature flags", key: "feature flag", decided_by: be_present)
      expect(theme("feature toggle")).to have_attributes(status: "variant", source: "operator", variant_of_id: toggle.id)
      expect(reads(fact)).to eq([ "Feature flags" ])
      match = TopicLabelMatch.new(project_id: synth_app.id, cloud_capable: false)
      expect([ match.map("feature flag"), match.map("feature toggles") ].map(&:label)).to all(eq(toggle))
      expect([ answer_maps("feature flags"), answer_maps("Feature Toggle") ].map(&:label)).to all(eq(toggle))
      expect(TopicLabel.where(status: "counting").pluck(:id)).to eq([ toggle.id ])
    end

    it "changes the form only when its key is the same" do
      patch system_topic_label_path(toggle), params: { label: "Feature Toggles" }

      expect(toggle.reload).to have_attributes(label: "Feature Toggles", key: "feature toggle")
      expect(TopicLabel.where(variant_of_id: toggle.id)).to be_empty
    end

    it "keeps a renamed seed theme from being seeded again" do
      factory = theme("factory")
      patch system_topic_label_path(factory), params: { label: "test factory" }

      expect(TopicLabelSeed.ensure!).to eq(0)
      expect(TopicLabel.where(key: %w[factory test\ factory]).pluck(:id, :status)).to contain_exactly([ factory.id, "adopted" ], [ be_a(Integer), "variant" ])
    end

    it "refuses a form that is another label's or its variant's name and offers Merge into its canonical label" do
      flag = TopicLabel.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "learned")
      TopicLabel.create!(label: "feature switch", label_group: "theme", status: "variant", source: "learned", variant_of: flag)

      [ "feature flags", "feature switch" ].each do |form|
        patch system_topic_label_path(toggle), params: { label: form }
        expect(response).to redirect_to(system_topic_labels_path(merge: toggle.id, into: flag.id, form: form, anchor: "merge-offer"))
        follow_redirect!
        expect(toast("alert")).to include("is already a name of feature flag")
        expect(html.at_css("[data-testid='topic-label-merge-offer']").text).to include("Merge feature toggle into feature flag")
      end
      expect(toggle.reload).to have_attributes(label: "feature toggle", status: "counting")

      post system_merge_topic_label_path(toggle), params: { into_id: flag.id }
      expect(toggle.reload).to have_attributes(status: "variant", variant_of_id: flag.id)
    end

    it "renames back onto the old form by swapping the two rows" do
      patch system_topic_label_path(toggle), params: { label: "feature flag" }
      patch system_topic_label_path(toggle), params: { label: "feature toggle" }
      follow_redirect!

      expect(toast("notice")).to include("Renamed back")
      expect(toggle.reload).to have_attributes(label: "feature toggle", key: "feature toggle", status: "counting")
      expect(theme("feature flag")).to have_attributes(status: "variant", variant_of_id: toggle.id)
      expect(reads(fact)).to eq([ "feature toggle" ])
    end

    it "refuses a form the rules refuse" do
      patch system_topic_label_path(toggle), params: { label: "flags, toggles" }
      follow_redirect!

      expect(toast("alert")).to include("is not a label")
      expect(toggle.reload.label).to eq("feature toggle")
    end
  end

  describe "Merge into" do
    let!(:flag) { TopicLabel.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "learned") }

    it "makes the label a variant, so a variant of it reads as the end of its chain" do
      switch = TopicLabel.create!(label: "feature switch", label_group: "theme", status: "variant", source: "learned", variant_of: toggle)
      kc_assign!(fs_observe!(billing, "A switch per tenant."), "feature switch", source: "pass")

      post system_merge_topic_label_path(toggle), params: { into: "Feature Flags" }
      follow_redirect!

      expect(toast("notice")).to include("feature toggle is now a variant of feature flag")
      expect(TopicLabelMatch.new(project_id: synth_app.id, cloud_capable: false).read(switch.reload)).to eq(flag)
      expect(reads(fact)).to eq([ "feature flag" ])
    end

    it "takes an aspect as its target, and never one of its own variants" do
      own = TopicLabel.create!(label: "feature switch", label_group: "theme", status: "variant", source: "learned", variant_of: toggle)

      post system_merge_topic_label_path(toggle), params: { into: own.label }
      expect(flash[:alert]).to include("can't be merged into one of its own variants")
      expect(toggle.reload.status).to eq("counting")
      post system_merge_topic_label_path(toggle), params: { into: "tests" }
      expect(flash[:notice]).to include("feature toggle is now a variant of testing")
      expect(toggle.reload).to have_attributes(status: "variant", variant_of: theme("testing"), label_group: "theme")
      expect(reads(fact)).to eq([ "testing" ])
    end
  end

  describe "Add alias" do
    def add(label, name)
      post system_add_alias_topic_label_path(label), params: { alias: name }
      follow_redirect!
    end

    it "gives a theme or an aspect another name, which every lookup reads, and Restore takes it back" do
      expect { add(toggle, "Kill  switch") }.not_to(change { [ ChangeSet.count, AuditLog.count ] })
      expect(toast("notice")).to include('"Kill switch" is now an alias of feature toggle')
      expect(theme("kill switch")).to have_attributes(label: "Kill switch", label_group: "theme", status: "variant", source: "operator", variant_of: toggle, decided_by: be_present)
      expect(answer_maps("kill switches").label).to eq(toggle)
      expect(row("feature toggle").text.squish).to include("Also: Kill switch")

      add(theme("monitoring"), "observability")
      expect(TopicLabels::Filter.build([ "observability" ]).labels).to eq([ theme("monitoring") ])
      post system_restore_topic_label_path(theme("observability"))
      expect(theme("observability")).to have_attributes(status: "adopted", variant_of_id: nil)
    end

    it "takes an ignored label's name: that label becomes the alias" do
      noise = TopicLabel.create!(label: "synth noise", label_group: "theme", status: "ignored", source: "learned")
      add(toggle, "synth noise")
      expect(noise.reload).to have_attributes(status: "variant", variant_of_id: toggle.id, decided_at: be_present)
    end

    it "offers to merge a theme that has the name into the label, an aspect too" do
      switch = TopicLabel.create!(label: "feature switch", label_group: "theme", status: "adopted", source: "learned")
      add(theme("testing"), "feature switches")

      expect(toast("alert")).to include('"feature switches" is a theme of its own')
      offer = html.at_css("[data-testid='topic-label-merge-offer']")
      expect(offer.text.squish).to include("feature switch is a theme of its own. Merge feature switch into testing")
      post offer.at_css("form")["action"], params: { into_id: offer.at_css("input[name='into_id']")["value"] }
      expect(switch.reload).to have_attributes(status: "variant", variant_of: theme("testing"))
    end

    it "refuses another label's alias, naming the label, its own names, an aspect's and a bad form" do
      rows = TopicLabel.order(:id).map(&:attributes)
      { "docs" => '"docs" is already an alias of documentation', "Feature toggles" => "is already a name of feature toggle",
        "testing" => '"testing" is an aspect', "a | b" => "is not a label" }.each do |name, message|
        add(toggle, name)
        expect(toast("alert")).to include(message)
        expect(html.at_css("[data-testid='topic-label-merge-offer']")).to be_nil
      end
      add(theme("documentation"), "docs")
      expect(toast("alert")).to include('Nothing changed: "docs" is already a name of documentation')
      expect(TopicLabel.order(:id).map(&:attributes)).to eq(rows)
    end

    it "leaves a restored built-in alias a counting theme, which the seed doesn't take again" do
      post system_restore_topic_label_path(theme("docker"))
      expect(theme("docker")).to have_attributes(status: "counting", variant_of_id: nil, decided_at: be_present)
      expect { TopicLabelSeed.ensure! }.not_to(change { theme("docker").attributes })
    end
  end

  it "Ignore hides a label everywhere, and Restore brings it back" do
    post system_ignore_topic_label_path(toggle)

    expect(toggle.reload.status).to eq("ignored")
    expect(reads(fact)).to eq([])
    expect(TopicLabelMatch.new(project_id: synth_app.id, cloud_capable: false).map("feature toggle")).to be_nil
    expect(TopicAssignment.where(memory_observation_id: fact.id).count).to eq(1)

    post system_restore_topic_label_path(toggle)
    follow_redirect!

    expect(toast("notice")).to include("no pass folds it into another label again")
    expect(toggle.reload).to have_attributes(status: "counting", decided_at: be_present)
    expect(reads(fact)).to eq([ "feature toggle" ])
  end

  # R4-3d (KnowledgeConsolidation::Aliases): `decided_by` with no `decided_at` is the pass's mark, not a decision.
  it "says which aliases the pass found, and nothing on a word it only asked about; Restore takes one back" do
    mark = { decided_by: "knowledge_consolidation:51", decided_at: nil }
    TopicLabel.create!(label: "feature switch", label_group: "theme", status: "variant", source: "learned", variant_of: toggle, **mark)
    toggle.update!(**mark)

    get system_topic_labels_path
    expect(html.css("[data-testid='topic-label-found']").map { |hint| hint.text.squish }).to eq([ "An alias the consolidation pass found." ])
    expect(row("feature switch").at_css("[data-testid='topic-label-found']")).to be_present
    expect(html.text).not_to include("Decided")

    post system_restore_topic_label_path(theme("feature switch"))
    follow_redirect!
    expect(theme("feature switch")).to have_attributes(status: "counting", decided_by: start_with("operator:"), decided_at: be_present)
    expect(html.at_css("[data-testid='topic-label-found']")).to be_nil
    expect(row("feature switch").text.squish).to include("Decided")
  end

  it "refuses every action on an aspect but an alias" do
    testing = theme("testing")

    patch system_topic_label_path(testing), params: { label: "tests" }
    expect(flash[:alert]).to include("Aspects are fixed in code")
    post system_merge_topic_label_path(testing), params: { into: "release" }
    post system_ignore_topic_label_path(testing)
    expect(testing.reload).to have_attributes(label: "testing", status: "adopted", decided_at: nil)
  end

  it "answers a guest with 403 everywhere and changes nothing" do
    reset!
    enable_guest!
    sign_in_guest

    { get: system_topic_labels_path, patch: system_topic_label_path(toggle), post: system_ignore_topic_label_path(toggle) }.to_a.push([ :post, system_add_alias_topic_label_path(toggle) ]).each do |verb, path|
      send(verb, path, params: { label: "feature flag" })
      expect(response).to have_http_status(:forbidden), "#{verb} #{path}"
    end
    expect(toggle.reload).to have_attributes(label: "feature toggle", status: "counting")
  end

  it "shows the card's counts and the newest pass's digest on Background jobs" do
    TopicLabel.create!(label: "synth noise", label_group: "theme", status: "ignored", source: "learned")
    toggle.update_columns(counted_at: Time.current)
    report = MaintenanceReport.create!(report_type: "knowledge_consolidation_run",
                                       data: { "finished_at" => Time.current.iso8601, "digest" => "Consolidation: 3 facts and 1 entities labelled in SynthApp" })

    get system_jobs_path

    expect(html.at_css("[data-testid='topic-labels-aspects']").text.squish).to eq("Aspects: 16 (a closed list)")
    expect(html.at_css("[data-testid='topic-labels-themes']").text.squish).to eq("Themes: 32 adopted · 1 counting · 46 variants · 1 ignored")
    expect(html.at_css("[data-testid='topic-labels-counted']").text).to include("Last count")
    expect(html.at_css("[data-testid='topic-labels-link']")["href"]).to eq(system_topic_labels_path)
    expect(html.at_css("[data-testid='compaction-consolidation']").text.squish).to include("Consolidation: 3 facts and 1 entities labelled in SynthApp.")
    expect(KnowledgeConsolidationDigest.line).to include(report_id: report.id, uuid: nil, undone: false)
  end
end
