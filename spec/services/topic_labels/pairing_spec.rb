# frozen_string_literal: true

require "rails_helper"

# Dream State R4-2 (plan item 7, answers 34 and 46): two facts pair only when they share a theme that counts, if both
# have one; facts nearly the same text pair whatever their themes.
RSpec.describe TopicLabels::Pairing do
  let(:app) { fs_project!("SynthApp") }
  let(:service) { fs_member!(app, "SynthService") }
  let(:feature) { fs_member!(app, "SynthFeature") }
  let(:source) { fact(feature, "retry policy") }

  before { kc_enable! }

  # @return [MemoryObservation] a fact with these themes of its own
  def fact(entity, *themes, source: "pass", **attributes)
    @number = @number.to_i + 1
    fs_observe!(entity, "#{entity.name} statement number #{@number}.", **attributes).tap do |observation|
      themes.each { |theme| kc_assign!(observation, theme, source: source) }
    end
  end

  def pairs?(other, from: source, distance: 0.15) = described_class.new.pairs?(from, other, distance: distance)

  def label(form) = TopicLabel.find_by!(key: TopicLabel.key_for(form))

  it "is built only with knowledge consolidation on" do
    expect(described_class.build).to be_a(described_class)
    AppSettings.knowledge_consolidation_enabled = false
    expect(described_class.build).to be_nil
  end

  it "pairs two facts on two entities that share a theme, and not two that share none" do
    expect(pairs?(fact(service, "retry policy", "invoice"))).to be(true)
    expect(pairs?(fact(service, "invoice"))).to be(false)
  end

  it "counts an agent's or the operator's theme like the pass's" do
    expect(pairs?(fact(service, "retry policy", source: "agent"))).to be(true)
    expect(pairs?(fact(service, "invoice", source: "operator"))).to be(false)
  end

  it "counts own themes only: not one inherited from an entity or the root, and never an aspect" do
    TopicLabelSeed.ensure!
    kc_assign!(service, "retry policy", source: "operator")
    kc_assign!(app, "retry policy", source: "operator")
    other = fact(service, "invoice")
    [ source, other ].each { |observation| kc_assign!(observation, "implementation", source: "pass") }

    expect(pairs?(other)).to be(false)
  end

  it "pairs a fact with no theme as before, one with an aspect or an ignored theme alone included" do
    TopicLabelSeed.ensure!
    labelled = fact(service, "implementation")
    ignored = fact(service, "small talk")
    label("small talk").update!(status: "ignored")

    expect([ fact(service), labelled, ignored ].map { |other| pairs?(other) }).to all(be(true))
    expect(pairs?(fact(service, "invoice"), from: fact(feature))).to be(true)
  end

  it "reads a variant as the end of its chain" do
    other = fact(service, "retries")
    fact(service, "retry rule")
    expect(pairs?(other)).to be(false)

    label("retry rule").update!(status: "variant", variant_of: label("retry policy"))
    label("retries").update!(status: "variant", variant_of: label("retry rule"))
    expect(pairs?(other)).to be(true)
  end

  it "pairs two facts at 0.10 or nearer whatever their themes, and not without a distance" do
    other = fact(service, "invoice")

    expect([ 0.0, 0.10, 0.1001, nil ].map { |distance| pairs?(other, distance: distance) }).to eq([ true, true, false, false ])
  end

  it "reads one pair again after #load" do
    pairing = described_class.new
    other = fact(service, "invoice")
    expect(pairing.pairs?(source, other, distance: 0.15)).to be(false)
    kc_assign!(other, "retry policy", source: "operator")

    expect(pairing.pairs?(source, other, distance: 0.15)).to be(false)
    expect(pairing.load([ source, other ]).pairs?(source, other, distance: 0.15)).to be(true)
  end

  describe "the common theme limit" do
    let(:other) { fact(service, "retry policy") }

    # The source and `other`, then `common` more facts with the theme, up to `total` labelled facts.
    def labelled!(common:, total: 20)
      [ source, other ]
      (common - 2).times { fact(service, "retry policy") }
      (total - common).times { fact(service, "invoice") }
    end

    it "counts a theme at exactly the limit, and not one over it" do
      labelled!(common: 7)
      expect(pairs?(other)).to be(true)

      fact(service, "retry policy")
      expect(pairs?(other)).to be(false)
    end

    it "pairs a fact left with no theme that counts only within the bypass, not as a fact with no theme does" do
      labelled!(common: 8)

      expect(pairs?(other, distance: 0.10)).to be(true)
      expect(pairs?(other, distance: 0.11)).to be(false)
      expect(pairs?(fact(service), distance: 0.11)).to be(true)
    end

    it "still pairs two facts that share another theme under the limit" do
      labelled!(common: 8)
      [ source, other ].each { |observation| kc_assign!(observation, "ledger", source: "pass") }

      expect(pairs?(other)).to be(true)
    end

    it "has no limit under 20 labelled facts, and none at 100" do
      labelled!(common: 19, total: 19)
      expect(pairs?(other)).to be(true)

      fact(service, "retry policy")
      expect(pairs?(other)).to be(false)
      AppSettings.pairing_theme_max_percent = 100
      expect(pairs?(other)).to be(true)
    end

    it "reads the limit from its setting" do
      labelled!(common: 8)
      AppSettings.pairing_theme_max_percent = 40

      expect(pairs?(other)).to be(true)
    end

    it "counts active facts only, of those with a label that counts" do
      labelled!(common: 8)
      8.times { fact(service, "retry policy").mark_obsolete! }
      fact(service)
      fact(service, "small talk")
      label("small talk").update!(status: "ignored")
      expect(pairs?(other)).to be(false) # 8 of 20

      TopicLabelSeed.ensure!
      3.times { fact(service, "implementation") }
      expect(pairs?(other)).to be(true) # 8 of 23
    end

    it "counts a fact once that carries a theme and its variant" do
      labelled!(common: 7)
      kc_assign!(other, "retries", source: "agent")
      label("retries").update!(status: "variant", variant_of: label("retry policy"))

      expect(pairs?(other)).to be(true)
    end

    it "holds in a vocabulary with many variants" do
      labelled!(common: 8)
      12.times { |index| TopicLabel.create!(label: "synth name #{('a'..'l').to_a[index]}", label_group: "theme", status: "variant", source: "learned", variant_of: label("invoice")) }

      expect(pairs?(other)).to be(false)
    end

    it "is each project's own: a theme too common in one counts in another, by the source fact's project" do
      labelled!(common: 8)
      shop = fs_project!("SynthShop")
      cart = fact(fs_member!(shop, "SynthCart"), "retry policy")
      loose = fact(MemoryEntity.create!(name: "SynthLibrary", entity_type: "Service"), "retry policy")

      expect(pairs?(fact(shop, "retry policy"), from: cart)).to be(true)
      expect(pairs?(cart)).to be(false)
      expect(pairs?(other, from: cart)).to be(true)
      expect(pairs?(loose)).to be(false)
      expect(pairs?(other, from: loose)).to be(true)
    end

    it "reads the themes and each project's shares once, whatever the number of pairs" do
      labelled!(common: 8)
      facts = MemoryObservation.where(memory_entity: service).includes(:memory_entity).to_a
      pairing = described_class.new.load(facts + [ source ])
      queries = 0
      count = ->(*, payload) { queries += 1 unless payload[:cached] || payload[:name] == "SCHEMA" }

      ActiveSupport::Notifications.subscribed(count, "sql.active_record") do
        facts.each { |observation| pairing.pairs?(source, observation, distance: 0.15) }
      end

      expect(queries).to eq(3) # the setting, the labelled facts, the facts per theme
    end
  end
end
