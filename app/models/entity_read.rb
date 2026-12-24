# frozen_string_literal: true

# How often agents were given an entity, as daily totals (1.103.0, docs/plans/done/ranking-undo-and-ui-plan.md, item 3): one
# row per entity and day, with no client, query or text. `returned` counts the `search` calls that listed it, `opened`
# those that asked for it by id: `get_entities`, `traverse_graph`'s start, `find_shortest_path`'s ends. Written after an
# MCP tool has its answer (ApplicationTool#entity_reads); the operator's pages and the REST API don't count. Nothing
# ranks by it. Not audited and never exported; an entity deleted takes its rows (ON DELETE CASCADE).
#
#   EntityRead.record(opened: [ 7, 9 ])
#   EntityRead.opened_count(7) # => 12
class EntityRead < ApplicationRecord
  # A year can be compared with the one before.
  MAX_AGE_DAYS = 400
  # The days the entity panel counts.
  SHOWN_DAYS = 90

  # One statement per call. It reads the ids from memory_entities, so one deleted meanwhile is left out instead of
  # failing the rest, and it never waits for a lock: an entity another session is writing goes uncounted.
  UPSERTS = %w[returned opened].to_h do |column|
    [ column.to_sym, <<~SQL.squish.freeze ]
      SET STATEMENT innodb_lock_wait_timeout = 0 FOR
      INSERT INTO entity_reads (memory_entity_id, read_on, `#{column}`)
      SELECT id, ?, 1 FROM memory_entities WHERE id IN (?) ORDER BY id
      ON DUPLICATE KEY UPDATE `#{column}` = entity_reads.`#{column}` + 1
    SQL
  end.freeze
  private_constant :UPSERTS

  belongs_to :memory_entity

  scope :expired, -> { where(read_on: ...MAX_AGE_DAYS.days.ago.to_date) }

  # Adds one call to today's totals.
  #
  # @param returned [Array<Integer>] the entities it listed; each counts once, an unknown id not at all
  # @param opened [Array<Integer>] the entities it was asked for by id
  # @return [void]
  # @raise [ActiveRecord::LockWaitTimeout] when another session holds one of them; nothing is counted then
  def self.record(returned: [], opened: [])
    { returned: returned, opened: opened }.each do |column, entity_ids|
      ids = entity_ids.compact.uniq
      connection.execute(sanitize_sql_array([ UPSERTS.fetch(column), Date.current, ids ])) if ids.any?
    end
  end

  # @param entity_id [Integer]
  # @return [Integer] how often agents opened the entity in the last SHOWN_DAYS days, today included
  def self.opened_count(entity_id)
    where(memory_entity_id: entity_id, read_on: (SHOWN_DAYS - 1).days.ago.to_date..).sum(:opened)
  end

  # Deletes the rows older than MAX_AGE_DAYS (the daily garbage collection).
  #
  # @return [Integer] number of deleted rows
  def self.prune!
    expired.delete_all
  end
end
