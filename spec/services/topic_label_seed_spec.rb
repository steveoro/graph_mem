# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1a: the vocabulary's seed, written once and never over an operator's decision.
RSpec.describe TopicLabelSeed do
  it "writes the 16 aspects and 32 themes once, each its own key, adopted" do
    expect(described_class.ensure!).to eq(48)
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
    expect(TopicLabel.where(source: "seed").count).to eq(48)
  end

  it "still writes a missing seed when a renamed seed left a second row with source seed" do
    described_class.ensure!
    flag = TopicLabel.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "seed")
    TopicLabel.find_by!(key: "backup").update!(status: "variant", variant_of: flag)
    TopicLabel.find_by!(key: "mock").destroy!

    expect(described_class.ensure!).to eq(1)
    expect(TopicLabel.find_by(key: "mock")).to have_attributes(source: "seed", status: "adopted")
  end

  it "makes an undecided learned row with a seed's key the seed" do
    learned = TopicLabel.create!(label: "factories", label_group: "theme", status: "counting", source: "learned")

    described_class.ensure!

    expect(learned.reload).to have_attributes(label: "factory", source: "seed", status: "adopted", key: "factory")
  end

  it "knows a seed's key in any form" do
    expect(described_class.seed_key?("Background Jobs")).to be(true)
    expect(described_class.seed_key?("retry policy")).to be(false)
  end
end
