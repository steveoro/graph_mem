# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3a (plan item 5): `search` by topic, kind and subtree, with a query (summary and subgraph modes) and
# without one (mode "topics").
RSpec.describe GraphSearch::Topics do
  let(:app) { fs_project!("SynthApp") }
  let(:shop) { fs_project!("SynthShop") }
  let(:hub) { fs_member!(app, "SynthApp Conventions", "BestPractice") }
  let(:layout) { fs_member!(hub, "SynthLayout", "Component") }
  let(:core) { fs_member!(shop, "SynthShop Core", "Service") }

  before { TopicLabelSeed.ensure! }

  def fact!(entity, content, *labels, kind: nil, **attributes)
    fs_observe!(entity, content, **attributes).tap do |fact|
      labels.each { |label| kc_assign!(fact, label, source: "pass") }
      kc_kind!(fact, kind) if kind
    end
  end

  def search(query = nil, **options) = GraphSearch.call(query: query, context_scope: nil, **options)

  def names(result) = (result[:results] || result[:entities]).pluck(:name)

  # Two factory facts on the hub, one on the layout, three on the shop's core, and a testing one on each project's.
  def factories!
    2.times { |index| fact!(hub, "SynthApp factory rule #{index}.", "factory") }
    fact!(layout, "The layout factory has one trait.", "factory")
    3.times { |index| fact!(core, "SynthShop factory rule #{index}.", "factory") }
    fact!(hub, "Specs run in parallel.", "testing")
    fact!(core, "Specs run in order.", "testing")
  end

  describe "with no query" do
    it "lists the entities that pass, by matching facts then by name, each with its labels and the label's summary" do
      factories!
      kc_assign!(app, "architecture", source: "operator")
      kc_assign!(hub, "factory", source: "operator") # so every fact of the hub and of the layout below it matches
      TopicSummary.create!(memory_entity: core, topic_label: TopicLabel.find_by!(key: "factory"), summary: "Factories build whole orders.",
                           facts_digest: "0", summarized_at: Time.current)

      found = search(topics: [ "Factories", "testing" ])
      expect(found).to include(mode: "topics", topics_unknown: [], pagination: { total_entities: 3, per_page: 20, current_page: 1, total_pages: 1 })
      expect(found[:results]).to eq([
        { entity_id: core.id, name: "SynthShop Core", entity_type: "Service", project_id: shop.id, topic_facts: 4, topics: [], summary: "Factories build whole orders." },
        { entity_id: hub.id, name: "SynthApp Conventions", entity_type: "BestPractice", project_id: app.id, topic_facts: 3,
          topics: [ { label: "factory", group: "theme", from: "own" }, { label: "architecture", group: "aspect", from: app.id } ] },
        { entity_id: layout.id, name: "SynthLayout", entity_type: "Component", project_id: app.id, topic_facts: 1,
          topics: [ { label: "factory", group: "theme", from: hub.id }, { label: "architecture", group: "aspect", from: app.id } ] }
      ])
      expect(found[:retrieval][:filters]).to include(topics: %w[factory testing])
    end

    it "keeps to a project, to types and to a subtree, together too, and pages" do
      factories!

      expect(names(search(topics: [ "factory" ], project_id: app.id))).to eq([ "SynthApp Conventions", "SynthLayout" ])
      expect(names(search(topics: [ "factory" ], entity_types: %w[service component]))).to eq([ "SynthShop Core", "SynthLayout" ])
      expect(names(search(topics: [ "factory" ], subtree_entity_id: layout.id))).to eq([ "SynthLayout" ])
      expect(names(search(topics: [ "factory" ], subtree_entity_id: app.id, project_id: shop.id))).to eq([])
      second = search(topics: [ "factory" ], page: 2, per_page: 2)
      expect(names(second)).to eq([ "SynthLayout" ])
      expect(second[:pagination]).to eq(total_entities: 3, per_page: 2, current_page: 2, total_pages: 2)
    end

    it "lists a subtree alone, through active part_of relations only" do
      factories!
      closed = fs_member!(hub, "SynthClosed")
      closed.relations_from.find_by!(relation_type: "part_of").update_columns(status: "ended", ended_at: Time.current, ended_reason: "moved")

      found = search(subtree_entity_id: hub.id)
      expect(found[:results].map { |row| row.slice(:name, :topic_facts) }).to eq([ { name: "SynthApp Conventions", topic_facts: 3 }, { name: "SynthLayout", topic_facts: 1 } ])
      expect(found).not_to have_key(:topics_unknown)
      expect(found[:retrieval][:filters]).to include(subtree_entity_id: hub.id)
      expect { search(subtree_entity_id: 0) }.to raise_error(GraphMem::InvalidArgumentsError, "subtree_entity_id must be the id of an entity.")
    end

    it "adds the matching facts, with their kind and links, and the relations between the page's entities" do
      issue = fact!(core, "Orders were built with no lines.", "factory", kind: "issue")
      fix = fact!(core, "The order factory builds three lines.", "factory", kind: "fix")
      fact!(core, "Orders are kept ten years.", kind: "rule")
      fact!(layout, "The layout factory has one trait.", "factory")
      FactResolution.create!(issue_observation: issue, fix_observation: fix, source: "pass")
      relation = MemoryRelation.create!(from_entity: layout, to_entity: core, relation_type: "depends_on")

      found = search(topics: [ "factory" ], include: %w[observations relations])
      expect(found[:results].first[:observations].map { |row| row.slice(:observation_id, :kind, :fixed_by, :fixes) }).to eq([
        { observation_id: issue.id, kind: "issue", fixed_by: [ { id: fix.id, entity: "SynthShop Core", created_at: fix.created_at.to_date.iso8601 } ] },
        { observation_id: fix.id, kind: "fix", fixes: [ issue.id ] }
      ])
      expect(found[:relations].pluck(:relation_id)).to eq([ relation.id ])
      expect(names(search(kinds: %w[rule issue]))).to eq([ "SynthShop Core" ])
      expect(search(kinds: %w[rule issue], topics: [ "factory" ], include: [ "observations" ])[:results].sole[:observations].pluck(:observation_id)).to eq([ issue.id ])
    end

    it "packs the page under max_tokens" do
      factories!
      MemoryRelation.create!(from_entity: layout, to_entity: core, relation_type: "depends_on")

      found = search(topics: [ "factory", "never used" ], include: %w[observations relations], max_tokens: 720)
      expect(names(found)).to eq([ "SynthShop Core", "SynthApp Conventions" ])
      expect(found[:relations]).to eq([])
      expect(found[:retrieval][:token_budget]).to include(truncated: true, dropped_on_page: 1)
      expect(TokenBudget.estimate(found)).to be <= 720
      expect(search(topics: [ "factory" ], include: [ "relations" ], max_tokens: 5_000)[:relations].size).to eq(2)
    end

    it "still needs a query for a temporal bound, and for project_id and entity_types alone" do
      expect { search(topics: [ "factory" ], as_of: "2026-12-01") }.to raise_error(GraphMem::InvalidArgumentsError, "temporal bounds require a query.")
      expect { search(project_id: app.id, topics: []) }.to raise_error(GraphMem::InvalidArgumentsError, "project_id and entity_types require a query.")
    end
  end

  describe "with a query" do
    it "ranks within the topics, and sees the matching facts only" do
      factories!
      other = fs_member!(app, "Synth Factory Notes", "Note")
      fact!(other, "Rules of the building.")

      expect(names(search("synth", topics: [ "factory" ]))).to contain_exactly("SynthApp Conventions", "SynthLayout", "SynthShop Core")
      expect(names(search("synth", topics: [ "factory" ], subtree_entity_id: app.id))).to contain_exactly("SynthApp Conventions", "SynthLayout")
      # "Specs run" is in facts of both that aren't factory ones.
      expect(names(search("specs run", topics: [ "factory" ], include: [ "observations" ]))).to eq([])
      found = search("factory rule", topics: [ "factory" ], include: [ "observations" ])
      expect(found[:mode]).to eq("subgraph")
      expect(found[:entities].to_h { |row| [ row[:name], row[:observations].size ] }).to eq("SynthApp Conventions" => 2, "SynthShop Core" => 3)
    end

    it "finds only facts of the kinds asked for, and the entities that hold one" do
      clash = fact!(core, "Two orders clash in the calendar.", kind: "issue")
      fact!(core, "The calendar clash rule is written down.", kind: "rule")
      fact!(hub, "A calendar clash is shown in red.", kind: "how_it_works")

      found = search("calendar", kinds: %w[issue fix], include: [ "observations" ])
      expect(found[:entities].sole[:observations].sole).to include(observation_id: clash.id, kind: "issue")
      expect(names(search("synth", kinds: %w[issue fix]))).to eq([ "SynthShop Core" ])
      expect { search("calendar", kinds: [ "bug" ]) }.to raise_error(GraphMem::InvalidArgumentsError, /received bug/)
    end

    it "lets an entity pass by its facts of the perspective asked for only, in every mode" do
      fact!(core, "Synth orders were rebuilt.", "factory", kind: "work_log", perspective: "experience")
      fact!(layout, "Synth pages are cached.", "factory", kind: "rule", perspective: "world")
      kc_assign!(hub, "caching", source: "operator")

      [ {}, { query: "synth" }, { query: "synth", include: [ "observations" ] } ].each do |arguments|
        query = arguments[:query]
        rest = arguments.except(:query)
        expect(names(search(query, topics: [ "factory" ], perspective: "world", **rest))).to eq([ "SynthLayout" ])
        expect(names(search(query, topics: [ "factory" ], perspective: "experience", **rest))).to eq([ "SynthShop Core" ])
        expect(names(search(query, kinds: [ "work_log" ], perspective: "world", **rest))).to eq([])
        expect(names(search(query, kinds: [ "work_log" ], perspective: "experience", **rest))).to eq([ "SynthShop Core" ])
        # An entity that carries the label itself passes without a fact.
        expect(names(search(query, topics: [ "caching" ], perspective: "experience", **rest))).to include("SynthApp Conventions")
      end
    end

    it "keeps the facts' vector channel and the temporal one to matching facts, whatever the active context", :with_test_embeddings do
      near = kc_place!(fact!(core, "Orders are built whole.", "factory", valid_from: Time.utc(2026, 5, 2)), 0.1)
      kc_place!(fact!(hub, "Pages are cached.", "caching", valid_from: Time.utc(2026, 5, 3)), 0.05)
      allow(EmbeddingService.instance).to receive(:embed).and_return(kc_vector(0.0))
      scope = ProjectSubtree.resolve(app.id)
      vector = ->(filter) { VectorSearchStrategy.new.search_observations("built", **filter.channel_options) }

      expect(vector.call(SearchFilter.build)).to eq([ hub.id, core.id ])
      expect(vector.call(SearchFilter.build(topics: [ "factory" ]))).to eq([ near.memory_entity_id ])
      ranked = GraphSearch.call(query: "built whole", topics: [ "factory" ], context_scope: scope)
      expect(ranked[:results].sole).to include(name: "SynthShop Core", matched_fields: include("observation_semantic"))
      expect(names(search("in May 2026", topics: [ "factory" ]))).to eq([ "SynthShop Core" ])
    end

    it "lists the unknown and ignored labels in every mode, and finds nothing when all are" do
      factories!
      TopicLabel.create!(label: "synth noise", label_group: "theme", status: "ignored", source: "learned")
      next_move = TopicLabels::Filter::UNKNOWN_NEXT_MOVE

      [ {}, { query: "synth" }, { query: "synth", include: [ "observations" ] } ].each do |arguments|
        query = arguments[:query]
        rest = arguments.except(:query)
        mixed = search(query, topics: [ "synth noise", "factory" ], **rest)
        expect(mixed).to include(topics_unknown: [ "synth noise" ], next_move: next_move)
        expect(names(mixed)).to include("SynthLayout")
        none = search(query, topics: [ "synth noise", "never used" ], **rest)
        expect(none).to include(topics_unknown: [ "synth noise", "never used" ], next_move: next_move)
        expect(names(none)).to eq([])
        expect(TokenBudget.estimate(search(query, topics: [ "synth noise", "factory" ], max_tokens: 400, **rest))).to be <= 400
        expect(search(query, topics: [ "factory" ], **rest)).not_to have_key(:next_move)
      end
    end
  end
end
