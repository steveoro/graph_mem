# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1a: mapping a theme onto the vocabulary, with no LLM call, and the cloud rule for labels.
RSpec.describe TopicLabelMatch do
  let(:app) { fs_project!("SynthApp").tap { |root| root.update!(cloud_allowed: true) } }
  let(:kit) { fs_project!("SynthKit") }

  def theme!(label, status: "adopted", source: "learned", owners: [], variant_of: nil)
    TopicLabel.create!(label: label, label_group: "theme", status: status, source: source, own_project_ids: owners.map(&:id), variant_of: variant_of)
  end

  # Framed label text => its vector, answered below EmbeddingService#embed; any other label far from all of them.
  def stub_vectors(angles)
    configure_test_embeddings!
    allow(EmbeddingService.instance).to receive(:embed_with_retries) do |text, **|
      form = text.delete_suffix(", a topic of a software project")
      next kc_vector(angles.fetch(form)) if angles.key?(form)

      Array.new(EmbeddingHelper::DEFAULT_TEST_DIMS, 0.0).tap { |vector| vector[2 + (Digest::SHA256.hexdigest(form).to_i(16) % 700)] = 1.0 }
    end
  end

  before { TopicLabelSeed.ensure! }

  describe "#map" do
    it "goes by key, reads a variant as its canonical label, and drops a theme on an ignored label" do
      flag = theme!("feature flag", owners: [ app ])
      theme!("feature toggle", status: "variant", owners: [ app ], variant_of: flag)
      theme!("synth noise", status: "ignored", owners: [ app ])
      match = described_class.new(project_id: app.id, cloud_capable: false)

      expect(match.map("feature flags")).to have_attributes(label: flag, how: :key)
      expect(match.map("feature toggles")).to have_attributes(label: flag, how: :variant)
      expect(match.map("factories")).to have_attributes(label: TopicLabel.find_by!(key: "factory"), how: :key)
      expect(match.map("synth noise")).to be_nil
      expect(match.map("retry policy")).to have_attributes(label: nil, how: :new, key: "retry policy")
    end

    it "maps by embedding within the distance when the next nearest is the margin farther", :with_test_embeddings do
      flag = theme!("feature flag", owners: [ app ])
      theme!("release train", owners: [ app ])
      stub_vectors("feature flag" => 0.0, "flag switch" => kc_angle(0.04), "release train" => 1.5, "far flag" => kc_angle(0.08))
      match = described_class.new(project_id: app.id, cloud_capable: false)

      expect(match.map("flag switch")).to have_attributes(label: flag, how: :near)
      expect(match.map("far flag")).to have_attributes(label: nil, how: :new)
    end

    it "keeps a theme its own when a second adopted label is within the margin", :with_test_embeddings do
      theme!("feature flag", owners: [ app ])
      theme!("feature gate", owners: [ app ])
      stub_vectors("feature flag" => 0.0, "feature gate" => 2 * kc_angle(0.04), "flag gate" => kc_angle(0.04))
      match = described_class.new(project_id: app.id, cloud_capable: false)

      expect(match.map("flag gate")).to have_attributes(label: nil, how: :new)
    end

    it "never folds a seed into another seed", :with_test_embeddings do
      stub_vectors("authentication" => 0.0, "authorization" => kc_angle(0.01))
      match = described_class.new(project_id: app.id, cloud_capable: false)

      expect(match.map("authorization")).to have_attributes(label: TopicLabel.find_by!(key: "authorization"), how: :key)
    end

    it "stops asking for vectors after the embedding service fails once", :with_test_embeddings do
      theme!("feature flag", owners: [ app ])
      configure_test_embeddings!
      match = described_class.new(project_id: app.id, cloud_capable: false)

      expect(match.map("flag switch")).to have_attributes(how: :new)
      expect(match.map("flag toggle")).to have_attributes(how: :new)
      expect(EmbeddingService.instance).to have_received(:embed_with_retries).once
    end
  end

  describe "given the names' vectors", :with_test_embeddings do
    before do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      stub_vectors("feature flag" => 0.0, "release train" => 1.5)
    end

    it "folds the given names onto labels with a cached vector, and asks the embedding service for nothing" do
      flag = theme!("feature flag", owners: [ app ])
      theme!("release train", owners: [ app ])
      described_class.new(project_id: app.id, cloud_capable: false).vector("feature flag")
      RSpec::Mocks.space.proxy_for(EmbeddingService.instance).reset
      expect(EmbeddingService.instance).not_to receive(:embed)

      match = described_class.new(project_id: app.id, cloud_capable: false,
                                  vectors: { "flag switch" => kc_vector(kc_angle(0.04)), "train of releases" => kc_vector(1.5) })
      expect(match.map("flag switch")).to have_attributes(label: flag, how: :near)
      expect(match.map("train of releases")).to have_attributes(label: nil, how: :new)
      expect(match.map("flag toggle")).to have_attributes(label: nil, how: :new)
    end
  end

  describe "the cloud rule" do
    let(:pay) { fs_member!(app, "SynthPay") }

    def fact_prompt(root, cloud_capable:)
      match = described_class.new(project_id: root.id, cloud_capable: cloud_capable)
      labeller = KnowledgeConsolidation::Labeller.new(root, match)
      batch = labeller.fact_batches.first
      labeller.prompt(batch).to_s
    end

    it "never puts a cloud-off project's label in a cloud-allowed project's prompt: by a list, a mapping or a fold", :with_test_embeddings do
      billing = fs_member!(app, "SynthBilling")
      fact = fs_observe!(billing, "Ledger rows sync every night.")
      ledger = theme!("ledger sync", owners: [ kit ])
      theme!("billing sync", status: "variant", owners: [ app ], variant_of: ledger).then { |row| kc_assign!(fact, row.label, source: "pass") }
      fs_observe!(fs_member!(kit, "SynthKitStore"), "The store syncs its ledger.")
      stub_vectors("ledger sync" => 0.0, "ledger syncing" => kc_angle(0.02))

      cloud = described_class.new(project_id: app.id, cloud_capable: true)
      expect(cloud.learned_themes(80)).not_to include("ledger sync")
      expect(cloud.map("ledger syncing")).to have_attributes(label: nil, how: :new)
      expect(cloud.map("billing sync")).to have_attributes(label: have_attributes(label: "billing sync"))
      expect(cloud.project_themes([ app.id, billing.id ], 40)).to eq([ [ "billing sync", 1 ] ])
      expect(fact_prompt(app, cloud_capable: true)).to include("billing sync").and exclude("ledger sync")

      local = described_class.new(project_id: kit.id, cloud_capable: false)
      expect(local.learned_themes(80)).to include("ledger sync")
      expect(local.map("ledger syncing")).to have_attributes(label: ledger, how: :near)
      expect(fact_prompt(kit, cloud_capable: false)).to include("ledger sync")
    end

    it "drops a variant whose canonical label is ignored, cloud-safe or not" do
      ledger = theme!("ledger sync", status: "ignored", owners: [ kit ])
      theme!("billing sync", status: "variant", owners: [ app ], variant_of: ledger)

      expect(described_class.new(project_id: app.id, cloud_capable: true).map("billing sync")).to be_nil
      expect(described_class.new(project_id: kit.id, cloud_capable: false).map("billing sync")).to be_nil
    end

    it "keeps a learned label holding a member's name of its own projects out of every cloud-capable prompt" do
      kit.update!(cloud_allowed: true)
      fs_observe!(pay, "Payments retry on a webhook timeout.")
      fs_observe!(fs_member!(kit, "SynthKitStore"), "The store sends receipts.")
      theme!("synthpay webhook", owners: [ app ])
      theme!("retry policy", owners: [ app ])

      [ app, kit ].each do |root|
        expect(fact_prompt(root, cloud_capable: true)).to include("retry policy").and exclude("synthpay webhook")
      end
      expect(fact_prompt(kit, cloud_capable: false)).to include("synthpay webhook")
    end
  end
end
