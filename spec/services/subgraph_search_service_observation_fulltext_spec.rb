# frozen_string_literal: true

require "rails_helper"

# Step 6c of docs/plans/done/mariadb-vector-search-plan.md (PR I): with `search_fulltext_observations_enabled` on,
# subgraph mode takes the entities with an active fact holding every word of the query (any order, word
# prefixes) as extra candidates next to its whole-phrase LIKE on facts; off, nothing changes
# (spec/services/search_fulltext_off_identity_spec.rb).
RSpec.describe SubgraphSearchService, "facts' FULLTEXT candidates" do
  # InnoDB FULLTEXT sees committed rows only: no wrapping transaction, explicit cleanup.
  self.use_transactional_tests = false

  let(:vector_strategy) { instance_double(VectorSearchStrategy, search: [], search_observations: []) }
  # name => [type, facts as [content, perspective, status]]
  let(:specs) do
    {
      "Synth Courier Hub" => [ "Service", [ [ "Delivers parcel manifests to the warehouse dock every night.", "world", "active" ] ] ],
      "Synth Lease Keeper" => [ "Component", [ [ "Archived parcel manifests for the warehouse dock.", nil, "obsolete" ] ] ],
      "Synth Night Relay" => [ "Workflow", [ [ "Relays warehouse alerts to the night shift mailbox.", "experience", "active" ],
                                             [ "Keeps a parcel log.", nil, "active" ] ] ],
      "Synth Ticket Board" => [ "Component", [ [ "Tracks the ParcelManifestImporter backlog.", nil, "active" ] ] ]
    }
  end
  let!(:entities) do
    EmbeddingService.suppress_inline_embeddings do
      allow(FactKeywordsJob).to receive(:request!).and_return(false)
      specs.to_h do |name, (type, facts)|
        entity = MemoryEntity.create!(name: name, entity_type: type)
        facts.each do |content, perspective, status|
          entity.memory_observations.create!(content: content, perspective: perspective, status: status,
                                             obsoleted_at: (Time.current unless status == "active"))
        end
        [ name, entity ]
      end
    end
  end

  before { allow(VectorSearchStrategy).to receive(:new).and_return(vector_strategy) }

  after do
    ids = entities.values.map(&:id)
    observation_ids = MemoryObservation.where(memory_entity_id: ids).pluck(:id)
    MemoryObservation.where(id: observation_ids).delete_all
    MemoryEntity.where(id: ids).delete_all
    CommittedRows.delete_audit_rows!(entity_ids: ids, observation_ids: observation_ids)
    AppSettings.where(var: %w[search_fulltext_observations_enabled search_fulltext_enabled]).delete_all
  end

  def found(query, **options) = described_class.call(query: query, include_observations: false, **options)[:entities].pluck(:name)

  it "adds the entities with an active fact holding every word, in any order or as a prefix, when on" do
    expect(found("manifests parcel")).to be_empty

    AppSettings.search_fulltext_observations_enabled = true

    expect(found("manifests parcel")).to eq([ "Synth Courier Hub" ])
    expect(found("ware dock")).to eq([ "Synth Courier Hub" ])
  end

  it "doesn't add an entity whose facts hold only some of the words, or hold them in two facts, or in an inactive one" do
    AppSettings.search_fulltext_observations_enabled = true

    expect(found("parcel manifests mailbox")).to be_empty
    expect(found("mailbox log")).to be_empty
    expect(found("archived warehouse")).to be_empty
  end

  it "keeps the LIKE matches of facts, including the CamelCase ones FULLTEXT can't split" do
    AppSettings.search_fulltext_observations_enabled = true

    expect(found("ManifestImporter")).to eq([ "Synth Ticket Board" ])
    expect(found("parcel manifests")).to eq([ "Synth Courier Hub" ])
  end

  it "keeps to the perspective and the filter's types, and isn't run when observations aren't searched" do
    AppSettings.search_fulltext_observations_enabled = true

    expect(found("warehouse", perspective: "world")).to eq([ "Synth Courier Hub" ])
    expect(found("warehouse", filter: SearchFilter.build(entity_types: [ "Workflow" ]))).to eq([ "Synth Night Relay" ])
    expect_any_instance_of(ObservationFulltextSearchStrategy).not_to receive(:search)
    found("manifests parcel", search_in_observations: false)
  end

  it "runs with the names' channel switched off, and the names' channel without it" do
    AppSettings.search_fulltext_observations_enabled = true
    expect_any_instance_of(FulltextSearchStrategy).not_to receive(:search)
    expect(found("manifests parcel", search_in_name: false, search_in_aliases: false)).to eq([ "Synth Courier Hub" ])
  end
end
