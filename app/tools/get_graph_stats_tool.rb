# frozen_string_literal: true

class GetGraphStatsTool < ApplicationTool
  # Kept for its readers; the number lives in GraphStats.
  GOD_NODE_DEGREE_THRESHOLD = GraphStats::GOD_NODE_DEGREE_THRESHOLD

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
    stats = GraphStats.new
    {
      totals: stats.totals,
      entity_type_distribution: stats.entity_type_distribution,
      orphan_count: stats.orphan_count,
      most_connected: stats.most_connected,
      god_nodes: stats.god_nodes,
      god_node_count: stats.god_node_count,
      recently_updated: stats.recently_updated,
      latest_maintenance: stats.latest_maintenance
    }
  rescue *ToolError::TIMEOUT_CLASSES
    raise
  rescue StandardError => e
    logger.error "GetGraphStatsTool unexpected error: #{e.class}: #{e.message}"
    raise McpGraphMemErrors::InternalServerError, "An unexpected error occurred."
  end
end
