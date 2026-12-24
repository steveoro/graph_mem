# frozen_string_literal: true

# The operator's saved searches (docs/plans/done/ranking-undo-and-ui-plan.md, item 6; approved with the plan). Not a graph
# table and never exported: no graph_mem-sql format change (v2's and v3's max_schema move).
class CreateSavedSearches < ActiveRecord::Migration[8.1]
  def change
    create_table :saved_searches do |t|
      t.string :name, null: false, limit: 80, index: { unique: true }
      t.json :params, null: false
      t.timestamps
    end
  end
end
