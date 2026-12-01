# frozen_string_literal: true

require_dependency "memory_entity"

module Api
  module V1
    class MemoryEntitiesController < BaseController
      include GuestSearchThrottle

      SEARCH_FLAGS = %i[search_in_name search_in_type search_in_aliases search_in_observations].freeze

      before_action :set_entity, only: [ :show, :update, :destroy, :merge ]
      throttle_guest_search :search, :show

      # GET /api/v1/memory_entities
      def index
        page = [ params.fetch(:page, 1).to_i, 1 ].max
        per_page = params.fetch(:per_page, 20).to_i.clamp(1, 100)

        entities = ::MemoryEntity.order(:id)
        total = entities.count
        paginated = entities.offset((page - 1) * per_page).limit(per_page)

        render json: {
          entities: paginated.as_json(only: [ :id, :name, :entity_type, :aliases, :description, :memory_observations_count, :created_at, :updated_at ]),
          pagination: { total_entities: total, per_page: per_page, current_page: page, total_pages: [ (total.to_f / per_page).ceil, 1 ].max }
        }
      end

      # GET /api/v1/memory_entities/:id
      def show
        observations = @memory_entity.active_memory_observations
        observation_limit = params[:observation_limit].presence&.to_i
        if params[:query].present?
          observations = ObservationRankingService.rank(
            observations,
            query: params[:query],
            limit: observation_limit
          )
        elsif params[:include_ranked] == "true"
          observations = ObservationRankingService.rank(observations, mode: "trust", limit: observation_limit)
        elsif observation_limit.present?
          observations = ObservationRankingService.rank(observations, mode: "trust", limit: observation_limit)
        end

        render json: {
          id: @memory_entity.id,
          name: @memory_entity.name,
          entity_type: @memory_entity.entity_type,
          aliases: @memory_entity.aliases,
          description: @memory_entity.description,
          memory_observations_count: @memory_entity.memory_observations_count,
          observations_truncated: observation_limit.present? && observations.size < @memory_entity.active_memory_observations.size,
          created_at: @memory_entity.created_at.iso8601,
          updated_at: @memory_entity.updated_at.iso8601,
          observations: observations.map { |observation|
            MemoryObservationSerializer.call(
              observation,
              id_key: :id,
              include_entity_id: true
            )
          },
          relations_from: @memory_entity.relations_from.map { |r|
            {
              relation_id: r.id,
              to_entity_id: r.to_entity_id,
              to_entity_name: r.to_entity&.name,
              relation_type: r.relation_type,
              weight: r.weight,
              confidence: r.confidence,
              properties: r.properties,
              **GraphTraversalSerializer.lifecycle_fields(r)
            }
          },
          relations_to: @memory_entity.relations_to.map { |r|
            {
              relation_id: r.id,
              from_entity_id: r.from_entity_id,
              from_entity_name: r.from_entity&.name,
              relation_type: r.relation_type,
              weight: r.weight,
              confidence: r.confidence,
              properties: r.properties,
              **GraphTraversalSerializer.lifecycle_fields(r)
            }
          }
        }
      end

      # POST /api/v1/memory_entities
      def create
        @memory_entity = ::MemoryEntity.new(entity_params)

        if @memory_entity.save
          render json: @memory_entity, status: :created, location: api_v1_memory_entity_url(@memory_entity)
        else
          render_validation_errors(@memory_entity)
        end
      end

      # GET /api/v1/memory_entities/search
      def search
        query = params[:q]
        if query.present?
          context_scope = GraphMemContext.scoped_entity_scope
          payload = EntityRetrievalService.search(
            query,
            limit: params.fetch(:limit, 50).to_i.clamp(1, 100),
            semantic: params[:semantic] != "false",
            context_entity_ids: context_scope&.entity_ids,
            scope_entity_ids: context_scope&.entity_ids,
            context_scope: context_scope,
            temporal_window: temporal_window_from_params,
            # Applied inside every channel; it intersects the context hard-filter above.
            filter: search_filter_from_params
          )
          results = payload[:results].map(&:to_h)
          max_tokens = TokenBudget.validate_max_tokens!(params[:max_tokens]) if params.key?(:max_tokens)
          if max_tokens.present?
            envelope = { results: [], retrieval: payload[:retrieval] }
            fit = TokenBudget.fit_with_envelope(results, envelope: envelope, max_tokens: max_tokens)
            results = fit.items
            payload[:retrieval][:result_count] = results.size
            payload[:retrieval][:token_budget] = TokenBudget.diagnostics(
              max_tokens: max_tokens,
              estimated_tokens: fit.estimated_tokens,
              truncated: fit.truncated,
              envelope_tokens: fit.envelope_tokens
            )
          end
          if params[:include_retrieval].to_s == "true" || payload[:retrieval][:temporal].present? || payload[:retrieval][:token_budget].present?
            render json: { results: results, retrieval: payload[:retrieval] }
          else
            render json: results
          end
        else
          render json: []
        end
      rescue ArgumentError, GraphMem::InvalidArgumentsError => e
        render_error(e.message)
      end

      # PATCH/PUT /api/v1/memory_entities/:id
      def update
        if request.put?
          missing = []
          missing << "name" unless params.dig(:memory_entity, :name).present?
          missing << "entity_type" unless params.dig(:memory_entity, :entity_type).present?
          if missing.any?
            return render_error("PUT requires all fields: #{missing.join(', ')}")
          end
        end

        if @memory_entity.update(entity_params)
          render json: @memory_entity
        else
          render_validation_errors(@memory_entity)
        end
      end

      # DELETE /api/v1/memory_entities/:id
      # Its part_of children move under its parent (global when it has none). 422, with nothing
      # deleted, when a child's name is taken in the scope it moves to, when the membership lock is
      # busy, or when the entity can't be deleted (a Project root that still has members).
      def destroy
        RelationMembershipWrite.destroy_entity!(@memory_entity, reason: params[:reason])
        head :no_content
      rescue ProjectMembership::Collision, ProjectMembership::LockTimeout => e
        message = e.is_a?(ProjectMembership::LockTimeout) ? "#{e.message}; retry shortly" : e.message
        render_error("Validation failed", details: { base: [ message ] })
      rescue ActiveRecord::RecordNotDestroyed, ActiveRecord::RecordInvalid => e
        render_error("Validation failed", details: { base: [ e.record.errors.full_messages.to_sentence.presence || e.message ] })
      end

      # POST /api/v1/memory_entities/:id/merge_into/:target_id
      def merge
        source_entity = @memory_entity
        target_entity = ::MemoryEntity.find(params[:target_id])

        result = NodeOperationsStrategy.new.merge_into(source_entity.id, target_entity.id)
        if result[:success]
          head :no_content
        else
          render_error(result[:error])
        end
      rescue ActiveRecord::RecordNotFound
        render_error("Target MemoryEntity not found when attempting to merge.", status: :not_found)
      rescue ProjectMembership::Collision, ProjectMembership::LockTimeout => e
        # A re-pointed child, or a target taking the source's parent, collides in its new scope;
        # nothing is merged.
        render_error(e.is_a?(ProjectMembership::LockTimeout) ? "#{e.message}; retry shortly" : e.message)
      end

      private

      def temporal_window_from_params
        TemporalWindow.from_params(
          occurred_after: params[:occurred_after],
          occurred_before: params[:occurred_before],
          as_of: params[:as_of]
        )
      end

      # The search tool's filters: project_id, entity_types (entity_types[]= or comma-separated),
      # search_in_*=false. nil when nothing is narrowed, so the default path is unchanged.
      def search_filter_from_params
        types = params[:entity_types]
        types = types.split(",") if types.is_a?(String)
        filter = SearchFilter.build(
          project_id: params[:project_id].presence,
          entity_types: types.is_a?(Array) ? types.map(&:to_s) : types,
          **SEARCH_FLAGS.index_with { |flag| params[flag].to_s != "false" }
        )
        filter unless filter.default?
      end

      def set_entity
        @memory_entity = ::MemoryEntity.includes(:active_memory_observations, :relations_from, :relations_to).find(params[:id])
      end

      def entity_params
        params.require(:memory_entity).permit(:name, :entity_type, :aliases, :description)
      end
    end
  end
end
