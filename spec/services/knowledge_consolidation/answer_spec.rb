# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1a: a batch's answer is parsed strictly, then held to the name rule, mapped and capped.
RSpec.describe KnowledgeConsolidation::Answer do
  let(:app) { fs_project!("SynthApp") }

  def parse(object, ids = [ 7, 8, 9 ], facts: true)
    described_class.parse(object.is_a?(String) ? object : object.to_json, ids, facts: facts)
  end

  it "takes one JSON object keyed by the batch's ids, and nothing else" do
    expect(parse("not json")).to be_nil
    expect(parse([ { id: 7, aspects: [ "testing" ] } ])).to be_nil

    answer = parse({ "7" => { aspects: [ "Testing" ], themes: [ "Factories" ], kind: "rule" }, "42" => { aspects: [ "testing" ] } })
    expect(answer.entries.keys).to eq([ 7 ])
    expect(answer.entries[7]).to have_attributes(aspects: [ "testing" ], themes: [ "factories" ], kind: "rule")
    expect(answer.counts["ignored"]).to eq(1)
  end

  it "drops a repeated id" do
    answer = parse('{"7": {"aspects": ["testing"], "kind": "rule"}, "8": {"kind": "fix"}, "7": {"aspects": ["release"], "kind": "decision"}}')

    expect(answer.entries.keys).to eq([ 8 ])
    expect(answer.counts["repeated"]).to eq(1)
  end

  it "keeps aspects on the list only, at most 2, and themes by the form rules, at most 3" do
    answer = parse({ "7" => { aspects: [ "testing", "frobnication", "Data Model", "release" ],
                            themes: [ "billing|invoice", "a, b", "x;y", "1234", "Retry  Policy", "retry policies", "ledger", "cart", "tax" ],
                            kind: "how it works" } })

    expect(answer.entries[7]).to have_attributes(aspects: [ "testing", "data model" ], themes: [ "retry policy", "ledger", "cart" ], kind: "how_it_works")
    expect(answer.counts["outside"]).to eq(1)
  end

  it "reads a bad kind as no kind, and an entry with nothing in it as no answer" do
    answer = parse({ "7" => { aspects: [ "testing" ], kind: "chore" }, "8" => { aspects: [], themes: [], kind: "nonsense" }, "9" => "rule" })

    expect(answer.entries[7].kind).to be_nil
    expect(answer.entries.keys).to eq([ 7 ])
  end

  it "takes aspects only from an entity's answer, an empty list included" do
    answer = parse({ "7" => { aspects: [ "implementation" ], themes: [ "task tracking" ] }, "8" => { aspects: [] }, "9" => { themes: [ "billing" ] } },
                   facts: false)

    expect(answer.entries).to eq(7 => described_class::Entry.new(aspects: [ "implementation" ], themes: [], kind: nil),
                                 8 => described_class::Entry.new(aspects: [], themes: [], kind: nil))
    expect(answer.counts["entity_themes"]).to eq(2)
  end

  describe "#resolve!" do
    before { TopicLabelSeed.ensure! }

    let(:match) { TopicLabelMatch.new(project_id: app.id, cloud_capable: false) }
    let(:name_keys) { Set[described_class.name_key("SynthBilling"), described_class.name_key("Invoices")] }

    it "moves a theme that reads as an aspect to the aspects while there is room, else drops it" do
      answer = parse({ "7" => { aspects: [ "testing" ], themes: [ "docs", "unit tests", "docker" ], kind: "rule" },
                       "8" => { aspects: [ "testing", "release" ], themes: [ "docs" ], kind: "rule" },
                       "9" => { themes: [ "docs" ] } }).resolve!(name_keys: Set[described_class.name_key("Docker")], match: match)

      expect(answer.entries.transform_values { |entry| [ entry.aspects, entry.themes.map(&:key) ] })
        .to eq(7 => [ %w[testing documentation], [ "container" ] ], 8 => [ %w[testing release], [] ], 9 => [ [ "documentation" ], [] ])
      expect(answer.counts).to include("new" => 0).and exclude("names")
    end

    it "drops a theme naming a project entity, unless it is a seed" do
      answer = parse({ "7" => { aspects: [ "implementation" ], themes: [ "synth billing", "invoice", "retry policy" ] },
                     "8" => { aspects: [ "testing" ], themes: [ "factories" ] } }).resolve!(name_keys: name_keys | Set["factory"], match: match)

      expect(answer.entries[7].themes.map(&:key)).to eq([ "retry policy" ])
      expect(answer.entries[8].themes.map(&:key)).to eq([ "factory" ])
      expect(answer.counts["names"]).to eq(2)
    end

    it "keeps the first 2 new themes of the batch and drops a third from every fact" do
      answer = parse({ "7" => { aspects: [ "implementation" ], themes: [ "retry policy", "ledger", "factories" ] },
                     "8" => { aspects: [ "implementation" ], themes: [ "cart total", "ledgers" ] },
                     "9" => { aspects: [ "implementation" ], themes: [ "cart total" ] } }).resolve!(name_keys: Set.new, match: match)

      expect(answer.entries[7].themes.map(&:key)).to eq([ "retry policy", "ledger", "factory" ])
      expect(answer.entries[8].themes.map(&:key)).to eq([ "ledger" ])
      expect(answer.entries[9].themes).to eq([])
      expect(answer.counts).to include("new" => 2, "capped" => 2)
    end
  end
end
