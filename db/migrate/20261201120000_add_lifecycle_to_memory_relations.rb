# frozen_string_literal: true

# Dream State R2-1 (docs/plans/relation-lifecycle-plan.md, item 1): a lifecycle for relations, as
# observations have one. `status` is `active` or `ended`, and every existing row becomes active.
# `ended_at` is when graph_mem learned the relation ended (system time) and `ended_reason` why;
# `valid_from` / `valid_until` are when it held in the world (NULL: unknown). `superseded_by_id` names
# the relation that replaced an ended one; deleting that relation clears the link (ON DELETE SET
# NULL), as for observations. No index on the dates (nothing reads them yet), and no new index on
# `status` (the readers already narrow by an end or the type). No CHECK constraint: the model
# validates, and the graph_mem-sql v2 guards check staged rows.
#
# The same migration adds write provenance (answer 12) to change_sets and audit_logs: the MCP tool
# and the request id behind a write. Internal only, no index; R2-2 writes them. `request_id` is 255
# because ActionDispatch::RequestId keeps a client's X-Request-Id up to 255 characters.
class AddLifecycleToMemoryRelations < ActiveRecord::Migration[8.1]
  def change
    change_table :memory_relations, bulk: true do |t|
      t.string :status, limit: 16, null: false, default: "active"
      t.datetime :ended_at, precision: 6, null: true
      t.string :ended_reason, limit: 255, null: true
      t.datetime :valid_from, precision: 6, null: true
      t.datetime :valid_until, precision: 6, null: true
    end
    add_reference :memory_relations, :superseded_by, null: true, index: true,
                                                     foreign_key: { to_table: :memory_relations, on_delete: :nullify }

    %i[change_sets audit_logs].each do |table|
      change_table table, bulk: true do |t|
        t.string :tool_name, limit: 64, null: true
        t.string :request_id, limit: 255, null: true
      end
    end
  end
end
