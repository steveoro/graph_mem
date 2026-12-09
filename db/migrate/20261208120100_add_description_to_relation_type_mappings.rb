# frozen_string_literal: true

# Dream State R3-2 (docs/plans/done/relation-discovery-plan.md, item 4): the gloss of a learned relation
# type, one sentence the operator writes when creating it ("a work item modifies code: it changes code
# that already exists"). Nullable: a mapping or an accepted type of R1a has none.
class AddDescriptionToRelationTypeMappings < ActiveRecord::Migration[8.1]
  def change
    add_column :relation_type_mappings, :description, :string, limit: 500, null: true
  end
end
