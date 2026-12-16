# frozen_string_literal: true

require "rails_helper"

# 1.100.2: the "show in graph" links. An entity's opens Explore centred on it and its neighbours; a fact's also
# opens the entity's panel at that fact (`observation_id`). A gone entity or fact renders plain text, or
# nothing for an icon link, never an error.
RSpec.describe GraphLinksHelper, type: :helper do
  let!(:step) { MemoryEntity.create!(name: "SynthStep", entity_type: "Step") }
  let!(:fact) { MemoryObservation.create!(memory_entity: step, content: "Set up SynthService for the lookups.") }

  def node(html) = Nokogiri::HTML5.fragment(html.to_s).children.first
  def gone_id(model) = model.maximum(:id).to_i + 1000

  def queries
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  describe "#entity_graph_link" do
    it "links an entity, or its id, to Explore centred on it, out of any frame" do
      [ step, step.id, step.id.to_s ].each do |entity|
        link = node(helper.entity_graph_link(entity))
        expect(link.name).to eq("a")
        expect(link.text).to eq("SynthStep")
        expect(link["href"]).to eq(helper.explore_path(entity_id: step.id))
        expect(link["data-turbo-frame"]).to eq("_top")
        expect(link["class"]).to eq("system-link")
      end
      link = node(helper.entity_graph_link(step, name: "Open in Explore", class: "ui-btn", data: { testid: "synth" }))
      expect([ link.text, link["class"], link["data-testid"], link["data-turbo-frame"] ]).to eq([ "Open in Explore", "ui-btn", "synth", "_top" ])
    end

    it "renders a gone entity as plain text, and a small icon link as nothing" do
      gone = gone_id(MemoryEntity)

      expect(helper.entity_graph_link(gone)).to eq("##{gone}")
      expect(helper.entity_graph_link(gone, name: "SynthGone")).to eq("SynthGone")
      expect(helper.entity_graph_link(nil)).to eq("—")
      expect(helper.entity_graph_link(gone, icon: true)).to eq("")
      icon = node(helper.entity_graph_link(step, icon: true))
      expect(icon["aria-label"]).to eq("Show SynthStep in the graph")
      expect(icon.at_css("svg")).to be_present
    end
  end

  describe "#fact_graph_link" do
    it "links a fact, or its id, to Explore centred on its entity with the panel at the fact" do
      [ fact, fact.id, [ fact.id, { entity: step } ], [ fact.id, { entity: step.id } ] ].each do |observation, options|
        link = node(helper.fact_graph_link(observation, **options.to_h))
        expect(link["href"]).to eq(helper.explore_path(entity_id: step.id, observation_id: fact.id))
        expect(link["aria-label"]).to eq("Show fact ##{fact.id} in the graph")
        expect(link["data-testid"]).to eq("fact-graph-link")
        expect(link.at_css("svg")).to be_present
      end
      expect(node(helper.fact_graph_link(fact, text: "the fact")).text).to eq("the fact")
    end

    it "renders nothing for a gone fact or entity, or the text alone when it has one" do
      expect(helper.fact_graph_link(gone_id(MemoryObservation))).to eq("")
      expect(helper.fact_graph_link(nil)).to eq("")
      expect(helper.fact_graph_link(fact, entity: gone_id(MemoryEntity))).to eq("")
      expect(helper.fact_graph_link(gone_id(MemoryObservation), text: "#41")).to eq("#41")
    end
  end

  it "reads a list's facts and entities in two queries once preloaded" do
    facts = Array.new(4) { |index| MemoryObservation.create!(memory_entity: MemoryEntity.create!(name: "SynthPart#{index}", entity_type: "Step"), content: "SynthPart #{index} works.") }

    gone = gone_id(MemoryEntity)

    count = queries do
      helper.graph_link_preload(observations: facts.map(&:id), entities: [ step.id, gone ])
      facts.each { |each_fact| helper.fact_graph_link(each_fact.id) }
      helper.entity_graph_link(step.id)
      helper.entity_graph_link(gone)
    end

    expect(count).to eq(2)
  end
end
