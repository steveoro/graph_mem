# frozen_string_literal: true

require "rails_helper"

# Dream State R3-1: a complete scan's missing-entity pass doesn't queue a knowledge-type entity it
# doesn't find for deletion, unless the scan just took its last facts, which an earlier scan wrote,
# or an earlier scan wrote one of its active outgoing relations.
RSpec.describe ProjectScanner, "missing knowledge entities" do
  include LlmSpecHelpers

  let(:root) { Dir.mktmpdir("missing-knowledge-scan") }
  let(:provider) do
    FakeProvider.new do |*|
      { ok: true, done_reason: "stop", prompt_tokens: 10, error: nil, latency_ms: 1.0,
        text: { project: { name: "Gadget Project" },
                architecture: [ { entity: { name: "SynthWidget", type: "Class" }, observations: [ "SynthWidget renders gadget frames." ] } ] }.to_json }
    end
  end
  let(:project) { MemoryEntity.create!(name: "Gadget Project", entity_type: "Project") }
  let!(:issue) { fs_member!(project, "SynthIssue", "Issue") }
  let!(:component) { fs_member!(project, "SynthGadget", "Component") }
  let(:service) { MemoryEntity.create!(name: "SynthService", entity_type: "Service") } # global: outside the subtree
  let(:prior_scan) { { "source" => "project_scan:old:reconcile", "scan_id" => "old" } }

  before { File.write(File.join(root, "README.md"), "# Gadget Project\n\nSynthWidget renders gadget frames.\n") }

  after do
    FileUtils.rm_rf(root)
    AppSettings.where(var: "discovery_knowledge_types").delete_all
  end

  def affects!(entity, **attributes)
    MemoryRelation.create!(from_entity: entity, to_entity: service, relation_type: "affects", **attributes)
  end

  def deletions
    result = with_llm_provider(provider) { described_class.new(project_root: root, project_name: "Gadget Project").call }
    expect(result.partial).to be(false)
    result.scan_review_items.select { |item| item[:kind] == "delete_entity" }.map { |item| item[:entity_id] }
  end

  it "queues no delete_entity row for a factless knowledge entity, and one for a factless code entity as before" do
    expect(deletions).to eq([ component.id ])
  end

  it "still queues a knowledge entity whose last facts the scan just obsoleted, an earlier scan's" do
    practice = fs_member!(project, "SynthPractice", "BestPractice")
    old = MemoryObservation.create!(memory_entity: practice, content: "SynthPractice keeps frames small.", source: "project_scan:old:reconcile")

    expect(deletions).to contain_exactly(component.id, practice.id)
    expect(old.reload).to be_obsolete
  end

  it "still queues a factless knowledge entity with an active outgoing relation an earlier scan wrote" do
    affects!(issue, properties: prior_scan)

    expect(deletions).to contain_exactly(component.id, issue.id)
  end

  context "with a knowledge entity an earlier scan made next to it" do
    let!(:step) { fs_member!(project, "SynthStep", "Step").tap { |entity| affects!(entity, properties: prior_scan) } }

    it "doesn't count a relation with no source" do
      affects!(issue)

      expect(deletions).to contain_exactly(component.id, step.id)
    end

    it "doesn't count an ended relation an earlier scan wrote" do
      affects!(issue, properties: prior_scan, status: "ended", ended_at: Time.current, ended_reason: "SynthService was retired")

      expect(deletions).to contain_exactly(component.id, step.id)
    end
  end

  it "queues every factless entity, as before, with a blank list" do
    AppSettings.discovery_knowledge_types = ""

    expect(deletions).to contain_exactly(component.id, issue.id)
  end
end
