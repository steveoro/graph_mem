# frozen_string_literal: true

require "rails_helper"

# Dream State R3-1: a complete scan's missing-entity pass doesn't queue a knowledge-type entity it
# doesn't find for deletion, unless the scan just took its last facts, which an earlier scan wrote.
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

  before { File.write(File.join(root, "README.md"), "# Gadget Project\n\nSynthWidget renders gadget frames.\n") }

  after do
    FileUtils.rm_rf(root)
    AppSettings.where(var: "discovery_knowledge_types").delete_all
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

  it "queues every factless entity, as before, with a blank list" do
    AppSettings.discovery_knowledge_types = ""

    expect(deletions).to contain_exactly(component.id, issue.id)
  end
end
