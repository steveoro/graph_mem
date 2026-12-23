# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1a: the vocabulary's seed, written once and never over an operator's decision; R4-3b: its aliases.
RSpec.describe TopicLabelSeed do
  it "writes the 16 aspects and 32 themes once, each its own key, adopted" do
    expect(described_class.ensure!).to eq(94)
    expect(described_class.ensure!).to eq(0)

    expect(TopicLabel.where(source: "seed", status: "adopted", label_group: "aspect").pluck(:label)).to match_array(described_class::ASPECTS)
    expect(TopicLabel.where(source: "seed", status: "adopted", label_group: "theme").count).to eq(32)
    expect(TopicLabel.where(source: "seed").all? { |row| row.key == TopicLabel.key_for(row.label) }).to be(true)
  end

  it "never writes over a row the operator renamed, merged or ignored, and finds a renamed seed by its variant" do
    flag = TopicLabel.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "operator")
    TopicLabel.create!(label: "backup", label_group: "theme", status: "variant", source: "seed", variant_of: flag)
    TopicLabel.create!(label: "mock", label_group: "theme", status: "ignored", source: "seed", decided_by: "operator:synth@127.0.0.1",
                       decided_at: Time.current)

    described_class.ensure!

    expect(TopicLabel.find_by(key: "backup")).to have_attributes(status: "variant", variant_of_id: flag.id)
    expect(TopicLabel.find_by(key: "mock")).to have_attributes(status: "ignored")
    expect(TopicLabel.where(source: "seed", key: described_class::KEYS.to_a).count).to eq(48)
  end

  it "still writes a missing seed when a renamed seed left a second row with source seed" do
    described_class.ensure!
    flag = TopicLabel.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "seed")
    TopicLabel.find_by!(key: "backup").update!(status: "variant", variant_of: flag)
    TopicLabel.find_by!(key: "routing").destroy!

    expect(described_class.ensure!).to eq(1)
    expect(TopicLabel.find_by(key: "routing")).to have_attributes(source: "seed", status: "adopted")
  end

  it "makes an undecided learned row with a seed's key the seed" do
    learned = TopicLabel.create!(label: "factories", label_group: "theme", status: "counting", source: "learned")

    described_class.ensure!

    expect(learned.reload).to have_attributes(label: "factory", source: "seed", status: "adopted", key: "factory")
  end

  it "knows a seed's or an alias's key in any form" do
    expect([ "Background Jobs", "Docs" ].map { |form| described_class.seed_key?(form) }).to eq([ true, true ])
    expect([ "Background Jobs", "Docs" ].map { |form| described_class.alias_key?(form) }).to eq([ false, true ])
    expect(described_class.seed_key?("retry policy")).to be(false)
  end

  describe "the built-in aliases" do
    let(:match) { TopicLabelMatch.new(project_id: nil, cloud_capable: false) }

    def label(key) = TopicLabel.find_by!(key: TopicLabel.key_for(key))

    it "are 46 clean names of seeds, none a seed's key, no two with one key" do
      names = described_class::ALIASES.values.flatten
      expect(names.size).to eq(46)
      expect(names.map { |name| TopicLabel.clean(name) }).to eq(names)
      expect(described_class::ALIASES.keys - described_class::SEEDS.map(&:first)).to eq([])
      expect(described_class::ALIAS_KEYS.size).to eq(46)
      expect(described_class::ALIAS_KEYS & described_class::KEYS).to be_empty
    end

    it "read as their seed, an aspect's as the aspect" do
      described_class.ensure!
      expect(described_class::ALIASES.flat_map { |seed, names| names.map { |name| [ seed, match.map(name).label.label ] } }).to all(satisfy { |seed, read| seed == read })
      expect(label("docs")).to have_attributes(label_group: "theme", status: "variant", source: "seed", decided_at: nil)
      expect(match.map("docs").label).to be_aspect
    end

    it "reach a server whose seeds were written before them" do
      described_class.ensure!
      TopicLabel.where(status: "variant").delete_all
      expect(described_class.ensure!).to eq(46)
    end

    it "take an undecided row with their name, and no row the operator wrote, decided, merged or ignored" do
      flag = TopicLabel.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "learned")
      counting = TopicLabel.create!(label: "Unit tests", label_group: "theme", status: "counting", source: "agent", own_project_ids: [ 7 ],
                                    decided_by: "knowledge_consolidation:51") # R4-3d: asked about, no alias found
      adopted = TopicLabel.create!(label: "docker", label_group: "theme", status: "adopted", source: "learned")
      kept = { "job" => { status: "adopted", source: "operator" }, "cron" => { status: "counting", source: "learned", decided_at: Time.current },
               "login" => { status: "ignored", source: "learned" }, "lint" => { status: "variant", source: "learned", variant_of: flag } }
      kept.each { |form, attributes| TopicLabel.create!(label: form, label_group: "theme", **attributes) }

      expect { described_class.ensure! }.not_to(change { kept.keys.map { |form| label(form).attributes } })
      expect(counting.reload).to have_attributes(label: "unit test", status: "variant", source: "seed", variant_of: label("testing"), found_by_pass?: false)
      expect(adopted.reload).to have_attributes(status: "variant", variant_of: label("container"))
    end

    it "follow a renamed seed, and never point back at a theme the seed was merged into" do
      described_class.ensure!
      TopicLabelDecision.rename(label("cache"), "http cache")
      TopicLabel.find_by!(key: "docker").delete
      docker = TopicLabel.create!(label: "docker", label_group: "theme", status: "adopted", source: "learned")
      TopicLabelDecision.merge(label("container"), docker)

      expect(described_class.ensure!).to eq(0)
      expect(match.map("caching").label.label).to eq("http cache")
      expect(match.map("container").label).to eq(docker)
      expect(docker.reload.status).to eq("adopted")
    end
  end
end
