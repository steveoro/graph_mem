# frozen_string_literal: true

# How often agents were given an entity, as daily totals (docs/plans/done/ranking-undo-and-ui-plan.md, item 3; approved with
# the plan). Not a graph table and never exported: no graph_mem-sql format change (v2's and v3's max_schema move). A row
# goes with its entity (ON DELETE CASCADE).
class CreateEntityReads < ActiveRecord::Migration[8.1]
  def change
    create_table :entity_reads do |t|
      t.references :memory_entity, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.date :read_on, null: false
      t.integer :returned, null: false, default: 0
      t.integer :opened, null: false, default: 0
      # Inside create_table: the foreign key on memory_entity_id leans on it, so a rollback must drop them together.
      t.index %i[memory_entity_id read_on], unique: true
    end
  end
end
