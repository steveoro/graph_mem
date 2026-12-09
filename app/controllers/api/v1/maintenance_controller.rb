# frozen_string_literal: true

module Api
  module V1
    class MaintenanceController < BaseController
      # GET /api/v1/maintenance/suggest_merges
      #
      # SuggestMergesScan, as the MCP tool runs it: same-type pairs (since 1.98.0; it paired across types
      # before), exact unless suggest_merges_mode is "ann", under suggest_merges_time_budget_seconds. When
      # the budget stops the scan, the answer adds stopped_by_budget: true, entities_checked and
      # entities_total; a scan that finished has none of the three.
      def suggest_merges
        threshold = (params[:threshold] || 0.3).to_f
        limit = (params[:limit] || 20).to_i
        scan = SuggestMergesScan.new(threshold: threshold, limit: limit, entity_type: params[:entity_type]).call

        body = { suggestions: scan.suggestions, total: scan.suggestions.length, threshold_used: threshold }
        body.merge!(stopped_by_budget: true, entities_checked: scan.checked, entities_total: scan.total) if scan.stopped
        render json: body
      end

      # GET /api/v1/maintenance/stats
      def stats
        graph = GraphStats.new
        render json: {
          totals: graph.totals,
          entity_type_distribution: graph.entity_type_distribution,
          orphan_count: graph.orphan_count,
          most_connected: graph.most_connected,
          god_nodes: graph.god_nodes,
          god_node_count: graph.god_node_count,
          recently_updated: graph.recently_updated
        }
      end
    end
  end
end
