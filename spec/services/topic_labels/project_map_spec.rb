# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3a (plan item 5): a project's labels with their facts and entities.
RSpec.describe TopicLabels::ProjectMap do
  let(:app) { fs_project!("SynthApp") }
  let(:hub) { fs_member!(app, "SynthHub") }
  let(:layout) { fs_member!(hub, "SynthLayout") }

  before { TopicLabelSeed.ensure! }

  def fact!(entity, content, *labels)
    fs_observe!(entity, content).tap { |fact| labels.each { |label| kc_assign!(fact, label, source: "pass") } }
  end

  def top = described_class.new(app.id).top

  it "is nil for a project with no label, whatever the others have" do
    fact!(hub, "Pages are cached.")
    fact!(fs_project!("SynthShop"), "Orders are cached.", "cache")

    expect(top).to be_nil
  end

  it "counts each active fact once per label, own or inherited, and the entities that carry or hold it" do
    kc_assign!(hub, "implementation", source: "operator") # the hub's facts and the layout's
    fact!(hub, "Pages are cached.", "cache", "implementation")
    fact!(hub, "Titles are centred.", "view")
    fact!(layout, "The layout caches its menu.", "cache", "page cache")
    fact!(layout, "An old note.", "cache").mark_obsolete!
    fact!(app, "The app is a monolith.", "architecture")
    TopicLabel.find_by!(key: "page cache").update!(status: "variant", variant_of: TopicLabel.find_by!(key: "cache"))
    kc_assign!(fs_member!(app, "SynthEmpty"), "security", source: "operator")

    expect(top).to eq(
      aspects: [ { label: "implementation", facts: 3, entities: 2 }, { label: "architecture", facts: 1, entities: 1 }, { label: "security", facts: 0, entities: 1 } ],
      themes: [ { label: "cache", facts: 2, entities: 2 }, { label: "view", facts: 1, entities: 1 } ]
    )
    cache = TopicLabel.find_by!(key: "cache")
    listing = GraphSearch.call(query: nil, topics: [ "cache" ], project_id: app.id, context_scope: nil)
    expect(described_class.new(app.id).counts[cache].entities).to eq(listing[:pagination][:total_entities])
  end

  it "counts the facts' own labels in a vocabulary with many variants" do
    cache = TopicLabel.find_by!(key: "cache")
    names = Array.new(12) { |index| "synth name #{('a'..'l').to_a[index]}" }
    names.each { |name| TopicLabel.create!(label: name, label_group: "theme", status: "variant", source: "learned", variant_of: cache) }
    fact!(hub, "Pages are cached.", names.first, names.last)
    fact!(hub, "Titles are centred.", "view")

    expect(top[:themes]).to eq([ { label: "cache", facts: 1, entities: 1 }, { label: "view", facts: 1, entities: 1 } ])
  end

  it "lists the ten labels of each group with the most facts" do
    TopicLabelSeed::THEMES.first(12).each_with_index do |theme, index|
      (index + 1).times { |number| fact!(hub, "Synthetic note #{index} #{number}.", theme) }
    end

    expect(top[:themes].size).to eq(10)
    expect(top[:themes].first).to eq(label: TopicLabelSeed::THEMES[11], facts: 12, entities: 1)
    expect(top[:aspects]).to eq([])
  end
end
