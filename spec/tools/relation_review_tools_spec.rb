# frozen_string_literal: true

require "rails_helper"

# Dream State R1c's relation_review row through the MCP review tools. Since R2-2 (relation lifecycle
# plan, item 7) apply_maintenance_review applies it: the relation ends, the fact as its reason; no
# tool name, parameter or schema changes.
RSpec.describe "relation_review through the MCP review tools", type: :model do
  let!(:app) { fs_project!("SynthApp") }
  let!(:library) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:uses) { MemoryRelation.create!(from_entity: app, to_entity: library, relation_type: "depends_on") }
  let!(:fact) { fs_observe!(app, "SynthApp no longer uses SynthLib.") }
  let!(:row) do
    item = CompactionReviewApplier::RelationReview.item(RemovalEvidence.edges(after_id: 0, limit: 10).sole, fact)
    CompactionReviewService.seed_report(report_type: "compaction_review", source: "test", items: [ item ]).sole
  end

  it "lists the row with its payload keys" do
    item = ListMaintenanceReviewTool.new.call(kind: "relation_review")[:items].sole

    expect(item[:payload].keys).to match_array(%w[kind relation_id relation_type from_entity_id from_name to_entity_id to_name evidence reason])
    expect(item[:payload]["evidence"]).to include("observation_id" => fact.id, "entity_name" => "SynthApp", "excerpt" => fact.content)
  end

  it "previews with dry_run what ends, writing nothing" do
    preview = ApplyMaintenanceReviewTool.new.call(item_id: row.row_uuid, dry_run: true)

    expect(preview).to include(dry_run: true, kind: "relation_review")
    expect(preview[:preview]).to include(ok: true, warnings: [], effects: [ start_with("Ends 'SynthApp' depends_on 'SynthLib' (##{uses.id})") ])
    expect(uses.reload).to be_active
  end

  it "ends the relation on apply" do
    result = ApplyMaintenanceReviewTool.new.call(item_id: row.row_uuid)

    expect(result).to include(success: true, message: "Ended 'SynthApp' depends_on 'SynthLib' (##{uses.id})")
    expect(uses.reload).to have_attributes(status: "ended", ended_reason: "removal fact ##{fact.id} on 'SynthApp': #{fact.content}")
    expect(row.reload.status).to eq("approved")
  end

  it "answers a gone relation with a validation error that isn't retriable" do
    uses.destroy!

    expect { ApplyMaintenanceReviewTool.new.call(item_id: row.row_uuid) }.to raise_error(GraphMem::InvalidArgumentsError) { |error|
      envelope = ToolError.envelope(error, tool_name: "apply_maintenance_review")
      expect(envelope).to include("category" => "validation", "retriable" => false)
      expect(envelope["message"]).to include("Cannot end relation ##{uses.id}: it no longer exists; dismiss this row")
    }
  end
end
