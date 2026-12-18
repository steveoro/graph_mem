# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("script/knowledge_consolidation/cli").to_s
require_relative "knowledge_consolidation_synth"

# R4-0's labelling in memory (plan items 1-3) over synthetic answers: the name rule, the cap on new
# themes per batch, the mapping each assignment records, and inheritance down part_of below the root.
# Nothing here reads or writes the database.
RSpec.describe "script/knowledge_consolidation labels" do
  let(:config) { KnowledgeConsolidationMeasure::Config.from(env: {}) }
  let(:distances) { KnowledgeConsolidationSynth::Distances.new([ "test factories", "factory" ] => 0.04) }
  let(:vocabulary) { KnowledgeConsolidationMeasure::Vocabulary.new(config: config, embedder: distances) }
  let(:labeller) { KnowledgeConsolidationMeasure::Labeller.new(vocabulary: vocabulary, config: config) }
  let(:root) { MemoryEntity.new(id: 100, name: "SynthApp", entity_type: "Project") }
  let(:controller) { MemoryEntity.new(id: 101, name: "SynthController", entity_type: "Component", project_id: 100) }
  let(:layout) { MemoryEntity.new(id: 102, name: "SynthLayout", entity_type: "Component", project_id: 100, aliases: "Synth Screen") }
  let(:billing) { MemoryEntity.new(id: 103, name: "SynthBilling", entity_type: "Component", project_id: 100) }
  let(:name_rule) { KnowledgeConsolidationMeasure::NameRule.new([ controller, layout, billing ], vocabulary) }

  # A fact batch's answer: each fact's aspects and themes, kind "rule".
  def parsed(entries) = parse(entries, kinds: true)

  # An entity batch's answer (no kind).
  def entity_parsed(entries) = parse(entries, kinds: false)

  def parse(entries, kinds:)
    json = JSON.generate(entries.map { |id, values| { id: id, kind: kinds ? "rule" : nil, **values } })
    KnowledgeConsolidationMeasure::AnswerParser.parse(json, entries.keys, vocabulary: vocabulary, config: config, kinds: kinds)
  end

  def keys(target, id) = labeller.labels_of(target, id).map(&:key)

  describe KnowledgeConsolidationMeasure::NameRule do
    it "drops a theme that is a member's name or alias, in any spelling, unless it is a seed" do
      expect(name_rule.drops?("synth billing")).to be(true)
      expect(name_rule.drops?("synth-layouts")).to be(true)
      expect(name_rule.drops?("synth screen")).to be(true)
      expect(name_rule.drops?("billing")).to be(false)

      seeded = KnowledgeConsolidationMeasure::NameRule.new([ MemoryEntity.new(name: "Backup", entity_type: "Component") ], vocabulary)
      expect(seeded.drops?("backup")).to be(false)
    end
  end

  describe KnowledgeConsolidationMeasure::Labeller do
    it "keeps the first NEW_THEMES_PER_BATCH new keys of a batch, in the batch's order, and drops the others from every fact" do
      answer = parsed(7 => { aspects: [ "implementation" ], themes: [ "retry policy", "invoice" ] },
                      8 => { aspects: [ "release" ], themes: [ "queue depth", "Retry policies" ] },
                      9 => { themes: [ "queue depth", "factories" ] })
      labeller.apply(project: "own", target: :fact, ids: [ 7, 8, 9 ], parsed: answer, name_rule: name_rule)

      expect([ keys(:fact, 7), keys(:fact, 8), keys(:fact, 9) ]).to eq([ [ "implementation", "retry policy", "invoice" ], [ "release", "retry policy" ], [ "factory" ] ])
      expect(labeller.batches.last.to_h).to include(size: 3, new_kept: 2, new_dropped: 1)
      expect([ 7, 8, 9 ].map { |id| labeller.answer(:fact, id).capped }).to eq([ 0, 1, 1 ])
      expect(vocabulary.learned.map(&:label)).to eq([ "retry policy", "invoice" ])
      expect(labeller.project_themes("own")).to eq([ [ "retry policy", 2 ], [ "factory", 1 ], [ "invoice", 1 ] ])
    end

    it "records how each theme mapped, against the vocabulary before the batch: seed, aspect or learned key, embedding, new" do
      labeller.apply(project: "own", target: :fact, ids: [ 7 ], parsed: parsed(7 => { themes: [ "retry policy" ] }), name_rule: name_rule)
      answer = parsed(8 => { themes: [ "factories", "testing", "retry policy" ] }, 9 => { themes: [ "test factories", "webhook", "webhooks" ] })
      labeller.apply(project: "own", target: :fact, ids: [ 8, 9 ], parsed: answer, name_rule: name_rule)

      expect(labeller.answer(:fact, 8).mappings.map(&:how)).to eq(%i[seed_key aspect_key learned_key])
      expect(labeller.answer(:fact, 9).mappings.map(&:how)).to eq(%i[embedding new])
      expect(keys(:fact, 8)).to eq([ "factory", "testing", "retry policy" ])
      expect(keys(:fact, 9)).to eq(%w[factory webhook])
    end

    it "applies the name rule before the mapping and the cap, and counts what it and the aspect list drop" do
      answer = parsed(7 => { aspects: [ "frobnication", "api" ], themes: [ "SynthBilling", "synth layout", "billing" ] })
      labeller.apply(project: "own", target: :fact, ids: [ 7 ], parsed: answer, name_rule: name_rule)

      expect(keys(:fact, 7)).to eq(%w[api billing])
      expect(labeller.answer(:fact, 7).to_h).to include(name_rule: 2, outside: 1, capped: 0, themes_answered: [ "synthbilling", "synth layout", "billing" ])
    end

    it "labels an entity with its neighbours' hint kept, and leaves an unanswered id without labels" do
      answer = entity_parsed(101 => { aspects: [ "implementation" ], themes: [] })
      labeller.apply(project: "own", target: :entity, ids: [ 101, 102 ], parsed: answer, name_rule: name_rule, hinted: { 101 => Set["view"] })

      expect(keys(:entity, 101)).to eq([ "implementation" ])
      expect(labeller.answer(:entity, 101).hinted).to eq(Set["view"])
      expect(labeller.answer(:entity, 102)).to be_nil
    end
  end

  describe KnowledgeConsolidationMeasure::Outline do
    # Ten facts: testing on seven (four of them with no theme), release on two, one (7) answered with a
    # kind only, one (8) never answered.
    before do
      answer = parsed(1 => { aspects: [ "testing" ], themes: %w[factory fixture] }, 2 => { aspects: [ "testing" ], themes: [ "factory" ] },
                      3 => { aspects: [ "testing" ] }, 4 => { aspects: [ "testing" ] }, 5 => { aspects: %w[testing release], themes: [ "factory" ] },
                      6 => { aspects: [ "release" ] }, 7 => {}, 9 => { aspects: [ "testing" ] }, 10 => { aspects: [ "testing" ] })
      labeller.apply(project: "own", target: :fact, ids: (1..10).to_a, parsed: answer, name_rule: name_rule)
    end

    it "breaks an aspect row over the bar down by theme, a fact with two themes in both and one with none in a row of its own" do
      outline = described_class.new((1..10).to_a, labeller, bar: 3)

      expect(outline.counts).to eq("testing" => 7, "factory" => 3, "fixture" => 1, "release" => 2)
      expect([ outline.largest_aspect, outline.over_bar, outline.largest_theme ]).to eq([ 7, 1, 3 ])
      # testing's sub-rows: factory 3, fixture 1, no theme 4; release (2) stays a row, under the bar.
      expect([ outline.largest_sub_row, outline.judged ]).to eq([ 4, 4 ])
    end

    it "judges an aspect row not over the bar as it is, with no sub-row" do
      outline = described_class.new((1..10).to_a, labeller, bar: 7)

      expect([ outline.over_bar, outline.largest_sub_row, outline.judged ]).to eq([ 0, nil, 7 ])
    end

    it "counts a fact answered with no label as no own label, and an unanswered fact apart" do
      outline = described_class.new((1..10).to_a, labeller, bar: 3)

      expect([ outline.facts, outline.answered, outline.unanswered, outline.none ]).to eq([ 10, 9, 1, 1 ])
      expect(described_class.new([ 8 ], labeller, bar: 3)).to have_attributes(answered: 0, unanswered: 1, none: 0, judged: 0, largest_sub_row: nil)
    end
  end

  describe KnowledgeConsolidationMeasure::LabelReader do
    let(:model) { MemoryEntity.new(id: 104, name: "SynthModel", entity_type: "Component", project_id: 100) }
    let(:data) do
      fact = ->(id, entity, perspective = nil) { KnowledgeConsolidationMeasure::GraphReader::Fact.new(id: id, entity_id: entity.id, text: "synth #{id}",
                                                                                                    perspective: perspective, source: nil, active: true) }
      KnowledgeConsolidationMeasure::GraphReader::Project.new(
        root: root, entities: [ root, controller, layout, model ].index_by(&:id),
        facts: { 1 => fact.call(1, layout), 2 => fact.call(2, model), 3 => fact.call(3, root), 4 => fact.call(4, model, "experience") }, scan_facts: {},
        parent_of: { 101 => 100, 102 => 101, 104 => 100 }, children_of: {}, edges: { 101 => [ [ 104, "governs", "out" ] ] }
      )
    end
    let(:run) { KnowledgeConsolidationMeasure::Runner::Run.new(label: "own", data: data, copy_cloud: true, prod_cloud: true, probe: false) }
    let(:reader) { described_class.new(runs: [ run ], labeller: labeller) }

    before do
      labeller.apply(project: "own", target: :entity, ids: [ 101, 102 ], name_rule: name_rule,
                     parsed: entity_parsed(101 => { aspects: [ "implementation" ], themes: [ "billing" ] }, 102 => { themes: [ "view" ] }))
      labeller.apply(project: "own", target: :fact, ids: [ 1, 2, 3 ], parsed: parsed(1 => { aspects: [ "testing" ], themes: [ "fixture" ] },
                                                                                   2 => { themes: [ "billing" ] }, 3 => { aspects: [ "api" ] }),
                     name_rule: name_rule)
    end

    it "reads an entity's labels as its own plus its part_of ancestors' below the root, and never through other edges" do
      expect(reader.inherited(run, 102).map(&:key)).to eq(%w[view implementation billing])
      expect(reader.inherited(run, 104)).to be_empty
      expect(reader.fact_labels(1).map(&:key)).to eq(%w[testing fixture view implementation billing])
    end

    it "gives the keys each pairing way compares: own themes, own and inherited themes, any label" do
      expect(described_class::WAYS.map { |way| reader.fact_keys(1, way) }).to eq([ Set["fixture"], Set["fixture", "view", "billing"],
                                                                                 Set["testing", "fixture", "view", "implementation", "billing"] ])
      expect(reader.fact_keys(3, :inherited)).to be_empty
      expect(reader.fact_keys(3, :any)).to eq(Set["api"])
      expect([ reader.located?(2), reader.located?(99), reader.answered?(2) ]).to eq([ true, false, true ])
    end

    it "reads a fact's kind as answered, a work log for an experience fact whatever the answer, and none outside the measured projects" do
      expect([ reader.kind(1), reader.kind(4), reader.kind(99) ]).to eq([ "rule", "work_log", nil ])
    end
  end
end
