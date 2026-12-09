# frozen_string_literal: true

module System
  # System › Graph stats: the numbers `get_graph_stats` reports (totals, entity types, orphans, most
  # connected, god nodes, recently updated, latest maintenance reports), each entity linked to Explore,
  # plus relation types, the graph by project and the fact status mix. All of it is read from one
  # GraphStats, once per request.
  class StatsController < BaseController
    self.nav_section = :stats

    # GET /system/stats
    def show
      stats = GraphStats.new
      @totals = stats.totals
      @orphan_count = stats.orphan_count
      @god_node_count = stats.god_node_count
      @fact_status_mix = stats.fact_status_mix
      @projects = stats.per_project
      @entity_types = stats.entity_type_distribution
      @relation_types = stats.relation_type_counts
      @most_connected = stats.most_connected
      @god_nodes = stats.god_nodes
      @recently_updated = stats.recently_updated
      @latest_maintenance = stats.latest_maintenance
    end
  end
end
