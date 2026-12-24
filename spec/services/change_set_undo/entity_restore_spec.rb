# frozen_string_literal: true

require "rails_helper"

# 1.103.0: a deleted entity comes back with Undo (docs/plans/done/ranking-undo-and-ui-plan.md, item 1).
RSpec.describe ChangeSetUndo::EntityRestore do
  let!(:project) { MemoryEntity.create!(name: "Synth Project", entity_type: "Project") }
  let!(:app) { entity("SynthApp", parent: project) }
  let!(:service) { entity("SynthService", parent: app, description: "synthetic service", aliases: "SynthSvc") }
  let!(:part) { entity("SynthPart", parent: service) }
  let!(:lib) { entity("SynthLib", parent: project) }

  around do |example|
    Current.actor = "mcp:synthetic"
    example.run
  ensure
    Current.reset
  end

  def entity(name, parent: nil, type: "Component", **attrs)
    created = MemoryEntity.create!(name: name, entity_type: type, **attrs)
    relate(created, parent, "part_of") if parent
    ProjectMembership.sync!(created) if parent
    created.reload
  end

  def relate(from, to, type, **attrs) = MemoryRelation.create!(from_entity: from, to_entity: to, relation_type: type, **attrs)

  def fact(owner, content, **attrs) = MemoryObservation.create!(memory_entity: owner, content: content, **attrs)

  def label(name) = TopicLabel.create!(label: name, label_group: "theme", status: "adopted", source: "operator")

  def delete(*entities)
    ChangeSet.record(kind: "graph.delete") do |context|
      GraphDeleteService.call(operations: entities.map { |deleted| { type: "delete_entity", entity_id: deleted.id } })
      context.uuid
    end
  end

  def undo(uuid) = ChangeSetUndo.call(uuid, actor: "operator:synth")

  # Every row of the graph, without what an undo recomputes.
  def graph
    recomputed = %w[updated_at embedding embedded_at trust_score keywords keywords_at]
    [ MemoryEntity, MemoryObservation, MemoryRelation, TopicAssignment, FactResolution ].to_h do |model|
      [ model.name, model.order(:id).map { |record| record.attributes.except(*recomputed).as_json } ]
    end
  end

  it "brings the entity back as it was: facts, relations, children, labels, links and the references to it" do
    old = fact(service, "SynthService listens on port 4001.", tags: %w[synthetic], confidence: 0.4, perspective: "world")
    current = old.supersede!({ content: "SynthService listens on port 4002." }, reason: "moved")
    truth = fact(service, "SynthService replaced SynthLib's queue.", tags: [ SourceFact::SOURCE_FACT_TAG ])
    fact(service, "SynthService had a queue.").mark_obsolete!(reason: "outdated", outdated_by: truth)
    fact(lib, "SynthLib is the queue.").mark_obsolete!(reason: "outdated", outdated_by: truth)
    current.update_columns(llm_keywords: %w[port], llm_keywords_at: Time.current)
    issue = fact(lib, "SynthLib loses messages.")
    FactResolution.create!(issue_observation: issue, fix_observation: truth, source: "operator")
    TopicAssignment.create!(topic_label: label("synthetic ports"), memory_observation: current, source: "agent")
    TopicAssignment.create!(topic_label: label("synthetic queues"), memory_entity: service, source: "operator")
    relate(service, lib, "depends_on", properties: { "note" => "synthetic" }, weight: 0.5)
    own_new = relate(service, app, "uses")
    relate(service, lib, "uses", status: "ended", ended_at: 1.day.ago, ended_reason: "swapped", superseded_by: own_new)
    outer_new = relate(app, service, "calls")
    relate(app, lib, "calls", status: "ended", ended_at: 1.day.ago, ended_reason: "swapped", superseded_by: outer_new)
    before = graph

    uuid = delete(service)
    expect(MemoryEntity.exists?(service.id)).to be(false)
    expect(MemoryRelation.where(from_entity_id: part.id).pluck(:relation_type, :to_entity_id)).to eq([ [ "part_of", app.id ] ])
    expect(ChangeSet.find_by!(uuid: uuid)).to have_attributes(undo_strategy: "audit", not_undoable_reason: nil, undoable?: true)

    result = undo(uuid)

    expect(result).to be_ok
    expect(result.message).not_to include("skipped")
    expect(graph).to eq(before)
  end

  it "brings back several related entities deleted in one batch" do
    relate(part, lib, "depends_on")
    fact(part, "SynthPart is small.").supersede!({ content: "SynthPart is tiny." })
    before = graph

    uuid = delete(service, part, lib)
    expect(MemoryEntity.where(id: [ service.id, part.id, lib.id ])).to be_empty

    expect(undo(uuid)).to be_ok
    expect(graph).to eq(before)
  end

  it "brings back a deleted Project with Cloud off, and says so" do
    root = MemoryEntity.create!(name: "Synth Cloud", entity_type: "Project", cloud_allowed: true, cloud_root: "/synthetic")

    uuid = ChangeSet.record(kind: "api.write") { |context| RelationMembershipWrite.destroy_entity!(root) && context.uuid }
    result = undo(uuid)

    expect(result.message).to include("Cloud access of 'Synth Cloud' stays off")
    expect(MemoryEntity.find(root.id)).to have_attributes(cloud_allowed: false, cloud_root: nil)
  end

  it "leaves a parked reference stub outside the project it comes back to" do
    stub = entity("SynthStub")
    relate(stub, service, "part_of", properties: { "reference_stub" => true })

    expect(undo(delete(service))).to be_ok
    expect(MemoryRelation.exists?(from_entity_id: stub.id, to_entity_id: service.id)).to be(true)
    expect(stub.reload.project_id).to be_nil
  end

  it "doesn't make an agent's source fact the operator's" do
    claim = fact(service, "SynthService is the source.", tags: [ SourceFact::SOURCE_FACT_TAG ])
    expect(claim.operator_confirmed_fact?).to be(false)

    uuid = delete(service)
    Current.set(actor: "operator:synth") { undo(uuid) }

    expect(AuditLog.where(auditable_type: "MemoryObservation", auditable_id: claim.id).last).to have_attributes(action: "create", actor: "operator:synth")
    expect(MemoryObservation.find(claim.id).operator_confirmed_fact?).to be(false)
  end

  it "skips a label or a link that can't come back, and says how many" do
    issue = fact(lib, "SynthLib loses messages.")
    solved = fact(service, "SynthService retries.")
    FactResolution.create!(issue_observation: issue, fix_observation: solved, source: "operator")
    uuid = delete(service)
    issue.destroy!

    result = undo(uuid)

    expect(result).to be_ok
    expect(result.message).to include("skipped: 1 fact resolution")
    expect(MemoryObservation.exists?(solved.id)).to be(true)
  end

  it "keeps a reference that was filled again since" do
    truth = fact(service, "SynthLib is gone.", tags: [ SourceFact::SOURCE_FACT_TAG ])
    other = fact(lib, "SynthLib was replaced.", tags: [ SourceFact::SOURCE_FACT_TAG ])
    retired = fact(lib, "SynthLib is in use.").mark_obsolete!(reason: "outdated", outdated_by: truth)
    uuid = delete(service)
    retired.reload.update_columns(outdated_by_id: other.id)

    expect(undo(uuid)).to be_ok
    expect(retired.reload.outdated_by_id).to eq(other.id)
  end

  it "recomputes trust once, after every relation is back, with the scores they give" do
    kept = fact(service, "SynthService has trust.")
    [ app, lib, project ].each { |other| relate(service, other, "uses") }
    MemoryRelation.recompute_trust_scores_for([ service.id ])
    trust = kept.reload.trust_score
    uuid = delete(service)
    allow(ObservationTrustRecompute).to receive(:call).and_call_original

    expect(undo(uuid)).to be_ok
    expect(ObservationTrustRecompute).to have_received(:call).once
    expect(kept.reload.trust_score).to eq(trust)
  end

  it "can't be redone: deleting again is a new delete" do
    result = undo(delete(service))

    expect(result.change_set).to have_attributes(undo_strategy: "none", not_undoable_reason: "entity_restored")
    expect(undo(result.change_set.uuid)).to have_attributes(status: :not_undoable, message: /brought a deleted entity back/)
    expect(MemoryEntity.exists?(service.id)).to be(true)
  end

  it "embeds the entity and its facts again after the lock", :with_test_embeddings do
    kept = fact(service, "SynthService is embedded.")
    uuid = delete(service)
    calls = record_embedding_calls!

    expect(undo(uuid)).to be_ok
    expect(calls.size).to eq(2)
    expect(calls).to all(include(held: false, lock_free: true))
    expect([ service, kept ].map { |record| record.reload.embedded_at }).to all(be_present)
  end

  describe "two deletes undone one after the other" do
    it "brings both back in reverse order, and says which one to undo first in the other" do
      relate(service, lib, "depends_on")
      before = graph
      first = delete(service)
      second = delete(lib)

      refused = undo(first)
      expect(refused.status).to eq(:conflict)
      expect(refused.conflicts.sole).to include("(depends_on): entity 'SynthLib' ##{lib.id} is gone", "undo #{second} first")

      expect([ undo(second), undo(first) ]).to all(be_ok)
      expect(graph).to eq(before)
    end

    it "does the same for a child deleted after its parent" do
      before = graph
      first = delete(service)
      second = delete(part)

      expect(undo(first)).to have_attributes(status: :conflict, conflicts: [ /MemoryRelation '#{part.id} part_of #{app.id}' changed since/ ])
      expect([ undo(second), undo(first) ]).to all(be_ok)
      expect(graph).to eq(before)
    end
  end

  describe "refusals, with nothing changed" do
    def expect_refusal(uuid, *messages)
      before = graph
      result = undo(uuid)
      expect(result.status).to eq(:conflict)
      expect(result.conflicts).to match(messages)
      expect(graph).to eq(before)
      expect(ChangeSet.find_by!(uuid: uuid).undoable?).to be(true)
    end

    it "refuses when the name is taken, once for the entity and all its facts and relations" do
      3.times { |n| fact(service, "SynthService fact #{n}.") }
      uuid = delete(service)
      entity("SynthService", parent: project)

      expect_refusal(uuid, "Can't undo: an entity named 'SynthService' exists again in its scope")
    end

    it "refuses when a child was moved since" do
      uuid = delete(service)
      NodeOperationsStrategy.new.move_to_parent(part.id, lib.id)

      expect_refusal(uuid, /part_of #{app.id}' changed since/)
    end

    it "refuses when the project is gone" do
      lone = entity("Synth Lone", type: "Project")
      member = entity("SynthMember", parent: lone)
      uuid = delete(member)
      RelationMembershipWrite.destroy_entity!(lone)

      expect_refusal(uuid, "Can't undo: the project ##{lone.id} of 'SynthMember' is gone")
    end

    it "refuses when the parent is gone, and names it" do
      uuid = delete(part)
      RelationMembershipWrite.destroy_entity!(service)

      expect_refusal(uuid, /\(part_of\): entity 'SynthService' ##{service.id} is gone\z/)
    end
  end
end
