# frozen_string_literal: true

require "rails_helper"

# Step 6c of docs/plans/done/mariadb-vector-search-plan.md (PR I): the facts' FULLTEXT query finds the entities whose
# active facts hold the query's words, ranks each by its best fact, keeps to the observation-vector channel's
# filters, and runs one fixed SQL text whatever the input (the boolean string comes from FulltextQuery).
RSpec.describe ObservationFulltextSearchStrategy do
  # InnoDB FULLTEXT sees committed rows only: no wrapping transaction, explicit cleanup.
  self.use_transactional_tests = false

  # name => [type, project member?, facts as [content, perspective, status]]
  let(:specs) do
    {
      "Synth Courier Hub" => [ "Service", true, [ [ "Delivers parcel manifests to the warehouse dock every night.", "world", "active" ],
                                                  [ "Courier hub rejects a manifest without a dock code.", nil, "active" ] ] ],
      "Synth Lease Keeper" => [ "Component", true, [ [ "Renews the tenant lease before the deadline.", "experience", "active" ],
                                                     [ "Archived parcel manifests for the warehouse dock.", nil, "obsolete" ] ] ],
      "Synth Night Relay" => [ "Workflow", false, [ [ "Relays warehouse alerts to the night shift mailbox.", nil, "active" ],
                                                    [ "Keeps a parcel log.", nil, "active" ] ] ],
      "Synth Ticket Board" => [ "Component", false, [ [ "Tracks the ParcelManifestImporter backlog in tickets.", nil, "active" ],
                                                      [ "Runs the nightly tenant_sync_job.", nil, "active" ] ] ]
    }
  end
  let!(:project) { MemoryEntity.create!(name: "Synth Fact Project", entity_type: "Project") }
  let!(:entities) do
    EmbeddingService.suppress_inline_embeddings do
      allow(FactKeywordsJob).to receive(:request!).and_return(false)
      specs.to_h do |name, (type, member, facts)|
        entity = MemoryEntity.create!(name: name, entity_type: type, project_id: (project.id if member))
        facts.each do |content, perspective, status|
          entity.memory_observations.create!(content: content, perspective: perspective, status: status,
                                             obsoleted_at: (Time.current unless status == "active"))
        end
        [ name, entity ]
      end
    end
  end

  after do
    ids = [ *entities.values.map(&:id), project.id ]
    observation_ids = MemoryObservation.where(memory_entity_id: ids).pluck(:id)
    MemoryObservation.where(id: observation_ids).delete_all
    MemoryEntity.where(id: ids - [ project.id ]).delete_all # the members first: project_id is a foreign key
    MemoryEntity.where(id: project.id).delete_all
    CommittedRows.delete_audit_rows!(entity_ids: ids, observation_ids: observation_ids)
  end

  def found(query, **options) = described_class.new.search(query, limit: 20, **options).map { |id| MemoryEntity.find(id).name }

  it "finds the entities whose facts hold the words or word prefixes, in any order" do
    expect(found("manifest parcel")).to start_with("Synth Courier Hub")
    expect(found("parc mani", require_all: true)).to eq([ "Synth Courier Hub" ])
    expect(found("dock warehouse", require_all: true)).to eq([ "Synth Courier Hub" ])
    expect(found("renews deadline")).to eq([ "Synth Lease Keeper" ])
  end

  it "lists each entity once; any word is enough unless one fact must hold every one" do
    expect(found("warehouse dock shift")).to contain_exactly("Synth Courier Hub", "Synth Night Relay")
    expect(found("warehouse dock", require_all: true)).to eq([ "Synth Courier Hub" ])
    # Two facts of one entity holding a word each don't make one fact holding both.
    expect(found("mailbox log", require_all: true)).to be_empty
    expect(found("mailbox log")).to eq([ "Synth Night Relay" ])
  end

  it "counts active facts only" do
    expect(found("archived")).to be_empty
    expect(found("archived manifests warehouse")).not_to include("Synth Lease Keeper")
  end

  it "can't split CamelCase or _-joined words, or see words of 1-2 letters" do
    expect(found("manifest importer", require_all: true)).to be_empty
    expect(found("parcelmanifest")).to eq([ "Synth Ticket Board" ])
    expect(found("sync job")).to be_empty
    expect(found("tenant_sync")).to eq([ "Synth Ticket Board" ])
    expect(found("of a")).to be_empty
  end

  it "keeps to the perspective, the scope and the limit, as the observation-vector channel does" do
    expect(found("warehouse", perspective: "world")).to eq([ "Synth Courier Hub" ])
    expect(found("tenant", perspective: "world")).to be_empty
    scope = SearchFilter.build(project_id: project.id).entity_scope
    expect(found("warehouse", scope: scope)).to eq([ "Synth Courier Hub" ])
    expect(found("warehouse", scope: SearchFilter.build(entity_types: [ "Workflow" ]).entity_scope)).to eq([ "Synth Night Relay" ])
    expect(described_class.new.search("parcel warehouse", limit: 1).size).to eq(1)
  end

  it "runs one fixed SQL text, the boolean string bound into it, for any input; none when no word is left" do
    shapes = FulltextHostileInputs::INPUTS.filter_map do |label, text|
      statements = []
      callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?("AGAINST") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect { described_class.new.search(text, limit: 20) }.not_to raise_error, label
      end
      against = FulltextQuery.boolean_query(text)
      expect(against).to be_nil.or(match(FulltextHostileInputs::SAFE_BOOLEAN)), label
      expect(statements.size).to eq(against ? 1 : 0), label
      next unless against

      quoted = MemoryObservation.connection.quote(against)
      expect(statements.first.scan(quoted).size).to eq(2), label # the WHERE and the ORDER BY
      statements.first.gsub(quoted, "?")
    end

    expect(shapes.uniq).to eq([ "SELECT `memory_observations`.`memory_entity_id` FROM `memory_observations` " \
                                "WHERE `memory_observations`.`status` = 'active' AND MATCH(memory_observations.content) AGAINST(? IN BOOLEAN MODE) " \
                                "GROUP BY `memory_observations`.`memory_entity_id` " \
                                "ORDER BY MAX(MATCH(memory_observations.content) AGAINST(? IN BOOLEAN MODE)) DESC, " \
                                "`memory_observations`.`memory_entity_id` ASC LIMIT 20" ])
  end

  it "answers nothing, and logs, when the query fails" do
    allow(MemoryObservation).to receive(:active).and_raise(ActiveRecord::StatementInvalid, "no FULLTEXT index")
    expect(Rails.logger).to receive(:error).with(/ObservationFulltextSearchStrategy: no FULLTEXT index/)

    expect(described_class.new.search("parcel", limit: 5)).to eq([])
  end

  it "lets a timeout through, like the other channels" do
    allow(MemoryObservation).to receive(:active).and_raise(Timeout::Error)

    expect { described_class.new.search("parcel", limit: 5) }.to raise_error(Timeout::Error)
  end
end
