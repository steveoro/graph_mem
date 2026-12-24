# frozen_string_literal: true

require "rails_helper"

RSpec.describe SavedSearch do
  let!(:alpha) { MemoryEntity.create!(name: "Alpha Service", entity_type: "Project") }

  def saved(name: "Synth widgets", **params) = described_class.new(name: name, search: { q: "synth" }.merge(params))

  it "keeps the Search page's own parameters, without the page and the defaults" do
    search = saved(q: " synth ", mode: "text", project_id: alpha.id.to_s, types: [ "", "Component" ], match: [ "", "name" ],
                   occurred_after: "2026-01-01", include_obsolete: "1", page: "3", as_of: "", unknown: "x")

    expect(search).to be_valid
    expect(search.params).to eq("q" => "synth", "mode" => "text", "project_id" => alpha.id.to_s, "types" => [ "Component" ],
                                "match" => [ "name" ], "occurred_after" => "2026-01-01", "include_obsolete" => "1")
    expect(saved(mode: "auto", match: GraphSearch::Page::MATCH_FLAGS.keys).params).to eq("q" => "synth")
  end

  it "refuses what the Search page refuses, with its message, and never searches" do
    allow(GraphSearch::Summary).to receive(:call).and_call_original
    {
      { project_id: "0" } => "project_id must be the id of a Project entity.",
      { perspective: "synthetic" } => /perspective/,
      { occurred_after: "someday" } => 'invalid temporal bound (expected ISO 8601): "someday"',
      { types: Array.new(SearchFilter::MAX_ENTITY_TYPES + 1) { |i| "Type#{i}" } } => /entity_types must be a list/,
      { match: [ "" ] } => /At least one search field/,
      { q: "x" * (GraphSearch::Page::MAX_QUERY_LENGTH + 1) } => /at most #{GraphSearch::Page::MAX_QUERY_LENGTH} characters/,
      { q: " " } => "Query term cannot be blank."
    }.each do |params, message|
      search = saved(**params)
      expect(search).not_to be_valid, params.to_s
      expect(search.errors.full_messages).to contain_exactly(message), params.to_s
    end
    expect(GraphSearch::Summary).not_to have_received(:call)
  end

  it "is as lenient as the page in Exact mode, which reads the project and type filters only" do
    params = { mode: "exact", occurred_after: "someday" }

    expect(GraphSearch::Page.call({ q: "synth" }.merge(params)).error).to be_nil
    expect(saved(**params)).to be_valid
    expect(saved(mode: "exact", project_id: "0")).not_to be_valid
  end

  it "needs a name of its own, of at most 80 characters" do
    saved(name: "  Synth   widgets ").save!

    expect(described_class.sole.name).to eq("Synth widgets")
    expect(saved(name: "SYNTH WIDGETS")).not_to be_valid
    expect(saved(name: " ")).not_to be_valid
    expect(saved(name: "x" * 81)).not_to be_valid
    expect(saved(name: "x" * 80)).to be_valid
  end

  it "holds at most 50, and a rename still works when full" do
    now = Time.current
    described_class.insert_all!(Array.new(50) { |i| { name: "Synth #{i}", params: { q: "synth" }, created_at: now, updated_at: now } })

    expect(saved(name: "One more")).not_to be_valid
    expect(described_class.first.update(name: "Renamed")).to be(true)
  end

  it "lists by name" do
    %w[beta Alpha gamma].each { |name| saved(name: name).save! }

    expect(described_class.listed.map(&:name)).to eq(%w[Alpha beta gamma])
  end
end
