# frozen_string_literal: true

# Dream State R4-3a (docs/plans/done/knowledge-consolidation-plan.md item 6; approval item A1): the summary of one label's
# facts on one entity with a long fact list, shown on `get_entities`' topic outline. Not a graph table and never
# exported: no graph_mem-sql format change (v2's and v3's max_schema move). A row goes with its entity (ON DELETE
# CASCADE); a label row is never deleted.
class CreateTopicSummaries < ActiveRecord::Migration[8.1]
  def change
    create_table :topic_summaries do |t|
      t.references :memory_entity, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :topic_label, null: false, foreign_key: true
      t.string :summary, limit: 450, null: false
      t.string :facts_digest, limit: 64, null: false
      t.datetime :summarized_at, precision: 6, null: false
      # Inside create_table: the foreign key on memory_entity_id leans on it, so a rollback must drop them together.
      t.index %i[memory_entity_id topic_label_id], unique: true, name: "index_topic_summaries_on_entity_and_label"
    end
  end
end
