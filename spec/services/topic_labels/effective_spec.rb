# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1b, plan item 1: own and inherited labels, computed on read, down active part_of edges only.
RSpec.describe TopicLabels::Effective do
  # SynthApp is made of SynthController, which is made of SynthLayout (the plan's example).
  let(:app) { fs_project!("SynthApp") }
  let(:controller) { fs_member!(app, "SynthController") }
  let(:layout) { fs_member!(controller, "SynthLayout") }
  let(:model) { fs_member!(app, "SynthModel") }

  before { TopicLabelSeed.ensure! }

  def read(entries) = entries.map { |entry| [ entry.label.label, entry.from ] }

  it "adds an entity's own labels to its ancestors', each from the nearest entity that carries it" do
    kc_assign!(app, "implementation", source: "operator")
    kc_assign!(controller, "implementation", source: "operator")
    kc_assign!(controller, "architecture", source: "pass")
    kc_assign!(layout, "view", source: "pass")
    MemoryRelation.create!(from_entity: model, to_entity: controller, relation_type: "depends_on")

    found = described_class.new.entities([ layout.id, model.id, controller.id ])

    expect(read(found[layout.id])).to eq([ [ "view", "own" ], [ "architecture", controller.id ], [ "implementation", controller.id ] ])
    expect(read(found[controller.id])).to eq([ [ "architecture", "own" ], [ "implementation", "own" ] ])
    expect(read(found[model.id])).to eq([ [ "implementation", app.id ] ])
    expect(found[layout.id].first.to_h).to eq(label: "view", group: "theme", from: "own")
  end

  # A part_of edge can't be ended today (MemoryRelation's validation); an imported or older one may be: history.
  it "reads nothing through an ended part_of edge" do
    kc_assign!(controller, "implementation", source: "operator")
    layout.relations_from.find_by!(relation_type: "part_of").update_columns(status: "ended", ended_at: Time.current, ended_reason: "moved")

    expect(described_class.new.entities([ layout.id ])[layout.id]).to be_empty
  end

  it "stops the walk at a cycle" do
    left = MemoryEntity.create!(name: "SynthLeft", entity_type: "Component")
    right = MemoryEntity.create!(name: "SynthRight", entity_type: "Component")
    now = Time.current
    MemoryRelation.insert_all!([ { from_entity_id: left.id, to_entity_id: right.id, relation_type: "part_of", created_at: now, updated_at: now },
                                 { from_entity_id: right.id, to_entity_id: left.id, relation_type: "part_of", created_at: now, updated_at: now } ])
    kc_assign!(right, "backup", source: "operator")

    effective = described_class.new
    expect(read(effective.entities([ left.id ])[left.id])).to eq([ [ "backup", right.id ] ])
    expect(effective.ancestors(left.id)).to eq([ right.id ])
  end

  it "walks many entities with one part_of query per level, not one per entity" do
    ids = Array.new(6) { |i| fs_member!(controller, "SynthPart#{i}").id }
    testing = TopicLabel.find_by!(key: "testing")
    walks = lambda do |&read|
      queries = 0
      counter = ->(*, payload) { queries += 1 if payload[:sql].include?("FROM `memory_relations`") && !payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &read)
      queries
    end

    # The parts, SynthController and the root, whose parent is looked for too.
    expect(walks.call { described_class.new.entities(ids) }).to eq(3)
    expect(walks.call { described_class.new.matches(ids, testing) }).to eq(3)
  end

  it "gives a fact its own labels, then its entity's, from the entity or its ancestor" do
    kc_assign!(controller, "implementation", source: "operator")
    kc_assign!(layout, "view", source: "operator")
    fact = fs_observe!(layout, "The layout uses a fixture for its specs.")
    kc_assign!(fact, "testing", source: "pass")
    kc_assign!(fact, "fixture", source: "pass")

    effective = described_class.new
    expect(read(effective.facts([ fact ])[fact.id])).to eq([ [ "testing", "own" ], [ "fixture", "own" ], [ "view", layout.id ],
                                                            [ "implementation", controller.id ] ])
    expect(read(effective.facts([ fact ], inherited: false)[fact.id])).to eq([ [ "testing", "own" ], [ "fixture", "own" ] ])
  end

  it "reads a variant as the end of its chain, once, with the strongest origin, and drops an ignored label" do
    flag = TopicLabel.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "learned")
    toggle = TopicLabel.create!(label: "feature toggle", label_group: "theme", status: "variant", source: "learned", variant_of: flag)
    TopicLabel.create!(label: "feature switch", label_group: "theme", status: "variant", source: "learned", variant_of: toggle)
    TopicLabel.create!(label: "synth noise", label_group: "theme", status: "ignored", source: "learned")
    kc_assign!(layout, "feature switch", source: "pass")
    kc_assign!(layout, "feature flag", source: "operator")
    kc_assign!(layout, "synth noise", source: "pass")

    entries = described_class.new.entities([ layout.id ])[layout.id]

    expect(entries.map { |entry| [ entry.label.label, entry.from, entry.source ] }).to eq([ [ "feature flag", "own", "operator" ] ])
    expect(described_class.new.folding_ids(flag)).to contain_exactly(flag.id, toggle.id, TopicLabel.find_by!(key: "feature switch").id)
  end

  it "says how each entity carries a label for Explore: own, inherited or on one of its active facts" do
    testing = TopicLabel.find_by!(key: "testing")
    kc_assign!(controller, "testing", source: "pass")
    kc_assign!(fs_observe!(model, "Model specs use factories."), "testing", source: "pass")
    kc_assign!(fs_observe!(app, "Old note.").tap { |fact| fact.update_columns(status: "obsolete") }, "testing", source: "pass")

    expect(described_class.new.matches([ app.id, controller.id, layout.id, model.id ], testing))
      .to eq(controller.id => :own, layout.id => :inherited, model.id => :facts)
  end

  describe "#find and #carriers" do
    it "finds a label by any of its forms, a variant's included, and never an ignored one" do
      flag = TopicLabel.create!(label: "feature flag", label_group: "theme", status: "adopted", source: "learned")
      TopicLabel.create!(label: "feature toggle", label_group: "theme", status: "variant", source: "learned", variant_of: flag)
      TopicLabel.create!(label: "synth noise", label_group: "theme", status: "ignored", source: "learned")
      effective = described_class.new

      expect([ "Feature Flags", "feature toggles", " feature  flag " ].map { |name| effective.find(name) }).to all(eq(flag))
      expect([ effective.find("synth noise"), effective.find("never used") ]).to eq([ nil, nil ])
    end

    it "lists the entities assigned a label and everything below them, one query per level" do
      kc_assign!(controller, "implementation", source: "operator")
      ids = [ controller.id, layout.id ]
      fs_member!(app, "SynthModel")

      expect(described_class.new.carriers([ TopicLabel.find_by!(key: "implementation").id ])).to match_array(ids)
      expect(described_class.new.carriers([])).to eq([])
    end
  end
end
