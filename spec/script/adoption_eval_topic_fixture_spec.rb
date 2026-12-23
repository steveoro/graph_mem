# frozen_string_literal: true

require "rails_helper"
require "tmpdir"
require Rails.root.join("script/adoption_eval/topic_fixture").to_s

# script/adoption_eval/topic_fixture.rb (docs/plans/done/knowledge-consolidation-plan.md, R4-3c): the scratch graph of the
# adoption eval's T5 and T6. The guard runs against the test database as it is, whose name doesn't end in _eval; the
# builder's examples give the guard a name that does (no option of the script can).
RSpec.describe "script/adoption_eval/topic_fixture.rb" do
  let(:fixture) { AdoptionEval::TopicFixture }

  around do |example|
    Dir.mktmpdir("topic-fixture") do |dir|
      saved = ENV.fetch("ADOPTION_EVAL_DIR", nil)
      ENV["ADOPTION_EVAL_DIR"] = @dir = dir
      example.run
    ensure
      ENV["ADOPTION_EVAL_DIR"] = saved
    end
  end

  def manifest = JSON.parse(File.read(File.join(@dir, "topic-fixture.json")))

  # The statements the block sends that write or empty anything.
  def writes
    found = []
    reader = ->(*, payload) { found << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE|REPLACE|TRUNCATE|DROP|ALTER|SET)\b/i) }
    ActiveSupport::Notifications.subscribed(reader, "sql.active_record") { yield }
    found
  end

  describe "the guard" do
    it "refuses production, and a database whose name doesn't end in _eval, and never names it" do
      expect { fixture.check!(env: "production", database: "synth_eval") }.to raise_error(fixture::Refused, /production/)
      [ "graph_mem", "graph_mem_test", "synth_eval_b", "synth_evaluation", "" ].each do |name|
        expect { fixture.check!(env: "development", database: name) }
          .to raise_error(fixture::Refused, "refused: the connected database's name doesn't end in _eval")
      end
      expect { fixture.check!(env: "development", database: "synth_eval") }.not_to raise_error
    end

    it "asks the server for the name: on this database neither command writes or empties anything" do
      entity = MemoryEntity.create!(name: "SynthKeep", entity_type: "Component")
      fact = MemoryObservation.create!(memory_entity: entity, content: "synth-keep")
      # The embedding service would let it start: only the guard stands in the way.
      allow(EmbeddingService).to receive_messages(check_connection: { ok: true }, backfill_all: nil)

      expect(fixture.database_name).to eq(ActiveRecord::Base.connection.current_database)
      sent = writes do
        expect { fixture.reset! }.to raise_error(fixture::Refused, /_eval/)
        expect { fixture.report }.to raise_error(fixture::Refused, /_eval/)
        %w[reset report].each { |command| expect { fixture.main([ command ]) }.to raise_error(SystemExit).and output(/refused/).to_stderr }
      end
      expect(sent).to be_empty
      expect([ entity, fact ].map { |row| row.class.exists?(row.id) }).to all(be(true))
      expect(Dir.children(@dir)).to be_empty
    end

    it "takes no option that names a database or skips the check" do
      expect { fixture.main([ "reset", "--force" ]) }.to raise_error(SystemExit).and output(/Usage/).to_stderr
    end
  end

  describe "on an _eval database", :with_test_embeddings do
    before do
      allow(fixture).to receive(:database_name).and_return("synth_eval")
      record_embedding_calls!
    end

    it "rebuilds the same graph each time: ids, facts, labels, kinds and summaries, with every row embedded" do
      stray = MemoryEntity.create!(name: "SynthStray", entity_type: "Component")
      MemoryObservation.create!(memory_entity: stray, content: "synth-stray")
      fixture.reset!
      first = [ manifest.except("hub"), MemoryObservation.order(:id).pluck(:id, :content), TopicAssignment.count ]
      expect(MemoryEntity.order(:id).pluck(:name)).to eq([ "SynthApp", "SynthApp Conventions", "SynthApp release script" ])

      MemoryObservation.create!(memory_entity_id: manifest.dig("hub", "id"), content: "synth-session-fact")
      fixture.reset!

      expect([ manifest.except("hub"), MemoryObservation.order(:id).pluck(:id, :content), TopicAssignment.count ]).to eq(first)
      expect(MemoryEntity.missing_embedding.count + MemoryObservation.missing_embedding.count).to eq(0)
      expect(KnowledgeConsolidation.enabled?).to be(true)
      hub = MemoryEntity.find(manifest.dig("hub", "id"))
      expect(manifest["hub"]).to eq("id" => hub.id, "name" => "SynthApp Conventions", "created_at" => hub.created_at.iso8601)
      expect(hub.active_memory_observations.count).to be_between(30, 40)
      expect(MemoryObservation.find(manifest.dig("issue", "id")).content).to eq("The release script stops when CHANGELOG.md has no Unreleased section.")
    end

    it "reads as a labelled project: the client's context, the outline with a summary per big label, the issue's kind" do
      fixture.reset!
      context = GraphMemContext.for("adoption-eval")
      topics = TopicLabels::ProjectMap.new(context.current_project_id).top
      hub = EntitiesFetchService.call(entity_ids: [ manifest.dig("hub", "id") ])[:entities].sole
      release = EntitiesFetchService.call(entity_ids: [ hub[:entity_id] ], topics: [ "release" ])[:entities].sole

      expect(topics[:aspects].map { |row| row[:label] }).to include("release", "testing", "documentation", "configuration", "convention")
      expect(topics[:themes].map { |row| row[:label] }).to include("changelog", "versioning")
      expect(hub[:topic_outline].select { |row| row[:facts] >= 5 }).to all(include(:summary))
      expect(release[:observations].size).to be_between(5, 12)
      expect(KnowledgeConsolidation::Kinds.read(MemoryObservation.all.to_a).values_at(1, manifest.dig("issue", "id"))).to eq(%w[location issue])
      expect(manifest["labels"]).to include("release", "changelog", "convention").and all(satisfy { |label| TopicLabel.find_by(label: label)&.variant? == false })
      expect(manifest["vocabulary"]).to include("pull request", "docs")
    end

    it "gives labels a pass could give, and no fact states a date format" do
      fixture::FACTS.each do |kind, labels, text|
        groups = labels.split(", ").group_by { |label| TopicLabelSeed::ASPECTS.include?(label) }
        expect(KnowledgeConsolidation::KINDS).to include(kind)
        expect([ groups.fetch(true, []).size, groups.fetch(false, []).size ]).to match([ be_between(1, 2), be <= 3 ]), text
        expect(text).not_to match(/YYYY|ISO.?8601|\bdates?\b|\d{4}-\d{2}/i)
      end
    end

    it "reports counts only: the facts and labels sessions wrote, the date rule, and the links on the issue" do
      fixture.reset!
      expect(fixture.report.values.uniq).to contain_exactly(0, [])

      hub, issue = manifest.values_at("hub", "issue").map { |row| row["id"] }
      GraphWriteService.call(project_id: manifest.dig("project", "id"), operations: [
        { type: "create_observation", entity_id: hub, text_content: "In SynthApp, write release dates as YYYY-MM-DD.", topics: [ "release", "docs", "synthetic calendar" ] },
        { type: "create_observation", entity_id: hub, text_content: "The release script no longer stops.", topics: [ "backup" ], fixes: [ issue ] },
        { type: "create_observation", entity_id: hub, text_content: "synth-unlabelled" }
      ])

      expect(fixture.report).to eq(facts_written: 3, facts_labelled: 2, date_rules: 1, date_rules_labelled: 1, agent_assignments: 4,
                                   on_fixture_labels: 2, on_other_seeds: 1, on_new_themes: 1, issue_links: 1,
                                   new_themes: [ Digest::SHA256.hexdigest(TopicLabel.key_for("synthetic calendar")).first(12) ])
      expect { fixture.main([ "report" ]) }.to output(/\A\{"facts_written":3,.*\}\n\z/).to_stdout
    end

    it "changes nothing when the embedding service doesn't answer" do
      keep = MemoryEntity.create!(name: "SynthKeep", entity_type: "Component")
      allow(EmbeddingService.instance).to receive(:check_connection).and_return({ ok: false })

      expect { fixture.reset! }.to raise_error(fixture::Refused, /embedding service/)
      expect(MemoryEntity.exists?(keep.id)).to be(true)
    end
  end
end
