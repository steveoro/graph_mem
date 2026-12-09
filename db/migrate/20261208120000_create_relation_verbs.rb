# frozen_string_literal: true

# Dream State R3-2 (docs/plans/done/relation-discovery-plan.md, item 3): one row per (verb, shape) that
# dream state's mention rule counts, with the operator's decision about it. `verb` is MentionWording's
# key ("add", "cause by"), `shape` the holder's and the mentioned entity's class ("knowledge_code").
# Counts are the latest run's, recomputed by every run; the mapping (`relation_type`, `direction`) is
# set by a confirmation or the seed. `applied_count`, `reverted_count` and `resumed_at` are R3-3's.
# Not a graph table: no graph_mem-sql format change (v2's max_schema moves).
class CreateRelationVerbs < ActiveRecord::Migration[8.1]
  def change
    create_table :relation_verbs do |t|
      t.string :verb, limit: 24, null: false
      t.string :shape, limit: 24, null: false
      t.string :status, limit: 16, null: false, default: "counting"
      t.string :source, limit: 16, null: false, default: "learned"
      t.string :relation_type, limit: 255, null: true
      t.string :direction, limit: 8, null: true
      t.integer :uses, null: false, default: 0
      t.integer :pairs, null: false, default: 0
      t.integer :holders, null: false, default: 0
      t.integer :passive_uses, null: false, default: 0
      t.json :type_pairs, null: true
      t.json :example_observation_ids, null: true
      t.datetime :counted_at, precision: 6, null: true
      t.integer :applied_count, null: false, default: 0
      t.integer :reverted_count, null: false, default: 0
      t.datetime :resumed_at, precision: 6, null: true
      t.string :suggested_type, limit: 255, null: true
      t.string :suggested_direction, limit: 8, null: true
      t.float :suggested_similarity, null: true
      t.string :suggested_from_verb, limit: 24, null: true
      t.string :confirmed_by, limit: 255, null: true
      t.datetime :confirmed_at, precision: 6, null: true
      t.timestamps
    end
    add_index :relation_verbs, %i[verb shape], unique: true
    add_index :relation_verbs, :status
  end
end
