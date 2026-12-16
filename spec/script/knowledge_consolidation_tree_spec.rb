# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("script/knowledge_consolidation/cli").to_s
require_relative "knowledge_consolidation_synth"

# R4-0's in-memory split (plan item 3) over synthetic facts and answers: the bar, MIN_TOPIC_FACTS, no
# split without progress, the depth limit, reuse by name, by a knowledge child's name and by
# embedding, a Topic asked again, and measure-only facts. Nothing here reads or writes the database.
RSpec.describe KnowledgeConsolidationMeasure::TopicTree do
  let(:hub) { MemoryEntity.new(id: 101, name: "SynthApp Conventions", entity_type: "BestPractice") }
  let(:root) { MemoryEntity.new(id: 100, name: "SynthApp", entity_type: "Project") }
  let(:facts) { {} }
  let(:answers) { {} }
  let(:distances) { KnowledgeConsolidationSynth::Distances.new({}) }
  let(:knowledge) { ->(_id) { [] } }
  let(:reasker) { ->(_topic, _ids) { {} } }

  def config(**values) = KnowledgeConsolidationMeasure::Config.from(env: {}, overrides: values.transform_keys(&:to_s).transform_values(&:to_s))

  def tree(settings = config)
    vocabulary = KnowledgeConsolidationMeasure::Vocabulary.new(config: settings, embedder: distances)
    described_class.new(config: settings, vocabulary: vocabulary, embedder: distances, facts: facts, answers: answers,
                        knowledge: knowledge, reasker: reasker)
  end

  # Adds `count` facts held by `entity`, each answered with `path` (nil: no answer).
  def add(entity, count, path, active: true)
    Array.new(count) do
      id = 1000 + facts.size
      facts[id] = KnowledgeConsolidationMeasure::GraphReader::Fact.new(id: id, entity_id: entity.id, text: "synth fact #{id}",
                                                                       perspective: nil, source: nil, active: active)
      answers[id] = { path: path, kind: "rule" } if path
      id
    end
  end

  def labels(nodes) = nodes.map { |node| [ node.label, node.level ] }

  it "files each label with MIN_TOPIC_FACTS facts into a Topic named by its path, and leaves the rest in place" do
    add(hub, 6, %w[testing factory])
    add(hub, 6, %w[testing fixture])
    add(hub, 10, [ "release" ])
    add(hub, 4, [ "documentation" ])
    singles = add(hub, 1, [ "synth one" ]) + add(hub, 1, [ "synth two" ]) + add(hub, 2, nil)
    split = tree
    node = split.split!(hub, facts.keys)

    expect(labels(split.topics)).to eq([ [ "testing", 1 ], [ "release", 1 ], [ "documentation", 1 ] ])
    expect(split.topics.map(&:name)).to include("SynthApp Conventions › testing")
    expect(node.facts).to match_array(singles)
    expect(split.first_moves.values.tally).to eq(new: 26, stays: 4)
  end

  it "splits a Topic over the bar from the next label, down to MAX_TOPIC_DEPTH" do
    add(hub, 6, %w[testing factory])
    add(hub, 6, %w[testing fixture])
    add(hub, 10, [ "release" ])
    deep = tree(config(SPLIT_BAR: 10))
    deep.split!(hub, facts.keys)

    expect(labels(deep.topics)).to eq([ [ "testing", 1 ], [ "release", 1 ], [ "factory", 2 ], [ "fixture", 2 ] ])
    expect(deep.topics.last.name).to eq("SynthApp Conventions › testing › fixture")
    expect(deep.topics.last.label_path).to eq("testing › fixture")

    shallow = tree(config(SPLIT_BAR: 10, MAX_TOPIC_DEPTH: 1))
    shallow.split!(hub, facts.keys)
    expect(labels(shallow.over_bar[:depth_limit])).to eq([ [ "testing", 1 ] ])
  end

  it "makes no split without progress: one target only leaves the node whole" do
    add(hub, 30, [ "testing" ])
    add(hub, 2, [ "release" ])
    split = tree
    split.split!(hub, facts.keys)

    expect(split.topics).to be_empty
    expect(split.unsplit.map(&:entity)).to eq([ hub ])
    expect(split.first_moves.values.uniq).to eq([ :stays ])
  end

  context "with reuse" do
    let(:distances) do
      KnowledgeConsolidationSynth::Distances.new([ "synth factory", "factory" ] => 0.05, [ "tests", "testing" ] => 0.12,
                                                 [ "synthdocs", "documentation" ] => 0.18)
    end

    it "joins a label mapped onto the same vocabulary label by name, and a near label by embedding, counting item 4" do
      add(hub, 5, [ "factories" ])
      add(hub, 4, [ "synth factory" ])
      add(hub, 5, [ "testing" ])
      add(hub, 2, [ "tests" ])
      add(hub, 2, [ "synthdocs" ])
      add(hub, 3, [ "documentation" ])
      split = tree
      split.split!(hub, facts.keys)

      expect(split.topics.map { |topic| [ topic.label, split.active_count(topic) ] }).to eq([ [ "factory", 9 ], [ "testing", 7 ], [ "documentation", 3 ] ])
      expect(split.first_moves.values.tally).to eq(new: 13, name: 4, embedding: 2, stays: 2)
      expect(split.reuse[hub.id]).to include(groups: 5, name: 1, 0.10 => 0, 0.15 => 1, 0.20 => 2, no_vector: 0)
    end
  end

  context "with a knowledge child" do
    let(:knowledge) { ->(id) { id == root.id ? [ [ hub, "convention" ] ] : [] } }

    it "files a root label into the knowledge child whose name, without the project's, has its key" do
      moved = add(root, 3, [ "conventions" ])
      add(root, 3, [ "deployment" ])
      split = tree
      split.split!(root, facts.keys)

      expect(moved.map { |id| split.holder_of(id).entity }).to all(eq(hub))
      expect(split.first_moves.values_at(*moved)).to all(eq(:knowledge))
      expect(split.topics.map(&:name)).to eq([ "SynthApp › deployment" ])
    end
  end

  context "with a Topic its stored paths can't split" do
    let(:asked) { [] }
    let(:reasker) do
      lambda do |topic, ids|
        asked << [ topic.label_path, ids.size ]
        ids.each_with_index.to_h { |id, index| [ id, [ index.even? ? "factory" : "fixture" ] ] }
      end
    end

    it "asks it again once, with its label path, and splits it from the new paths" do
      add(hub, 8, [ "testing" ])
      add(hub, 3, [ "release" ])
      split = tree(config(SPLIT_BAR: 6))
      split.split!(hub, facts.keys)

      expect(asked).to eq([ [ "testing", 8 ] ])
      expect(split.reasked.map(&:label)).to eq([ "testing" ])
      expect(labels(split.topics)).to eq([ [ "testing", 1 ], [ "release", 1 ], [ "factory", 2 ], [ "fixture", 2 ] ])
    end
  end

  it "counts a Topic over the bar that couldn't be asked again" do
    add(hub, 8, [ "testing" ])
    add(hub, 3, [ "release" ])
    split = tree(config(SPLIT_BAR: 6))
    split.split!(hub, facts.keys)

    expect(labels(split.over_bar[:not_asked])).to eq([ [ "testing", 1 ] ])
  end

  it "lets measure-only facts follow their label, without counting them for a Topic" do
    add(hub, 3, [ "release" ])
    follows = add(hub, 1, [ "releases" ], active: false)
    add(hub, 2, [ "documentation" ])
    stays = add(hub, 2, [ "documentation" ], active: false)
    add(hub, 3, [ "testing" ])
    split = tree
    split.split!(hub, facts.keys)

    expect(split.topics.map(&:label)).to eq(%w[release testing])
    expect(split.holder_of(follows.first).label).to eq("release")
    expect(stays.map { |id| split.holder_of(id).entity }).to all(eq(hub))
    expect(split.active_count(split.topics.first)).to eq(3)
  end
end
