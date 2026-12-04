# frozen_string_literal: true

# Step 6c of docs/plans/done/mariadb-vector-search-plan.md (1.98.0, PR I): a FULLTEXT index on the facts' text, for
# the facts' FULLTEXT search channel (ObservationFulltextSearchStrategy, off by default behind
# `search_fulltext_observations_enabled`). Index only: no column changes, so the SQL exchange's format v2 only
# moves its max_schema (Steve, 2026-12-01, D2).
#
# The table's first FULLTEXT index makes InnoDB add its hidden FTS_DOC_ID column, so MariaDB rebuilds the
# table, its VECTOR KEY included. Measured on synthetic, embedded rows (MariaDB 11.8.9, one development
# machine): about 0.5 s at 5,000 facts and about 29 s at 50,000, nearly all of it the VECTOR KEY's rebuild
# (1.5 s without one); the plan's "As built (PR I)" has the numbers.
class AddFulltextToMemoryObservations < ActiveRecord::Migration[8.1]
  def change
    add_index :memory_observations, :content, type: :fulltext, name: "index_memory_observations_fulltext"
  end
end
