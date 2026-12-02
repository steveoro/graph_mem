# frozen_string_literal: true

module Api
  module V1
    class MaintenanceController < BaseController
      # GET /api/v1/maintenance/suggest_merges
      def suggest_merges
        threshold = (params[:threshold] || 0.3).to_f
        limit = (params[:limit] || 20).to_i
        entity_type = params[:entity_type]

        scope = MemoryEntity.with_embedding
        scope = scope.where(entity_type: entity_type) if entity_type.present?

        entities = scope.to_a
        suggestions = []

        entities.each do |entity|
          break if suggestions.length >= limit

          next if entity.embedded_at.blank?

          candidates = MemoryEntity
            .where.not(id: entity.id)
            .with_embedding
            .where("id > ?", entity.id)
            .select("memory_entities.*, VEC_DISTANCE_COSINE(embedding, (SELECT embedding FROM memory_entities WHERE id = #{entity.id})) AS vec_distance")
            .having("vec_distance < ?", threshold)
            .order(Arel.sql("vec_distance ASC"))
            .limit(3)

          candidates.each do |candidate|
            proposal = {
              entity_a: { entity_id: entity.id, name: entity.name, entity_type: entity.entity_type },
              entity_b: { entity_id: candidate.id, name: candidate.name, entity_type: candidate.entity_type },
              cosine_distance: candidate[:vec_distance].to_f.round(4),
              recommendation: candidate[:vec_distance].to_f < 0.15 ? "high_confidence_merge" : "review_manually"
            }
            next if CompactionReviewService.suppressed?("entity_merge", proposal)

            suggestions << proposal
            break if suggestions.length >= limit
          end
        end

        render json: { suggestions: suggestions, total: suggestions.length, threshold_used: threshold }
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
