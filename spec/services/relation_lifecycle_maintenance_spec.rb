# frozen_string_literal: true

require "rails_helper"

# Relation lifecycle plan, item 4, R2-3: the relation_types sweep canonicalizes ended rows too, never
# queues an ended variant of part_of (skipped_ended), keeps a merged edge active when either row is,
# and keeps an ended variant's end under merged_from; the integrity repair keeps a reverse pair's
# active edge over an ended one.
RSpec.describe "Relation lifecycle in the sweep and the repair" do
  let(:service) { MemoryEntity.create!(name: "SynthService", entity_type: "Service") }
  let(:widget) { MemoryEntity.create!(name: "SynthWidget", entity_type: "Component") }
  let(:project) { fs_project!("SynthApp") }

  around do |example|
    RelationTypeMapping.reset_canonicalize_cache!
    example.run
  ensure
    RelationTypeMapping.reset_canonicalize_cache!
  end

  # A relation stored with a raw type (the save callback would canonicalize it), ended when asked.
  def stored_relation(from, to, stored_type, ended: nil, **attributes)
    relation = MemoryRelation.create!(from_entity: from, to_entity: to, relation_type: "synth_placeholder_#{SecureRandom.hex(4)}", **attributes)
    RelationLifecycle.end!(relation, reason: ended, valid_until: Time.utc(2026, 3, 31)) if ended
    relation.update_column(:relation_type, stored_type)
    relation
  end

  describe RelationTypeSweep do
    it "retypes an ended variant in place, and never queues an ended variant of part_of" do
      retyped = stored_relation(service, widget, "Depends On", ended: "SynthWidget was replaced")
      orphan = MemoryEntity.create!(name: "SynthStray", entity_type: "Component")
      ended_part_of = stored_relation(orphan, project, "child_of", ended: "SynthStray left SynthApp")

      expect(described_class.call(dry_run: true)[:counts]).to include("retyped" => 1, "skipped_ended" => 1, "queued" => 0)
      summary = described_class.call

      expect(summary[:counts]).to include("retyped" => 1, "skipped_ended" => 1, "queued" => 0)
      expect(retyped.reload).to have_attributes(relation_type: "depends_on", status: "ended")
      expect(ended_part_of.reload).to have_attributes(relation_type: "child_of", status: "ended")
      expect(MaintenanceReportRow.where(kind: "relation_retype")).to be_empty
      expect(I18n.t("system.relation_types.counts.skipped_ended")).to eq("Skipped (ended)")
    end

    it "keeps the twin active when either row is, and an ended variant's end under merged_from" do
      twin = MemoryRelation.create!(from_entity: service, to_entity: widget, relation_type: "depends_on", properties: { "via" => "synth http" })
      variant = stored_relation(service, widget, "Depends On", ended: "SynthWidget was replaced", valid_from: Time.utc(2025, 1, 1))

      described_class.call

      expect(MemoryRelation.exists?(variant.id)).to be(false)
      expect(twin.reload).to be_active
      expect(twin.properties["merged_from"]).to eq([ {
        "relation_id" => variant.id, "relation_type" => "Depends On", "status" => "ended", "ended_at" => variant.ended_at.iso8601,
        "ended_reason" => "SynthWidget was replaced", "valid_from" => "2025-01-01T00:00:00Z", "valid_until" => "2026-03-31T00:00:00Z"
      } ])
    end

    it "reactivates an ended twin of an active variant, and keeps two ended rows ended" do
      twin = MemoryRelation.create!(from_entity: service, to_entity: widget, relation_type: "depends_on")
      RelationLifecycle.end!(twin, reason: "SynthWidget was dropped")
      variant = stored_relation(service, widget, "Depends On", valid_from: Time.utc(2026, 6, 1))
      both = MemoryRelation.create!(from_entity: widget, to_entity: service, relation_type: "depends_on")
      RelationLifecycle.end!(both, reason: "SynthService was dropped")
      stored_relation(widget, service, "depends-on", ended: "SynthService left")

      described_class.call

      expect(MemoryRelation.exists?(variant.id)).to be(false)
      expect(twin.reload).to have_attributes(status: "active", ended_at: nil, ended_reason: nil, valid_from: Time.utc(2026, 6, 1))
      audit = AuditLog.where(auditable_type: "MemoryRelation", auditable_id: twin.id, action: "update").order(:id).last
      expect(audit.changed_fields["status"]).to eq("from" => "ended", "to" => "active")
      expect(both.reload).to have_attributes(status: "ended", ended_reason: "SynthService was dropped")
      expect(both.properties["merged_from"].sole).to include("status" => "ended", "ended_reason" => "SynthService left")
    end
  end

  describe RelationIntegrityRepairer do
    it "keeps a reverse pair's active edge over an older ended one" do
      older = MemoryRelation.create!(from_entity: service, to_entity: widget, relation_type: "relates_to")
      newer = MemoryRelation.create!(from_entity: widget, to_entity: service, relation_type: "relates_to")
      RelationLifecycle.end!(older, reason: "SynthWidget was replaced")

      result = described_class.call(dry_run: false, review_ambiguous: false)

      expect(result.reverse_pairs.sole).to include(keep_id: newer.id, delete_id: older.id)
      expect(MemoryRelation.exists?(newer.id)).to be(true)
      expect(MemoryRelation.exists?(older.id)).to be(false)
    end
  end
end
