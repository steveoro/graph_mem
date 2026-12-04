# frozen_string_literal: true

require "rails_helper"

# Step 6b of docs/plans/done/mariadb-vector-search-plan.md (PR H): with `search_fulltext_enabled` on, subgraph mode
# takes the entities whose name or aliases hold every word of the query (any order, word prefixes) as extra
# candidates next to its whole-phrase LIKE; off, nothing changes (spec/services/search_fulltext_off_identity_spec.rb).
RSpec.describe SubgraphSearchService, "FULLTEXT candidates" do
  # InnoDB FULLTEXT sees committed rows only: no wrapping transaction, explicit cleanup.
  self.use_transactional_tests = false

  let(:vector_strategy) { instance_double(VectorSearchStrategy, search: [], search_observations: []) }
  let(:specs) do
    { "Synth Order Service" => [ "Service", "billing-gateway" ], "Synth Service for Orders" => [ "Component", nil ],
      "Synth Order Archive" => [ "Service", nil ], "SynthServiceOrderKit" => [ "Component", nil ] }
  end
  let!(:entities) do
    EmbeddingService.suppress_inline_embeddings do
      specs.to_h { |name, (type, aliases)| [ name, MemoryEntity.create!(name: name, entity_type: type, aliases: aliases) ] }
    end
  end

  before { allow(VectorSearchStrategy).to receive(:new).and_return(vector_strategy) }

  after do
    MemoryEntity.where(id: entities.values.map(&:id)).delete_all
    CommittedRows.delete_audit_rows!(entity_ids: entities.values.map(&:id))
    AppSettings.where(var: "search_fulltext_enabled").delete_all
  end

  def found(query, **options) = described_class.call(query: query, include_observations: false, **options)[:entities].pluck(:name)

  it "adds the entities holding every word, in any order or as a prefix, when on" do
    expect(found("service order synth")).to be_empty

    AppSettings.search_fulltext_enabled = true

    expect(found("service order synth")).to contain_exactly("Synth Order Service", "Synth Service for Orders")
    expect(found("ord serv")).to contain_exactly("Synth Order Service", "Synth Service for Orders")
    expect(found("gateway billing")).to eq([ "Synth Order Service" ])
  end

  it "doesn't add an entity holding only some of the words" do
    AppSettings.search_fulltext_enabled = true

    expect(found("synth order archive service")).to be_empty
    expect(found("order archive")).to eq([ "Synth Order Archive" ])
  end

  it "keeps the LIKE matches, including the CamelCase ones FULLTEXT can't split" do
    AppSettings.search_fulltext_enabled = true

    expect(found("ServiceOrder")).to eq([ "SynthServiceOrderKit" ])
    expect(found("synth order")).to contain_exactly("Synth Order Service", "Synth Order Archive", "Synth Service for Orders")
  end

  it "keeps to the filter's types, and isn't run when name or aliases is left out" do
    AppSettings.search_fulltext_enabled = true

    expect(found("service order", filter: SearchFilter.build(entity_types: [ "Component" ]))).to eq([ "Synth Service for Orders" ])
    expect_any_instance_of(FulltextSearchStrategy).not_to receive(:search)
    found("service order", search_in_aliases: false)
    found("service order", search_in_name: false)
  end
end
