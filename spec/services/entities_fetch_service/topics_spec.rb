# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3a (plan item 5): `get_entities` by topic and kind, the labels and the outline of a long list, and
# the kind and the links of each fact.
RSpec.describe EntitiesFetchService::Topics do
  let(:app) { fs_project!("SynthApp") }
  let(:hub) { fs_member!(app, "SynthApp Conventions", "BestPractice") }

  before { TopicLabelSeed.ensure! }

  def fact!(content, *labels, entity: hub, kind: nil, **attributes)
    fs_observe!(entity, content, **attributes).tap do |fact|
      labels.each { |label| kc_assign!(fact, label, source: "pass") }
      kc_kind!(fact, kind) if kind
    end
  end

  def fetch(entity = hub, **options) = EntitiesFetchService.call(entity_ids: [ entity.id ], **options)

  def loaded(result) = result[:entities].sole[:observations].pluck(:observation_id)

  # A list past OUTLINE_MIN_FACTS: 13 testing facts, 9 release ones, 2 with both and 3 with no label.
  def long_list!
    { %w[testing] => 11, %w[release] => 7, %w[testing release] => 2, [] => 3 }.to_h do |labels, count|
      [ labels, Array.new(count) { |index| fact!("Synthetic convention #{labels.join(' ')} #{index}.", *labels) } ]
    end
  end

  describe "`topics`" do
    it "loads the facts with one of the labels, their own or their entity's, by any form of the name" do
      release = fact!("Each release bumps the minor version.", "release")
      other = fact!("Specs build real records.", "testing")
      layout = fs_member!(hub, "SynthLayout")
      kc_assign!(app, "architecture", source: "operator")
      kc_assign!(layout, "view", source: "operator")
      title = fact!("The title is centred.", entity: layout)

      expect(loaded(fetch(topics: [ "Releases" ]))).to eq([ release.id ])
      expect(loaded(fetch(topics: %w[release testing]))).to eq([ release.id, other.id ])
      expect(loaded(fetch(layout, topics: [ "views" ]))).to eq([ title.id ])
      found = fetch(layout, topics: [ "architecture" ])
      expect(found).to include(topics_unknown: [])
      expect(found).not_to have_key(:next_move)
      expect(found[:entities].sole).to include(observations_truncated: false, topics: [ { label: "view", group: "theme", from: "own" }, { label: "architecture", group: "aspect", from: app.id } ])
      expect(fetch(topics: [ "release" ])[:entities].sole[:observations_truncated]).to be(true)
    end

    it "reads a variant as its canonical label, and a renamed label by its new and its old name" do
      flagged = fact!("Rollouts sit behind a flag.", "feature flag")
      toggled = fact!("A toggle is removed once it is on for everyone.", "feature toggle")
      TopicLabel.find_by!(key: "feature toggle").update!(status: "variant", variant_of: TopicLabel.find_by!(key: "feature flag"))

      [ "feature flag", "Feature toggles" ].each { |name| expect(loaded(fetch(topics: [ name ]))).to eq([ flagged.id, toggled.id ]) }
    end

    it "lists an unknown and an ignored label, says how to find others, and still answers for the known ones" do
      release = fact!("Each release bumps the minor version.", "release")
      fact!("Noise.", "synth noise")
      TopicLabel.find_by!(key: "synth noise").update!(status: "ignored")

      found = fetch(topics: [ "synth noise", "never used", "release" ])
      expect(found[:topics_unknown]).to eq([ "synth noise", "never used" ])
      expect(found[:next_move]).to eq("Call `search` with `list_topics: true` and a `query` to find the labels in use.")
      expect(loaded(found)).to eq([ release.id ])
      expect(loaded(fetch(topics: [ "never used" ]))).to eq([])
    end

    it "reads the labels of a call's entities and facts in one query each, for ten entities as for one" do
      entities = Array.new(10) { |index| fs_member!(hub, "SynthLayout #{index}") }
      entities.each { |entity| fact!("The title of #{entity.name} is centred.", "release", entity: entity) }
      count = lambda do |ids|
        queries = 0
        counter = ->(*, payload) { queries += 1 if payload[:sql].include?("FROM `topic_assignments`") && !payload[:cached] }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
          expect(EntitiesFetchService.call(entity_ids: ids, topics: [ "release" ])[:entities].flat_map { |row| row[:observations] }.size).to eq(ids.size)
        end
        queries
      end

      expect([ count.call(entities.map(&:id)), count.call(entities.first(1).map(&:id)) ]).to eq([ 2, 2 ])
    end

    it "combines with a query, a limit, a perspective and a token budget" do
      facts = [ "Tag the release after CI.", "Bump the version file in the release.", "Write the changelog entry." ].map { |text| fact!(text, "release") }
      log = fact!("Tagged the first release.", "release", perspective: "experience")
      fact!("The version file is read at boot.")

      ranked = fetch(topics: [ "release" ], query: "version file", observation_limit: 1)
      expect(loaded(ranked)).to eq([ facts.second.id ])
      expect(ranked[:entities].sole[:observations_truncated]).to be(true)
      expect(loaded(fetch(topics: [ "release" ], perspective: "experience"))).to eq([ log.id ])

      tight = fetch(topics: [ "release", "never used" ], max_tokens: 60)
      expect(tight[:entities]).to be_empty
      wide = fetch(topics: [ "release", "never used" ], max_tokens: 2_000)
      expect(loaded(wide)).to match_array([ *facts, log ].map(&:id))
      expect(TokenBudget.estimate(wide)).to be <= 2_000
    end

    it "refuses more than ten labels, and one that isn't 1 to 40 characters" do
      [ Array.new(11) { |index| "label #{index}" }, [ " " ], [ "x" * 41 ] ].each do |topics|
        expect { fetch(topics: topics) }.to raise_error(GraphMem::InvalidArgumentsError, "topics must be a list of 1 to 10 labels of 1 to 40 characters.")
      end
    end
  end

  describe "the outline" do
    it "counts a long list's own labels, the most facts first, with their summaries, then the facts with none" do
      long_list!
      TopicSummary.create!(memory_entity: hub, topic_label: TopicLabel.find_by!(key: "release"), summary: "Each release bumps the minor version.",
                           facts_digest: "0", summarized_at: Time.current)
      kc_assign!(hub, "convention", source: "operator")

      entity = fetch[:entities].sole
      expect(entity[:topic_outline]).to eq([ { label: "testing", group: "aspect", facts: 13 },
                                             { label: "release", group: "aspect", facts: 9, summary: "Each release bumps the minor version." }, { label: nil, facts: 3 } ])
      expect(entity).to include(observations_truncated: false, topics: [ { label: "convention", group: "aspect", from: "own" } ])
      expect(entity[:observations].size).to eq(23)
      expect(fetch(topics: [ "release" ])[:entities].sole[:topic_outline].size).to eq(3)
    end

    it "is absent at 20 facts, and for a long list with no label of its own" do
      facts = Array.new(20) { |index| fact!("Synthetic convention #{index}.", "testing") }
      expect(fetch[:entities].sole).not_to have_key(:topic_outline)

      fact!("One more.")
      expect(fetch[:entities].sole).to have_key(:topic_outline)
      TopicAssignment.where(memory_observation_id: facts.map(&:id)).delete_all
      expect(fetch[:entities].sole.keys).to eq(%i[entity_id name entity_type description created_at updated_at observations_truncated observations])
    end

    it "lists the labels past the fifteenth by name and count only, before the facts with none" do
      common = ("a".."o").map { |letter| "synth part #{letter}" }
      common.each { |label| 2.times { |index| fact!("Note #{index} on #{label}.", label) } }
      fact!("Each release bumps the minor version.", "release", "changelog")
      fact!("Unlabelled.")
      TopicSummary.create!(memory_entity: hub, topic_label: TopicLabel.find_by!(key: "release"), summary: "Release steps.",
                           facts_digest: "0", summarized_at: Time.current)

      expect(fetch[:entities].sole[:topic_outline]).to eq([ *common.map { |label| { label: label, group: "theme", facts: 2 } },
                                                            { label: "changelog", facts: 1 }, { label: "release", facts: 1 }, { label: nil, facts: 1 } ])
    end

    it "breaks an aspect over 40 facts down by theme, and a theme by aspect" do
      19.times { |index| fact!("Fixture note #{index}.", "testing", "fixture", "factory") }
      15.times { |index| fact!("Factory note #{index}.", "testing", "factory") }
      8.times { |index| fact!("Other testing note #{index}.", "testing") }
      8.times { |index| fact!("Factory detail #{index}.", "factory") }

      rows = fetch[:entities].sole[:topic_outline]
      expect(rows).to eq([ { label: "factory", group: "theme", facts: 42, aspects: [ { label: "testing", facts: 34 }, { label: nil, facts: 8 } ] },
                           { label: "testing", group: "aspect", facts: 42,
                             themes: [ { label: "factory", facts: 34 }, { label: "fixture", facts: 19 }, { label: nil, facts: 8 } ] },
                           { label: "fixture", group: "theme", facts: 19 } ])
    end
  end

  describe "the outline-first load (topic_outline_only_over)" do
    it "returns the outline and the facts with no own label past the setting, unless the call narrows the list" do
      lists = long_list!
      all = lists.values.flatten.map(&:id)
      expect(loaded(fetch)).to match_array(all)

      AppSettings.topic_outline_only_over = 22
      found = fetch
      expect(loaded(found)).to eq(lists[[]].map(&:id))
      expect(found[:entities].sole).to include(observations_truncated: true, topic_outline: be_present)
      expect(found[:next_move]).to include("again with `topics`")
      expect(loaded(fetch(topics: [ "release" ])).size).to eq(9)
      expect([ loaded(fetch(query: "convention")).size, loaded(fetch(observation_limit: 5)).size ]).to eq([ 23, 5 ])

      AppSettings.topic_outline_only_over = 23
      expect(fetch).not_to have_key(:next_move)
      expect(loaded(fetch)).to match_array(all)
    end

    it "loads a long list with no label in full" do
      21.times { |index| fact!("Synthetic convention #{index}.") }
      AppSettings.topic_outline_only_over = 5

      expect(loaded(fetch).size).to eq(21)
    end
  end

  describe "kinds and links" do
    it "loads only the kinds asked for, with `topics` too, and shows each fact's kind" do
      rule = fact!("Never tag before CI is green.", "release", kind: "rule")
      fix = fact!("The tag step waits for CI.", "release")
      issue = fact!("Tags were cut on red builds.", "testing", kind: "issue")
      FactResolution.create!(issue_observation: issue, fix_observation: fix, source: "agent")

      expect(fetch[:entities].sole[:observations].map { |row| row.slice(:observation_id, :kind, :fixed_by, :fixes) }).to eq([
        { observation_id: rule.id, kind: "rule" }, { observation_id: fix.id, kind: "fix", fixes: [ issue.id ] },
        { observation_id: issue.id, kind: "issue", fixed_by: [ { id: fix.id, entity: hub.name, created_at: fix.created_at.to_date.iso8601 } ] }
      ])
      expect(loaded(fetch(kinds: %w[fix issue]))).to eq([ fix.id, issue.id ])
      expect(loaded(fetch(kinds: %w[fix issue], topics: [ "release" ]))).to eq([ fix.id ])
      expect(fetch(kinds: [ "fix" ])[:entities].sole[:observations_truncated]).to be(true)
      expect { fetch(kinds: [ "bug" ]) }.to raise_error(GraphMem::InvalidArgumentsError, /received bug/)
    end
  end
end
