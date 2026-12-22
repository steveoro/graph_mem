# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3b (answer 49): a name given to an aspect ("docs" of "documentation") is a `variant` row of the group
# "theme". Every place that reads a label by its name or its rows shows the aspect, in the aspects' group.
RSpec.describe "an alias of an aspect" do
  let(:app) { fs_project!("SynthApp") }
  let(:hub) { fs_member!(app, "SynthHub") }
  let(:documentation) { TopicLabel.find_by!(key: "documentation") }
  let!(:fact) { fs_observe!(hub, "The guide is built nightly.") }

  before do
    kc_enable!
    TopicLabelSeed.ensure!
    kc_assign!(fact, "docs", source: "pass")
  end

  it "reads as the aspect in a fact's labels, a topic filter, the project map and the label lookup" do
    entry = TopicLabels::Effective.new.facts([ fact ], inherited: false)[fact.id].sole
    expect(entry.to_h).to eq(label: "documentation", group: "aspect", from: "own")
    expect(TopicLabels::Filter.build([ "Docs" ])).to have_attributes(labels: [ documentation ], unknown: [], facts: [ fact ])
    expect(TopicLabels::ProjectMap.new(app.id).top).to eq(aspects: [ { label: "documentation", facts: 1, entities: 1 } ], themes: [])
    found = GraphSearch.call(query: "docs", list_topics: true, context_scope: nil)[:results].first
    expect(found).to include(label: "documentation", group: "aspect", variants: [ "docs" ], match: "key")
  end

  it "is an aspect's row in the outline, broken down by theme" do
    45.times { |index| fs_observe!(hub, "Page #{index} is built.").tap { |row| kc_assign!(row, "docs", source: "pass") && kc_assign!(row, "cache", source: "pass") } }
    rows = TopicLabels::Outline.new(TopicLabels::Effective.new).rows(hub.id => hub.active_memory_observations.to_a)[hub.id]

    expect(rows.first).to include(label: "documentation", group: "aspect", facts: 46, themes: [ { label: "cache", facts: 45 }, { label: nil, facts: 1 } ])
  end

  it "is no shared theme: two facts that have only it pair as facts with no theme do" do
    others = [ fs_observe!(hub, "The manual is long."), fs_observe!(hub, "Queues drain at night.") ]
    kc_assign!(others.first, "documentation", source: "pass")
    kc_assign!(others.last, "scheduling", source: "pass")

    expect(others.map { |other| TopicLabels::Pairing.new.pairs?(fact, other, distance: 0.3) }).to eq([ true, true ])
  end

  it "counts its uses for the aspect" do
    TopicLabelCount.call
    expect(documentation.reload).to have_attributes(uses: 1, holders: 1, projects: 1)
  end

  it "adds the aspect from Explore, and is filtered by it on the map" do
    other = fs_observe!(hub, "The manual is long.")
    expect(ExploreEdits.new.add_topic_label(other, "docs")).to include(label: "documentation")
    expect(kc_labels(other)).to eq([ "documentation" ])
    expect(TopicLabels::Effective.new.matches([ hub.id ], documentation)).to eq(hub.id => :facts)
  end

  it "goes out as the aspect, and an older server's theme with its name comes in as the aspect" do
    script = sql_export(app)
    expect(sql_staged(script, "gm_stage_labels")).to eq([ %w[1 documentation documentation aspect] ])

    TopicLabel.find_by!(key: "doc").update!(status: "counting", variant_of: nil)
    script = sql_export(app)
    expect(sql_staged(script, "gm_stage_labels")).to eq([ %w[1 doc docs theme] ])
    TopicAssignment.delete_all
    TopicLabel.find_by!(key: "doc").update!(status: "variant", variant_of: documentation)

    sql_import(script)
    expect(TopicAssignment.sole).to have_attributes(topic_label_id: documentation.id, memory_observation_id: fact.id)
  end
end
