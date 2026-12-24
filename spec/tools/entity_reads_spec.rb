# frozen_string_literal: true

require "rails_helper"

# 1.103.0 (docs/plans/done/ranking-undo-and-ui-plan.md, item 3): what an agent's read adds to EntityRead's daily totals.
RSpec.describe "Counting what agents read" do
  let!(:project) { MemoryEntity.create!(name: "SynthApp", entity_type: "Project") }
  let!(:service) { fs_member!(project, "SynthService", "Service") }
  let!(:router) { fs_member!(project, "SynthRouter", "Service") }

  before do
    MemoryObservation.create!(memory_entity: service, content: "SynthService listens on port 4001.")
    MemoryRelation.create!(from_entity: router, to_entity: service, relation_type: "calls")
  end

  after { Current.reset }

  def call(tool, **arguments) = tool.new.call_with_schema_validation!(**arguments).first
  def counts(column) = EntityRead.where("#{column} > 0").pluck(:memory_entity_id, column).to_h

  it "counts the entities a search returns, in each mode" do
    listed = call(SearchTool, query: "SynthService")[:results].pluck(:entity_id)
    expect(listed).to include(service.id)
    expect(counts(:returned)).to eq(listed.index_with(1))

    subgraph = call(SearchTool, query: "SynthRouter", include: %w[observations relations])[:entities].pluck(:entity_id)
    expect(subgraph).to include(router.id)
    expect(counts(:returned)).to eq((listed + subgraph).tally)
    expect(counts(:opened)).to be_empty
  end

  it "counts nothing for the topic lookup, which lists labels" do
    call(SearchTool, list_topics: true)

    expect(EntityRead.count).to eq(0)
  end

  it "counts as opened what get_entities is asked for, by id or name, not what comes with it" do
    call(GetEntitiesTool, entity_ids: [ service.id ])
    call(GetEntitiesTool, entity_ids: [ service.id, "SynthRouter" ])

    expect(counts(:opened)).to eq(service.id => 2, router.id => 1)
    expect(counts(:returned)).to be_empty
  end

  it "counts as opened a traversal's start and a path's two ends" do
    call(TraverseGraphTool, start_entity_id: router.id)
    call(FindShortestPathTool, from_entity_id: router.id, to_entity_id: project.id)

    expect(counts(:opened)).to eq(router.id => 2, project.id => 1)
  end

  it "counts nothing for a refused call or a write" do
    expect { call(GetEntitiesTool, entity_ids: [ service.id ], query: "x" * 3_000) }.to raise_error(GraphMem::InvalidArgumentsError)
    call(GraphWriteTool, observations: [ { entity_id: service.id, text_content: "SynthService restarts nightly." } ])

    expect(EntityRead.count).to eq(0)
  end

  it "counts nothing for the operator's Search page" do
    expect(GraphSearch::Page.call({ "q" => "SynthService", "mode" => "text" }).rows).not_to be_empty

    expect(EntityRead.count).to eq(0)
  end

  it "answers the same when the count can't be written" do
    answer = call(GetEntitiesTool, entity_ids: [ service.id ])
    allow(EntityRead).to receive(:record).and_raise(ActiveRecord::ConnectionNotEstablished, "offline")
    allow(Rails.logger).to receive(:warn)

    expect(call(GetEntitiesTool, entity_ids: [ service.id ])).to eq(answer)
    expect(Rails.logger).to have_received(:warn).with(/EntityRead.*get_entities.*offline/)
    expect(Current.actor).to be_nil
    expect(ToolInvocation.where(tool_name: "get_entities", outcome: "ok").count).to eq(2)
  end
end
