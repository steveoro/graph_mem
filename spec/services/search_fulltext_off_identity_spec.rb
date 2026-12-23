# frozen_string_literal: true

require "rails_helper"

# Step 6b of docs/plans/done/mariadb-vector-search-plan.md (PR H; Steve, 2026-12-03): the FULLTEXT channel ships
# off, and while it is off search (summary and subgraph modes) and summarize's entity lookup give exactly
# what they gave before it existed: the same results, order, scores and matched fields. The golden
# (spec/fixtures/search/fulltext_off_golden.json) was captured from the code before PR H, on the committed
# synthetic set of spec/support/fulltext_identity_set.rb; its entries aimed at facts ("... fact ...") from the
# code before PR I (step 6c), whose facts' FULLTEXT channel has its own switch, off here too. In three summarize
# entries the facts that tie are in the order of 1.103.0, the newest first; nothing else in them changed.
RSpec.describe "Search with the FULLTEXT switch off", :fulltext_identity do
  # InnoDB FULLTEXT sees committed rows only: no wrapping transaction, explicit cleanup.
  self.use_transactional_tests = false

  let(:golden) { JSON.parse(FulltextIdentitySet::GOLDEN_PATH.read) }

  around do |example|
    travel_to(FulltextIdentitySet::NOW) do
      cleanup_fulltext_identity_set!
      example.run
    ensure
      cleanup_fulltext_identity_set!
      AppSettings.where("var LIKE ?", "search\\_%").delete_all
      AppSettings.clear_cache
    end
  end

  before do
    seed_fulltext_identity_set!
    stub_fulltext_identity_vectors!
  end

  def expect_golden
    snapshot = fulltext_identity_snapshot
    aggregate_failures do
      expect(snapshot.keys).to eq(golden.keys)
      golden.each { |label, expected| expect(golden_comparable(snapshot[label])).to eq(golden_comparable(expected)), "#{label} differs" }
    end
  end

  it "gives the pre-FULLTEXT results with nothing stored" do
    expect_golden
  end

  it "gives the same with the switch stored off, whatever the FULLTEXT weight (0 would otherwise change the tie-break)" do
    AppSettings.search_fulltext_enabled = false
    [ 0.0, 3.0 ].each do |weight|
      AppSettings.search_weight_fulltext = weight
      expect_golden
    end
  end

  it "would see the channel if it ran: with the switch on, the same calls differ" do
    AppSettings.search_fulltext_enabled = true
    snapshot = fulltext_identity_snapshot

    expect(snapshot["hybrid service order"].map(&:last).flatten).to include("fulltext")
    expect(snapshot["subgraph service order synth"]).not_to eq(golden["subgraph service order synth"])
  end

  # PR I (step 6c): the facts' FULLTEXT channel has its own switch, off here too.
  it "gives the same with the facts' switch stored off, whatever the facts' FULLTEXT weight" do
    AppSettings.search_fulltext_observations_enabled = false
    [ 0.0, 3.0 ].each do |weight|
      AppSettings.search_weight_observation_fulltext = weight
      expect_golden
    end
  end

  it "would see the facts' channel if it ran: with its switch on, the calls aimed at facts differ, and an obsolete fact counts for nothing" do
    AppSettings.search_fulltext_observations_enabled = true
    snapshot = fulltext_identity_snapshot

    hits = snapshot["hybrid fact parcel manifests"].to_h { |name, _score, fields| [ name, fields ] }
    expect(hits["Gold Courier Hub"]).to eq(%w[observation_fulltext])
    expect(hits).not_to have_key("Gold Lease Keeper") # its only parcel manifests fact is obsolete
    expect(snapshot["subgraph fact manifests parcel"]).not_to eq(golden["subgraph fact manifests parcel"])
    expect(snapshot["subgraph fact manifests parcel"]["entities"].pluck("name")).to include("Gold Courier Hub")
    expect(golden_comparable(snapshot["subgraph fact importer manifest"])).to eq(golden_comparable(golden["subgraph fact importer manifest"])) # CamelCase
  end
end
