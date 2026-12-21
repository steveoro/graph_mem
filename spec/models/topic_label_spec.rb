# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1a: a topic vocabulary row's key always follows its form, whoever writes the row.
RSpec.describe TopicLabel do
  it "sets the key from the label on create and on every later save" do
    row = described_class.create!(label: "Retry Policies", label_group: "theme", status: "counting", source: "learned")
    expect(row.key).to eq("retry policy")

    row.update!(label: "feature-toggles", source: "operator")
    expect(row.reload.key).to eq("featuretoggle")

    row.key = "something else"
    row.valid?
    expect(row.key).to eq("featuretoggle")
  end

  it "refuses a second row with the same key, whatever its form" do
    described_class.create!(label: "user factories", label_group: "theme", status: "counting", source: "learned")

    copy = described_class.new(label: "User Factory", label_group: "theme", status: "counting", source: "agent")
    expect(copy).not_to be_valid
    expect(copy.errors[:key]).to be_present
  end

  it "holds the form rules: 1-40 characters with a letter and no separator" do
    expect(described_class.clean("  Test   Fixtures ")).to eq("test fixtures")
    [ "billing|invoice", "a, b", "x;y", "1234", "", nil, 7, "x" * 41 ].each { |raw| expect(described_class.clean(raw)).to be_nil }

    row = described_class.new(label: "billing|invoice", label_group: "theme", status: "counting", source: "learned")
    expect(row).not_to be_valid
  end

  it "keeps a variant in its group and pointing at another row" do
    seed = described_class.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "learned")
    variant = described_class.new(label: "feature toggle", label_group: "theme", status: "variant", source: "learned")
    expect(variant).not_to be_valid

    variant.variant_of = seed
    expect(variant).to be_valid
    aspect = described_class.new(label: "synthaspect", label_group: "aspect", status: "variant", source: "learned", variant_of: seed)
    expect(aspect).not_to be_valid
    expect(described_class.new(label: "synth other", label_group: "theme", status: "counting", source: "learned", variant_of: seed)).not_to be_valid
  end
end
