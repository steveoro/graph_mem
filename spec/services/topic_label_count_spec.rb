# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1b, plan item 4 ("Growth"): the vocabulary's count, adoptions and folds, with no LLM call.
RSpec.describe TopicLabelCount do
  let(:app) { fs_project!("SynthApp") }
  let(:shop) { fs_project!("SynthShop") }
  let(:billing) { fs_member!(app, "SynthBilling") }
  let(:cart) { fs_member!(shop, "SynthCart") }
  let(:ledger) { fs_member!(shop, "SynthLedger") }

  before { TopicLabelSeed.ensure! }

  def theme!(label, status: "counting", source: "learned", variant_of: nil)
    TopicLabel.create!(label: label, label_group: "theme", status: status, source: source, variant_of: variant_of)
  end

  # `uses` facts carrying the label, spread over the holders in turn.
  def use!(label, holders, uses, source: "pass")
    Array.new(uses) { |index| kc_assign!(fs_observe!(holders[index % holders.size], "#{label} statement #{index} on #{holders.size}."), label, source: source) }
  end

  # Framed label text => its vector; any other label far from all of them (as in topic_label_match_spec).
  def stub_vectors(angles)
    configure_test_embeddings!
    allow(EmbeddingService.instance).to receive(:embed_with_retries) do |text, **|
      form = text.delete_suffix(", a topic of a software project")
      next kc_vector(angles.fetch(form)) if angles.key?(form)

      Array.new(EmbeddingHelper::DEFAULT_TEST_DIMS, 0.0).tap { |vector| vector[2 + (Digest::SHA256.hexdigest(form).to_i(16) % 700)] = 1.0 }
    end
  end

  it "recounts uses, holders, projects and own words from the assignments, with no audit row and no change set" do
    use!("retry policy", [ billing, cart ], 4)
    kc_assign!(ledger, "retry policy", source: "operator")
    gone = use!("retry policy", [ billing ], 1).sole.memory_observation
    gone.update_columns(status: "obsolete")

    expect { described_class.call }.not_to(change { [ AuditLog.count, ChangeSet.count ] })

    expect(TopicLabel.find_by!(key: "retry policy")).to have_attributes(uses: 5, holders: 3, projects: 2, own_project_ids: [ app.id, shop.id ].sort,
                                                                         counted_at: be_present, status: "counting")
  end

  it "counts an agent's row as its project's own words, as an answer's, and the operator's not" do
    kc_assign!(fs_observe!(billing, "Payments retry twice."), "retry policy", source: "agent")
    kc_assign!(fs_observe!(cart, "The cart retries once."), "retry policy", source: "operator")

    described_class.call

    expect(TopicLabel.find_by!(key: "retry policy").own_project_ids).to eq([ app.id ])
  end

  describe "adoption" do
    it "adopts a counting theme at the three bars, and not below any of them" do
      use!("retry policy", [ billing, cart, ledger ], 10)
      use!("short uses", [ billing, cart, ledger ], 9)
      use!("few holders", [ billing, cart ], 10)
      use!("one project", [ cart, ledger, fs_member!(shop, "SynthStock") ], 10)

      expect(described_class.call["adopted"]).to eq([ "retry policy" ])
      expect(TopicLabel.where(key: [ "short us", "few holder", "one project" ]).pluck(:status)).to all(eq("counting"))
    end

    it "never adopts a label holding a Project root's name, or a member's name of one of its own projects" do
      pay = fs_member!(app, "SynthPay")
      use!("synthpay webhook", [ pay, billing, cart ], 10)
      use!("synthshop checkout", [ billing, cart, ledger ], 10)

      expect(described_class.call["adopted"]).to be_empty
      expect(TopicLabel.where(key: [ "synthpay webhook", "synthshop checkout" ]).pluck(:status)).to all(eq("counting"))
    end

    it "counts two near counting themes together under the more used one", :with_test_embeddings do
      use!("feature flag", [ billing, cart ], 6)
      use!("feature toggle", [ ledger ], 4)
      # R4-3d: a pass that asked about them and found no alias changes nothing here.
      TopicLabel.where(status: "counting").update_all(decided_by: "knowledge_consolidation:51")
      stub_vectors("feature flag" => 0.0, "feature toggle" => kc_angle(0.03))

      expect(described_class.call["adopted"]).to eq([ "feature flag" ])
      toggle = TopicLabel.find_by!(key: "feature toggle")
      expect(toggle).to have_attributes(status: "variant", variant_of: TopicLabel.find_by!(key: "feature flag"), found_by_pass?: false)
    end

    it "adopts a theme whose own uses fall short with the uses of its variants" do
      flag = theme!("feature flag")
      theme!("feature toggle", status: "variant", variant_of: flag)
      use!("feature flag", [ billing, cart ], 6)
      use!("feature toggle", [ ledger ], 4)

      expect(described_class.call["adopted"]).to eq([ "feature flag" ])
      expect(flag.reload).to have_attributes(uses: 10, holders: 3, projects: 2)
      expect(TopicLabel.find_by!(key: "feature toggle")).to have_attributes(uses: 4, holders: 1, projects: 1)
    end
  end

  describe "folds" do
    it "folds a counting theme within the distance and the margin only, writing only its row", :with_test_embeddings do
      flag = theme!("feature flag", status: "adopted")
      theme!("feature gate", status: "adopted")
      near = use!("flag switch", [ billing ], 2).first
      use!("flag gate", [ billing ], 1)
      use!("far flag", [ billing ], 1)
      # R4-3d: a pass asked about each, and found no alias. They fold as before, and don't read as an alias it found.
      TopicLabel.where(status: "counting").update_all(decided_by: "knowledge_consolidation:51")
      stub_vectors("feature flag" => 0.0, "feature gate" => 2 * kc_angle(0.045), "flag switch" => -kc_angle(0.04),
                   "flag gate" => kc_angle(0.045), "far flag" => -kc_angle(0.08))
      assignments = TopicAssignment.order(:id).pluck(:id, :topic_label_id, :memory_observation_id)

      expect(described_class.call["folded"]).to eq([ "flag switch" ])

      switch = TopicLabel.find_by!(key: "flag switch")
      expect(switch).to have_attributes(status: "variant", variant_of_id: flag.id, decided_at: nil, found_by_pass?: false)
      expect(TopicLabel.where(key: [ "flag gate", "far flag" ]).pluck(:status)).to all(eq("counting"))
      expect(TopicAssignment.order(:id).pluck(:id, :topic_label_id, :memory_observation_id)).to eq(assignments)
      expect(TopicLabelMatch.new(project_id: app.id, cloud_capable: false).read(near.topic_label.reload)).to eq(flag)
      expect(TopicLabels::Effective.new.facts([ near.memory_observation ], inherited: false)[near.memory_observation_id].map { |entry| entry.label.label })
        .to eq([ "feature flag" ])
    end

    it "folds a theme a cloud-allowed project used only into a cloud-safe label, and never one the operator restored", :with_test_embeddings do
      app.update!(cloud_allowed: true)
      ledger_label = theme!("ledger sync", status: "adopted").tap { |row| row.update_columns(own_project_ids: [ shop.id ]) }
      use!("ledger syncing", [ billing ], 1)
      use!("ledger synced", [ cart ], 1)
      theme!("ledger synching").tap { |row| row.update_columns(decided_at: Time.current, decided_by: "operator:synth") }
      stub_vectors("ledger sync" => 0.0, "ledger syncing" => kc_angle(0.02), "ledger synced" => -kc_angle(0.02),
                   "ledger synching" => kc_angle(0.01))

      expect(described_class.call["folded"]).to eq([ "ledger synced" ])
      expect(TopicLabel.find_by!(key: "ledger synced").variant_of).to eq(ledger_label)
      expect(TopicLabel.where(key: [ "ledger syncing", "ledger synching" ]).pluck(:status)).to all(eq("counting"))
    end
  end

  # Dream State R4-3a: `search`'s label lookup embeds its query only, so every label's vector is cached here.
  it "caches the vector of every label but the ignored ones, the aspects' included", :with_test_embeddings do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    record_embedding_calls!
    TopicLabel.find_by!(key: "backup").update!(status: "ignored")
    described_class.call

    forms = TopicLabel.pluck(:label)
    expect(TopicLabelMatch.new(project_id: nil, cloud_capable: false).cached_vectors(forms).keys).to match_array(forms - [ "backup" ])
  end
end
