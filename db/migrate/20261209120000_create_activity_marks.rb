# frozen_string_literal: true

# Dream State R3-3b (docs/plans/done/relation-discovery-plan.md, item 8): when the operator UI and the REST API
# were last used, one row per source ("ui", "api"), for the idle trigger (ScheduledRunCatchUpJob). MCP
# activity is read from tool_invocations. Not a graph table: no graph_mem-sql format change (v2's
# max_schema moves).
class CreateActivityMarks < ActiveRecord::Migration[8.1]
  def change
    create_table :activity_marks do |t|
      t.string :source, limit: 16, null: false
      t.datetime :active_at, precision: 6, null: false
    end
    add_index :activity_marks, :source, unique: true
  end
end
