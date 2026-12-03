# frozen_string_literal: true

require "rails_helper"

# PR H review (Graphy, #225): the FULLTEXT switch is read in the same statement as the weights
# (AppSettings.search_settings), not in one of its own. This counts every statement on the settings table
# during one search through GraphSearch (the `search` tool's path):
#
# - summary mode: one, as on 1.97.0, where it was the weights' read; the switch adds no statement;
# - subgraph mode: one when name and aliases are both searched (1.97.0 read no setting there: the switch has to
#   be read once per search, uncached, to know whether to run the channel), none otherwise.
RSpec.describe "Settings queries per search" do
  let(:combined_read) do
    vars = AppSettings::SEARCH_SETTING_VARS.map { |var| "'#{var}'" }.join(",")
    "SELECT var, value FROM #{AppSettings.table_name} WHERE var IN (#{vars})"
  end

  before do
    EmbeddingService.suppress_inline_embeddings do
      MemoryEntity.create!(name: "Synth Order Service", entity_type: "Service", aliases: "order api")
    end
    # The first search after EmbeddingService's instance is reset builds it, and it reads its own settings
    # then (once per process, as on 1.97.0); warm it up so what is counted is a search's own reads.
    summary_search
  end

  after { AppSettings.where(var: AppSettings::SEARCH_SETTING_VARS).delete_all }

  def settings_statements
    pattern = /\bFROM\s+`?#{AppSettings.table_name}`?\b/i
    statements = []
    callback = lambda do |_name, _start, _finish, _id, payload|
      statements << payload[:sql] if payload[:name] != "SCHEMA" && !payload[:cached] && payload[:sql].match?(pattern)
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    statements
  end

  def summary_search = GraphSearch.call(query: "order service", context_scope: nil, per_page: 10)

  def subgraph_search(**options)
    GraphSearch.call(query: "order service", context_scope: nil, per_page: 10, include: %w[relations], **options)
  end

  it "reads the switch and the five weights in one statement" do
    expect(AppSettings::SEARCH_SETTING_VARS).to eq(%w[search_fulltext_enabled search_weight_text search_weight_entity_vector
                                                     search_weight_observation_vector search_weight_temporal search_weight_fulltext])
    expect(settings_statements { AppSettings.search_settings }).to eq([ combined_read ])
  end

  context "with the switch off" do
    it "runs one settings query in summary mode, as on 1.97.0, with nothing stored or the switch stored off" do
      expect(settings_statements { summary_search }).to eq([ combined_read ])

      AppSettings.search_fulltext_enabled = false
      AppSettings.search_weight_fulltext = 2.0
      expect(settings_statements { summary_search }).to eq([ combined_read ])
    end

    it "runs one settings query in subgraph mode, and none when aliases or names aren't searched" do
      expect(settings_statements { subgraph_search }).to eq([ combined_read ])
      expect(settings_statements { subgraph_search(search_in_aliases: false) }).to be_empty
      expect(settings_statements { subgraph_search(search_in_name: false) }).to be_empty
    end
  end

  context "with the switch on" do
    before { AppSettings.search_fulltext_enabled = true }

    it "still runs one settings query per search, in either mode" do
      expect(settings_statements { summary_search }).to eq([ combined_read ])
      expect(settings_statements { subgraph_search }).to eq([ combined_read ])
    end
  end
end
