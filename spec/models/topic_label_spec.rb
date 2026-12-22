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

  it "writes a label's row, or finds the one with its key that another writer put there" do
    row = described_class.write_or_find!("retry policy", label_group: "theme", status: "counting", source: "agent", own_project_ids: [ 7 ])
    expect(row).to have_attributes(key: "retry policy", source: "agent", previously_new_record?: true)

    found = described_class.write_or_find!("retry policies", label_group: "theme", status: "counting", source: "learned")
    expect(found).to eq(row).and have_attributes(label: "retry policy", source: "agent", previously_new_record?: false)
    expect { described_class.write_or_find!("a | b", label_group: "theme", status: "counting", source: "agent") }.to raise_error(ActiveRecord::RecordInvalid)
  end

  it "adds a project that used its own words once, and none to a seed" do
    row = described_class.create!(label: "retry policy", label_group: "theme", status: "counting", source: "learned", own_project_ids: [ 9 ])
    2.times { row.used_by!(4) }
    expect(row.reload.own_project_ids).to eq([ 4, 9 ])

    seed = described_class.create!(label: "factory", label_group: "theme", status: "adopted", source: "seed")
    expect { seed.used_by!(4) }.not_to change { seed.reload.own_projects }
  end

  it "holds the form rules: 1-40 characters with a letter and no separator" do
    expect(described_class.clean("  Test   Fixtures ")).to eq("test fixtures")
    [ "billing|invoice", "a, b", "x;y", "1234", "", nil, 7, "x" * 41 ].each { |raw| expect(described_class.clean(raw)).to be_nil }

    row = described_class.new(label: "billing|invoice", label_group: "theme", status: "counting", source: "learned")
    expect(row).not_to be_valid
  end

  it "keeps a variant pointing at another row, a theme's at an aspect too, and an aspect none" do
    seed = described_class.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "learned")
    variant = described_class.new(label: "feature toggle", label_group: "theme", status: "variant", source: "learned")
    expect(variant).not_to be_valid

    variant.variant_of = seed
    expect(variant).to be_valid
    aspect = described_class.create!(label: "synthaspect", label_group: "aspect", status: "adopted", source: "seed")
    variant.variant_of = aspect
    expect(variant).to be_valid
    [ seed, described_class.create!(label: "synth aspect two", label_group: "aspect", status: "adopted", source: "seed") ].each do |target|
      aspect.assign_attributes(status: "variant", variant_of: target)
      expect(aspect).not_to be_valid
    end
    expect(described_class.new(label: "synth other", label_group: "theme", status: "counting", source: "learned", variant_of: seed)).not_to be_valid
  end
end
