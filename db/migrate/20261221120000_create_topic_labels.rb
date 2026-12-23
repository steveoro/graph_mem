# frozen_string_literal: true

# Dream State R4-1a (docs/plans/done/knowledge-consolidation-plan.md, items 1-4 and 7; approval items A1 and A9):
# the topic vocabulary (`topic_labels`), the labels on facts and entities (`topic_assignments`), the pass's
# state per fact and per entity (`consolidation_facts`, `consolidation_entities`) and the "fixed by" links
# (`fact_resolutions`, empty until R4-2). None is a graph table: no graph_mem-sql format change (v2's
# max_schema moves). Rows pointing at a fact or an entity go with it (ON DELETE CASCADE); a label row is
# never deleted, only ignored or merged.
class CreateTopicLabels < ActiveRecord::Migration[8.1]
  SOURCES_CHECK = "source IN ('pass', 'operator', 'agent')"

  def change
    create_table :topic_labels do |t|
      # The lookup key (FactKeywords::LlmWords.key of `label`): compared byte for byte.
      t.string :key, limit: 64, null: false, collation: "utf8mb4_bin"
      t.string :label, limit: 64, null: false
      t.string :label_group, limit: 16, null: false
      t.string :status, limit: 16, null: false, default: "counting"
      t.string :source, limit: 16, null: false, default: "learned"
      t.references :variant_of, null: true, foreign_key: { to_table: :topic_labels }
      t.integer :uses, null: false, default: 0
      t.integer :holders, null: false, default: 0
      t.integer :projects, null: false, default: 0
      t.json :own_project_ids, null: true
      t.datetime :counted_at, precision: 6, null: true
      t.string :decided_by, limit: 255, null: true
      t.datetime :decided_at, precision: 6, null: true
      t.timestamps
    end
    add_index :topic_labels, :key, unique: true
    add_index :topic_labels, %i[label_group status]

    create_table :topic_assignments do |t|
      t.references :topic_label, null: false, index: false, foreign_key: true
      t.references :memory_observation, null: true, foreign_key: { on_delete: :cascade }
      t.references :memory_entity, null: true, foreign_key: { on_delete: :cascade }
      t.string :source, limit: 16, null: false
      t.datetime :created_at, precision: 6, null: false
      t.check_constraint "(memory_observation_id IS NULL) <> (memory_entity_id IS NULL)", name: "topic_assignments_one_target"
      t.check_constraint SOURCES_CHECK, name: "topic_assignments_source"
      # Inside create_table: the foreign key on topic_label_id leans on these, so a rollback must drop them with the table.
      t.index %i[topic_label_id memory_observation_id], unique: true, name: "index_topic_assignments_on_label_and_fact"
      t.index %i[topic_label_id memory_entity_id], unique: true, name: "index_topic_assignments_on_label_and_entity"
    end

    create_table :consolidation_facts do |t|
      t.references :memory_observation, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.string :kind, limit: 16, null: true
      t.string :content_sha, limit: 64, null: false
      t.integer :attempts, null: false, default: 0
      t.datetime :classified_at, precision: 6, null: true
      t.datetime :resolutions_checked_at, precision: 6, null: true
    end

    create_table :consolidation_entities do |t|
      t.references :memory_entity, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.string :content_sha, limit: 64, null: false
      t.integer :attempts, null: false, default: 0
      t.datetime :classified_at, precision: 6, null: true
    end

    create_table :fact_resolutions do |t|
      t.references :issue_observation, null: false, index: false, foreign_key: { to_table: :memory_observations, on_delete: :cascade }
      t.references :fix_observation, null: false, index: true, foreign_key: { to_table: :memory_observations, on_delete: :cascade }
      t.string :source, limit: 16, null: false
      t.datetime :created_at, precision: 6, null: false
      t.check_constraint "issue_observation_id <> fix_observation_id", name: "fact_resolutions_not_self"
      t.check_constraint SOURCES_CHECK, name: "fact_resolutions_source"
      t.index %i[issue_observation_id fix_observation_id], unique: true, name: "index_fact_resolutions_on_pair"
    end
  end
end
