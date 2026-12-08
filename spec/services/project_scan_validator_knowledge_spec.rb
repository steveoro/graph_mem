# frozen_string_literal: true

require "rails_helper"

# Dream State R3-1 (plan items 7.2 and 7.3): validation leaves the manual facts and the edges of a
# knowledge-type entity alone, and never questions a discovery edge or a usage edge into knowledge.
RSpec.describe ProjectScanValidator, "knowledge entities", type: :service do
  let(:project) { MemoryEntity.create!(name: "SynthApp", entity_type: "Project") }
  let(:service) { fs_member!(project, "SynthService", "Service") }
  let(:cache) { fs_member!(project, "SynthCache", "Service") }
  let(:task) { fs_member!(project, "SynthTask", "Task") }
  let(:step) { fs_member!(project, "SynthStep", "Step") }
  # The scanned files name SynthService only: every other target is "not found in the scan context".
  let(:context_text) { "SynthService caches the lookups." }

  def validate
    described_class.new(project_entity: project, scan_id: SecureRandom.uuid, created_entity_ids: Set.new, context_text: context_text,
                        extracted_data: {}, project_root: "synth_app", logger: Logger.new(File::NULL)).call
  end

  def edge(from, to, type, **properties)
    MemoryRelation.create!(from_entity: from, to_entity: to, relation_type: type, properties: properties)
  end

  def fact(entity, content, source: nil)
    MemoryObservation.create!(memory_entity: entity, content: content, source: source)
  end

  def rows(result) = result.scan_review_items.map { |item| item.slice(:kind, :relation_id, :observation_id) }

  describe "edges" do
    it "queues no row for a manual SynthService implements SynthTask" do
      edge(service, task, "implements")

      expect(validate.scan_review_items).to be_empty
    end

    it "queues no row for a discovery edge, even code to code" do
      edge(service, cache, "depends_on", source: "relation_discovery", verb: "add")

      expect(validate.scan_review_items).to be_empty
    end

    it "queues no row for a knowledge entity's own outgoing depends_on" do
      edge(step, cache, "depends_on")

      expect(validate.scan_review_items).to be_empty
    end

    it "still queues a manual code-to-code SynthService depends_on SynthCache whose target the files no longer name" do
      relation = edge(service, cache, "depends_on")

      expect(rows(validate)).to eq([ { kind: "delete_relation", relation_id: relation.id } ])
    end
  end

  describe "facts" do
    it "leaves a knowledge entity's manual facts alone, with or without another entity named" do
      cache
      fact(task, "Added SynthCache to warm the lookups.")
      fact(step, "Remember to warm it at boot.")

      expect(validate.scan_review_items).to be_empty
    end

    it "still checks the facts an earlier scan wrote on a knowledge entity" do
      stale = fact(task, "Nothing here names a known entity.", source: "project_scan:old:reconcile")

      result = validate

      expect(result.observations_obsoleted).to eq(1)
      expect(stale.reload).to be_obsolete
    end

    it "still checks a code entity's manual facts" do
      orphan = fact(service, "Remember to warm it at boot.")

      expect(rows(validate)).to eq([ { kind: "delete_observation", observation_id: orphan.id } ])
    end
  end

  describe "the setting" do
    after { AppSettings.where(var: "discovery_knowledge_types").delete_all }

    it "checks every entity, as before, when the list is blank" do
      AppSettings.discovery_knowledge_types = ""
      into_task = edge(service, task, "implements")
      from_step = edge(step, cache, "depends_on")
      orphan = fact(task, "Remember to warm it at boot.")

      expect(rows(validate)).to contain_exactly({ kind: "delete_relation", relation_id: into_task.id },
                                                { kind: "delete_relation", relation_id: from_step.id },
                                                { kind: "delete_observation", observation_id: orphan.id })
    end

    it "matches the stored type by its canonical type, case-insensitively" do
      AppSettings.discovery_knowledge_types = "TODO"
      edge(service, task, "implements")
      from_step = edge(step, cache, "depends_on")

      expect(rows(validate)).to eq([ { kind: "delete_relation", relation_id: from_step.id } ])
    end
  end
end
