# frozen_string_literal: true

# The live graph-health numbers, read by one class instead of three copies: the `get_graph_stats` tool,
# `GET /api/v1/maintenance/stats`, Background jobs' totals line (MaintenanceDashboardSnapshot) and the
# System › Graph stats page. Every method is a read; nothing is cached across instances, and the
# degrees (the costliest read) are computed once per instance.
#
#   stats = GraphStats.new
#   stats.totals          # => { entities: 12, observations: 30, relations: 9, ended_relations: 1, audit_logs: 80 }
#   stats.god_node_count  # => 0
class GraphStats
  # An entity with more relations than this (either end, ended ones included) is a god node.
  GOD_NODE_DEGREE_THRESHOLD = 100
  # How many entities the most connected, god node and recently updated lists hold.
  LIST_SIZE = 10

  # @return [Hash] `{ entities:, observations:, relations:, ended_relations:, audit_logs: }` (Integers;
  #   `relations` counts every row, ended ones too)
  def totals
    {
      entities: MemoryEntity.count,
      observations: MemoryObservation.count,
      relations: MemoryRelation.count,
      ended_relations: MemoryRelation.ended.count,
      audit_logs: AuditLog.count
    }
  end

  # @return [Hash{String => Integer}] entity count per `entity_type`, biggest first
  def entity_type_distribution
    MemoryEntity.group(:entity_type).order("count_all DESC").count
  end

  # @return [Integer] entities with no observation and no relation at either end
  def orphan_count
    MemoryEntity
      .left_joins(:memory_observations)
      .where(memory_observations: { id: nil })
      .where.not(id: MemoryRelation.select(:from_entity_id))
      .where.not(id: MemoryRelation.select(:to_entity_id))
      .count
  end

  # @return [Array<Hash>] the ten entities with the most relations, most first:
  #   `{ id:, name:, entity_type:, relation_count: }`
  def most_connected
    entity_rows(ranked_degrees.first(LIST_SIZE))
  end

  # @return [Array<Hash>] the first ten entities whose degree is above GOD_NODE_DEGREE_THRESHOLD, same shape
  #   as #most_connected
  def god_nodes
    entity_rows(ranked_degrees.select { |_id, count| count > GOD_NODE_DEGREE_THRESHOLD }.first(LIST_SIZE))
  end

  # @return [Integer] how many entities are above GOD_NODE_DEGREE_THRESHOLD (not capped at ten)
  def god_node_count
    ranked_degrees.count { |_id, count| count > GOD_NODE_DEGREE_THRESHOLD }
  end

  # @return [Array<Hash>] the ten entities changed last, newest first:
  #   `{ id:, name:, entity_type:, updated_at: (ISO 8601 String) }`
  def recently_updated
    MemoryEntity
      .order(updated_at: :desc)
      .limit(LIST_SIZE)
      .pluck(:id, :name, :entity_type, :updated_at)
      .map { |id, name, type, at| { id: id, name: name, entity_type: type, updated_at: at.iso8601 } }
  end

  # @return [Hash{String => Hash}] per report type (MaintenanceReport::REPORT_TYPES order) that has a
  #   report, the newest one's `{ created_at: (ISO 8601 String), count: Integer, nil }`
  def latest_maintenance
    MaintenanceReport::REPORT_TYPES.each_with_object({}) do |type, hash|
      report = MaintenanceReport.by_type(type).recent.first
      next unless report

      hash[type] = { created_at: report.created_at.iso8601, count: report.data["count"] }
    end
  end

  private

  # @return [Array<Array(Integer, Integer)>] `[entity_id, relation_count]`, most relations first; an
  #   entity counts every relation it is an end of (a self-relation twice)
  def ranked_degrees
    @ranked_degrees ||= begin
      from_counts = MemoryRelation.group(:from_entity_id).count
      to_counts = MemoryRelation.group(:to_entity_id).count
      from_counts.merge(to_counts) { |_id, a, b| a + b }.sort_by { |_id, count| -count }
    end
  end

  def entity_rows(pairs)
    pairs.filter_map do |entity_id, count|
      entity = MemoryEntity.find_by(id: entity_id)
      next unless entity

      { id: entity.id, name: entity.name, entity_type: entity.entity_type, relation_count: count }
    end
  end
end
