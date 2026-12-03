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
        render json: {
          totals: {
            entities: MemoryEntity.count,
            observations: MemoryObservation.count,
            relations: MemoryRelation.count,
            ended_relations: MemoryRelation.ended.count,
            audit_logs: AuditLog.count
          },
          entity_type_distribution: MemoryEntity.group(:entity_type).order("count_all DESC").count,
          orphan_count: MemoryEntity
            .left_joins(:memory_observations)
            .where(memory_observations: { id: nil })
            .where.not(id: MemoryRelation.select(:from_entity_id))
            .where.not(id: MemoryRelation.select(:to_entity_id))
            .count,
          most_connected: most_connected_entities,
          god_nodes: god_nodes,
          god_node_count: god_node_count,
          recently_updated: MemoryEntity.order(updated_at: :desc).limit(10).pluck(:id, :name, :entity_type, :updated_at)
            .map { |id, name, type, at| { id: id, name: name, entity_type: type, updated_at: at.iso8601 } }
        }
      end

      private

      def most_connected_entities
        ranked_degree_pairs.first(10).filter_map do |entity_id, count|
          entity_payload_for_degree(entity_id, count)
        end
      end

      def god_nodes
        ranked_degree_pairs.select { |_id, count| count > GetGraphStatsTool::GOD_NODE_DEGREE_THRESHOLD }
                          .first(10)
                          .filter_map { |entity_id, count| entity_payload_for_degree(entity_id, count) }
      end

      def god_node_count
        ranked_degree_pairs.count { |_id, count| count > GetGraphStatsTool::GOD_NODE_DEGREE_THRESHOLD }
      end

      def ranked_degree_pairs
        @ranked_degree_pairs ||= begin
          from_counts = MemoryRelation.group(:from_entity_id).count
          to_counts = MemoryRelation.group(:to_entity_id).count
          from_counts.merge(to_counts) { |_id, a, b| a + b }.sort_by { |_id, count| -count }
        end
      end

      def entity_payload_for_degree(entity_id, count)
        entity = MemoryEntity.find_by(id: entity_id)
        return unless entity

        { id: entity.id, name: entity.name, entity_type: entity.entity_type, relation_count: count }
      end
    end
  end
end
