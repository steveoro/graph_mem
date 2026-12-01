# frozen_string_literal: true

class GetGraphStatsTool < ApplicationTool
  GOD_NODE_DEGREE_THRESHOLD = 100

  def self.tool_name
    "get_graph_stats"
  end

  mcp_metadata(
    profiles: %i[maintenance],
    read_only_hint: true,
    destructive_hint: false,
    idempotent_hint: true,
    open_world_hint: false
  )

  title "Get Graph Stats"

  description "Return live knowledge-graph health metrics (totals, entity_type_distribution, orphan_count, " \
    "most_connected, god_nodes, recent updates). Takes no arguments. " \
    "Do not use for stored report documents; use `get_maintenance_reports` instead. " \
    "Do not use to page actual entities; use `search` instead. " \
    "Do not use for a topic summary; use `summarize` instead. " \
    "Do not use for compaction job status; use `dream_state_status` instead. " \
    "Software version is included in every successful response."

  def call
    {
      totals: totals,
      entity_type_distribution: entity_type_distribution,
      orphan_count: orphan_count,
      most_connected: most_connected,
      god_nodes: god_nodes,
      god_node_count: god_node_count,
      recently_updated: recently_updated,
      latest_maintenance: latest_maintenance
    }
  rescue *ToolError::TIMEOUT_CLASSES
    raise
  rescue StandardError => e
    logger.error "GetGraphStatsTool unexpected error: #{e.class}: #{e.message}"
    raise McpGraphMemErrors::InternalServerError, "An unexpected error occurred."
  end

  private

  def totals
    {
      entities: MemoryEntity.count,
      observations: MemoryObservation.count,
      relations: MemoryRelation.count,
      ended_relations: MemoryRelation.ended.count,
      audit_logs: AuditLog.count
    }
  end

  def entity_type_distribution
    MemoryEntity.group(:entity_type).order("count_all DESC").count
  end

  def orphan_count
    MemoryEntity
      .left_joins(:memory_observations)
      .where(memory_observations: { id: nil })
      .where.not(id: MemoryRelation.select(:from_entity_id))
      .where.not(id: MemoryRelation.select(:to_entity_id))
      .count
  end

  def most_connected
    ranked_degrees.first(10).filter_map do |entity_id, count|
      entity = MemoryEntity.find_by(id: entity_id)
      next unless entity
      { id: entity.id, name: entity.name, entity_type: entity.entity_type, relation_count: count }
    end
  end

  def god_nodes
    ranked_degrees.select { |_id, count| count > GOD_NODE_DEGREE_THRESHOLD }.first(10).filter_map do |entity_id, count|
      entity = MemoryEntity.find_by(id: entity_id)
      next unless entity
      { id: entity.id, name: entity.name, entity_type: entity.entity_type, relation_count: count }
    end
  end

  def god_node_count
    ranked_degrees.count { |_id, count| count > GOD_NODE_DEGREE_THRESHOLD }
  end

  def ranked_degrees
    @ranked_degrees ||= begin
      from_counts = MemoryRelation.group(:from_entity_id).count
      to_counts = MemoryRelation.group(:to_entity_id).count
      from_counts.merge(to_counts) { |_id, a, b| a + b }.sort_by { |_id, count| -count }
    end
  end

  def recently_updated
    MemoryEntity
      .order(updated_at: :desc)
      .limit(10)
      .pluck(:id, :name, :entity_type, :updated_at)
      .map { |id, name, type, at| { id: id, name: name, entity_type: type, updated_at: at.iso8601 } }
  end

  def latest_maintenance
    MaintenanceReport::REPORT_TYPES.each_with_object({}) do |type, hash|
      report = MaintenanceReport.by_type(type).recent.first
      next unless report
      hash[type] = {
        created_at: report.created_at.iso8601,
        count: report.data["count"]
      }
    end
  end
end
