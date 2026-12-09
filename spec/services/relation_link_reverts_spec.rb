# frozen_string_literal: true

require "rails_helper"

# Dream State R3-3a, plan item 5's "Specs for the revert reading": a revert is a delete of the rule's edge by
# a person or an agent, or an Undo of its run (answer 19); an end is never one, nor graph_mem's own deletes.
RSpec.describe RelationLinkReverts do
  include ActiveSupport::Testing::TimeHelpers

  let!(:project) { fs_project!("Synth Project") }
  let(:operator) { FactSupersedeHelpers::OPERATOR_ACTOR }
  let(:agent) { "mcp:graph_delete" }

  before { RelationVerbSeed.ensure! }
  after { AppSettings.where(var: "relation_links_auto_apply").delete_all }

  # A run whose link pass wrote `count` add edges, SynthService<n> implements SynthStep<n>, through the writer.
  def written!(count)
    AppSettings.relation_links_auto_apply = true
    run = CompactionRun.create!(status: "completed", phase: "relationship_discovery", stats: {}, started_at: Time.current)
    candidates = Array.new(count) do
      n = (@n = @n.to_i + 1)
      step = fs_member!(project, "SynthStep#{n}", "Step")
      service = fs_member!(project, "SynthService#{n}", "Service")
      [ step.id, service.id, fs_observe!(step, "Added SynthService#{n}.").id, "add", "knowledge_code" ]
    end
    MaintenanceReport.create!(report_type: RelationDiscoveryRun::REPORT_TYPE,
                              data: { "source_ref" => run.id, "finished_at" => Time.current.iso8601, "candidates" => candidates })
    RelationLinkWriter.call(run)
    @set = ChangeSet.where(kind: described_class::KIND).order(:id).last
    MemoryRelation.where(id: AuditLog.where(change_set_id: @set.id, action: "create").select(:auditable_id)).order(:id).to_a
  end

  def add_verb = RelationVerb.find_by!(verb: "add", shape: "knowledge_code")
  def suppressions = MaintenanceReportSuppression.where(source: "reverted")
  def as(actor, kind = nil, &block) = Current.set(actor: actor) { kind ? ChangeSet.record(kind: kind, &block) : yield }
  def graph_delete(type, **attributes) = as(agent) { GraphDeleteService.call(operations: [ { type: type, **attributes } ]) }

  it "reads an operator's Remove as a revert: the pair is suppressed for good and the verb's reverted count grows" do
    edge = written!(1).first

    as(operator) { ExploreEdits.new.remove_relation(edge) }

    expect(described_class.call).to include("applied" => 1, "reverted" => 1, "suppressed" => 1, "suspended" => [])
    expect(suppressions.sole).to have_attributes(signature: "relation_link|#{[ edge.from_entity_id, edge.to_entity_id ].minmax.join('|')}",
                                                 report_type: "compaction_review", expires_at: nil)
    expect(add_verb).to have_attributes(applied_count: 1, reverted_count: 1, status: "confirmed")
    expect(described_class.call).to include("reverted" => 1, "suppressed" => 0)
  end

  it "reads graph_delete, REST DELETE and a person's delete_relation review row as reverts too, and a Redo of a Remove" do
    edges = written!(4)
    graph_delete("delete_relation", relation_id: edges[0].id)
    as("api:synth-agent", "api.write") { RelationMembershipWrite.destroy!(edges[1], reason: "wrong") }
    row = CompactionReviewService.seed_report(report_type: "scan_review", source: "project_scan", items: [ { kind: "delete_relation", relation_id: edges[2].id, reason: "Target gone" } ]).sole
    as(operator) { CompactionReviewService.apply(row.row_uuid, {}, report_type: "scan_review") }
    removed = as(operator) { ExploreEdits.new.remove_relation(edges[3]) }
    undo = ChangeSetUndo.call(removed[:change_set_uuid], actor: operator)
    expect(ChangeSetUndo.call(undo.change_set.uuid, actor: operator)).to be_ok

    expect(described_class.call).to include("applied" => 4, "reverted" => 4, "suppressed" => 4)
  end

  it "reads an Undo of the run as a revert of every edge in it" do
    edges = written!(3)

    expect(ChangeSetUndo.call(@set.uuid, actor: operator)).to be_ok

    expect(MemoryRelation.where(id: edges.map(&:id))).to be_empty
    expect(described_class.call).to include("applied" => 3, "reverted" => 3, "suppressed" => 3)
    expect(add_verb.reverted_count).to eq(3)
  end

  it "never reads an edge deleted with its entity, by an entity delete or a merge (an operator's, an agent's), as a revert" do
    edges = written!(3)
    graph_delete("delete_entity", entity_id: edges[0].to_entity_id)
    twin = fs_member!(project, "SynthServiceTwin", "Service")
    MemoryRelation.create!(from_entity: twin, to_entity_id: edges[1].to_entity_id, relation_type: "implements")
    expect(NodeOperationsStrategy.new.merge_into(edges[1].from_entity_id, twin.id)).to include(success: true)
    other = fs_member!(project, "SynthServiceOther", "Service")
    MemoryRelation.create!(from_entity: other, to_entity_id: edges[2].to_entity_id, relation_type: "implements")
    graph_delete("merge_entities", source_entity_id: edges[2].from_entity_id, target_entity_id: other.id)

    expect(MemoryRelation.where(id: edges.map(&:id))).to be_empty
    expect(described_class.call).to include("applied" => 3, "reverted" => 0, "suppressed" => 0)
    expect(suppressions).to be_empty
  end

  it "never reads an end as a revert: the removal-fact policy's, an operator's End…, an agent's end_relation" do
    edges = written!(3)
    as("policy:auto_apply_relation_review", "policy.auto_apply_relation_review") { RelationLifecycle.end!(edges[0], reason: "Removed it.") }
    as(operator) { ExploreEdits.new.end_relation(edges[1], reason: "No longer true.") }
    graph_delete("end_relation", relation_id: edges[2].id, reason: "Replaced.")

    expect(MemoryRelation.ended.where(id: edges.map(&:id)).count).to eq(3)
    expect(described_class.call).to include("applied" => 3, "reverted" => 0, "suppressed" => 0)
    expect(add_verb.reverted_count).to eq(0)
  end

  it "reads an ended edge deleted later as a revert" do
    edge = written!(1).first
    graph_delete("end_relation", relation_id: edge.id, reason: "No longer true.")
    graph_delete("delete_relation", relation_id: edge.id)

    expect(described_class.call).to include("reverted" => 1, "suppressed" => 1)
  end

  it "never reads graph_mem's own deletes as reverts: a retype through review, a relation_integrity duplicate" do
    edges = written!(2)
    as(operator, "review.apply") { CompactionReviewApplier::RelationRetype.retype!(edges[0], "depends_on") }
    keep = MemoryRelation.create!(from_entity_id: edges[1].to_entity_id, to_entity_id: edges[1].from_entity_id, relation_type: "implements")
    row = CompactionReviewService.seed_report(report_type: "compaction_review", source: "integrity",
                                              items: [ { kind: "relation_integrity", issue_kind: "reverse_pair", payload: { keep_id: keep.id, delete_ids: [ edges[1].id ] } } ]).sole
    expect(as(operator) { CompactionReviewService.apply(row.row_uuid, {}) }).to include(success: true)

    expect(MemoryRelation.where(id: edges.map(&:id))).to be_empty
    expect(described_class.call).to include("applied" => 2, "reverted" => 0, "suppressed" => 0)
  end

  [ [ 10, 2, true ], [ 10, 1, false ], [ 9, 2, false ] ].each do |applied, removed, suspends|
    it "#{suspends ? 'suspends' : "doesn't suspend"} a verb with #{removed} of #{applied} edges removed" do
      edges = written!(applied)
      edges.first(removed).each { |edge| graph_delete("delete_relation", relation_id: edge.id) }

      expect(described_class.call["suspended"]).to eq(suspends ? [ "add|knowledge_code" ] : [])
      expect(add_verb).to have_attributes(status: suspends ? "suspended" : "confirmed", applied_count: applied, reverted_count: removed)
      expect(RelationVerb.suspensions).to eq(suspends ? [ "add (knowledge → code): #{removed} of #{applied} removed" ] : [])
    end
  end

  it "counts after Resume only the edges applied since, so the old reverts don't suspend the verb again" do
    written!(10).first(2).each { |edge| graph_delete("delete_relation", relation_id: edge.id) }
    described_class.call
    travel 1.second
    expect(RelationVerbDecision.resume(add_verb)).to have_attributes(ok: true)

    expect(described_class.call["suspended"]).to eq([])
    expect(add_verb).to have_attributes(status: "confirmed", applied_count: 0, reverted_count: 0)
  end
end
