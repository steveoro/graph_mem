# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3a (plan item 5, answer 32): finding a topic label by use, by name or by meaning.
RSpec.describe GraphSearch::TopicList do
  let(:app) { fs_project!("SynthApp") }

  def lookup(query = nil, **options) = GraphSearch.call(query: query, list_topics: true, context_scope: nil, **options)

  def label!(name, uses: 0, projects: 0, **attributes)
    TopicLabel.create!({ label: name, label_group: "theme", status: "adopted", source: "learned", uses: uses, projects: projects }.merge(attributes))
  end

  def forms(result) = result[:results].pluck(:label)

  # Caches each label's vector as a pass does, at an angle from the query's.
  def cache_vectors!(query, distances)
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    frame = ->(form) { format(TopicLabelMatch::FRAME, form) }
    vectors = distances.to_h { |form, distance| [ frame.call(form), kc_vector(kc_angle(distance)) ] }.merge(frame.call(query) => kc_vector(0.0))
    allow(EmbeddingService.instance).to receive(:embed) { |text| vectors.fetch(text) }
    match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
    distances.each_key { |form| match.vector(form) }
  end

  context "with a vocabulary" do
    before { TopicLabelSeed.ensure! }

    it "lists the labels most used first, with no ignored label and each variant on its canonical row" do
      flag = label!("feature flag", uses: 40, projects: 3)
      label!("feature toggle", uses: 5, status: "variant", variant_of: flag)
      label!("synth noise", uses: 90, status: "ignored")
      label!("retry policy", uses: 50, projects: 1, status: "counting")

      found = lookup(per_page: 2)
      expect(found).to include(mode: "topic_list", retrieval: {}, pagination: { total_topics: 50, per_page: 2, current_page: 1, total_pages: 25 })
      expect(found[:results]).to eq([ { label: "retry policy", group: "theme", uses: 50, projects: 1 },
                                      { label: "feature flag", group: "theme", uses: 40, projects: 3, variants: [ "feature toggle" ] } ])
      expect(forms(lookup(per_page: 100))).to include("architecture", "factory").and(exclude("feature toggle", "synth noise"))
      expect(forms(lookup(per_page: 2, page: 2)).size).to eq(2)
    end

    it "puts a project's own labels first, with its counts; one with none gets the seeds and the adopted labels" do
      label!("feature flag", uses: 40)
      label!("retry policy", uses: 50, status: "counting")
      hub = fs_member!(app, "SynthHub")
      2.times { |index| kc_assign!(fs_observe!(hub, "Synthetic cache note #{index}."), "cache", source: "pass") }

      found = lookup(project_id: app.id)
      expect(found[:results].first).to eq(label: "cache", group: "theme", uses: 0, projects: 0, facts: 2, entities: 1, variants: [ "caching" ])
      expect(found[:results].second).to include(label: "retry policy", facts: 0, entities: 0)
      empty = lookup(project_id: fs_project!("SynthShop").id, per_page: 100)
      expect(forms(empty)).to start_with("feature flag").and(exclude("retry policy"))
      expect(forms(empty)).to include(*TopicLabelSeed::ASPECTS)
      expect { lookup(project_id: hub.id) }.to raise_error(GraphMem::InvalidArgumentsError, "project_id must be the id of a Project entity.")
    end

    it "matches by key, then by name, a variant's forms included, then by meaning within the distance", :with_test_embeddings do
      flag = label!("feature flag", uses: 3)
      label!("feature toggle", status: "variant", variant_of: flag)
      label!("release date", uses: 1)
      label!("synth noise", status: "ignored")
      6.times { |index| label!("near label #{('a'.ord + index).chr}") }
      near = (0..5).to_h { |index| [ "near label #{('a'.ord + index).chr}", 0.10 + (index * 0.01) ] }
      cache_vectors!("release dates", { "versioning" => 0.18, "changelog" => 0.26, "release" => 0.05, "synth noise" => 0.01 }.merge(near))

      found = lookup("release dates")
      expect(found[:results].map { |row| [ row[:label], row[:match] ] }).to eq([ [ "release date", "key" ], [ "release", "name" ],
                                                                                *near.keys.first(5).map { |form| [ form, "near" ] } ])
      expect(found[:results].last[:distance]).to be_within(0.001).of(0.14)
      expect(found[:retrieval]).to eq(semantic: true)
    end

    it "finds a renamed label by its new and its old name, in one row" do
      flag = label!("feature flag", uses: 3, projects: 1)
      label!("feature toggle", status: "variant", variant_of: flag)

      { "feature flags" => "key", "Feature Toggle" => "key", "toggle" => "name" }.each do |query, match|
        expect(lookup(query)[:results]).to eq([ { label: "feature flag", group: "theme", uses: 3, projects: 1, variants: [ "feature toggle" ], match: match } ])
      end
    end

    it "embeds the query only, and matches a label with no cached vector by key and name alone", :with_test_embeddings do
      cache_vectors!("order returns", { "versioning" => 0.2 })
      expect(EmbeddingService.instance).to receive(:embed).once.with(format(TopicLabelMatch::FRAME, "order returns"))

      expect(forms(lookup("order returns"))).to eq([ "versioning" ])
    end

    it "says so when the embedding service is down, and what to try when nothing matches" do
      found = lookup("quantum gardening")
      expect(found).to include(results: [], retrieval: { semantic: false, near_skipped: be_present },
                               next_move: "No label matches these words; try other words, or `list_topics: true` with no `query` for the labels most used.")
      expect(forms(lookup("release dates"))).to eq([ "release" ])
    end
  end

  it "lists the seeds from their constants on a server with no vocabulary, with no counts, and writes nothing" do
    found = nil
    expect { found = lookup(per_page: 100) }.not_to change(TopicLabel, :count).from(0)

    expect(found[:results].size).to eq(TopicLabelSeed::SEEDS.size)
    expect(found[:results].first).to eq(label: "api", group: "aspect")
    expect(lookup("factories", project_id: app.id)[:results]).to eq([ { label: "factory", group: "theme", facts: 0, entities: 0, match: "key" } ])
    expect(lookup("docs")[:results]).to eq([ { label: "documentation", group: "aspect", variants: [ "docs" ], match: "key" } ])
  end

  it "refuses every other argument, and a blank query" do
    message = "`list_topics` finds labels and takes only `query`, `project_id`, `page` and `per_page`; to find what carries a label, pass `topics` instead."
    [ { topics: [ "release" ] }, { kinds: [ "fix" ] }, { include: [ "observations" ] }, { entity_types: [ "Service" ] }, { subtree_entity_id: app.id },
      { perspective: "world" }, { max_tokens: 500 }, { as_of: "2026-12-01" }, { occurred_after: "2026-12-01" } ].each do |arguments|
      expect { lookup("release", **arguments) }.to raise_error(GraphMem::InvalidArgumentsError, message)
    end
    expect { lookup(" ") }.to raise_error(GraphMem::InvalidArgumentsError, "Query term cannot be blank.")
  end
end
