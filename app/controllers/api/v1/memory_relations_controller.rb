# frozen_string_literal: true

module Api
  module V1
    # Relations over REST. Since R2-3 (relation lifecycle plan, items 4-5): every row, active or ended
    # (an ended one carries status, ended_at and ended_reason; a dated one its valid_from / valid_until),
    # a `status` filter on the list, the dates on create and update, a create of an ended triple
    # reactivates it, and a PATCH of `status` goes through RelationLifecycle.
    class MemoryRelationsController < BaseController
      before_action :set_relation, only: [ :destroy, :show, :update ]

      STATUS_ERROR = "status must be one of: #{MemoryRelation::STATUSES.join(', ')}".freeze
      # Ending reads valid_until strictly, as graph_delete's end_relation and Explore's End… do; the
      # other dates are read as on create (a value that isn't a date is stored as no date).
      VALID_UNTIL_ERROR = "valid_until must be an ISO 8601 date or date-time".freeze

      # GET /api/v1/memory_relations(?status=active|ended)
      def index
        return render_error(STATUS_ERROR) if params[:status].present? && !MemoryRelation::STATUSES.include?(params[:status])

        @memory_relations = MemoryRelation.all
        @memory_relations = @memory_relations.where(status: params[:status]) if params[:status].present?
        @memory_relations = @memory_relations.where(from_entity_id: params[:from_entity_id]) if params[:from_entity_id].present?
        @memory_relations = @memory_relations.where(to_entity_id: params[:to_entity_id]) if params[:to_entity_id].present?
        if params[:relation_type].present?
          @memory_relations = @memory_relations.where(
            relation_type: MemoryRelation.canonical_relation_type(params[:relation_type])
          )
        end

        render json: @memory_relations
      end

      # POST /api/v1/memory_relations
      def create
        canonical_type = MemoryRelation.canonical_relation_type(relation_params[:relation_type])
        from_entity = MemoryEntity.find_by(id: relation_params[:from_entity_id])
        to_entity = MemoryEntity.find_by(id: relation_params[:to_entity_id])

        existing = MemoryRelation.find_by(
          from_entity_id: relation_params[:from_entity_id],
          to_entity_id: relation_params[:to_entity_id],
          relation_type: canonical_type
        )
        # An existing triple answers 200 as it is; an ended one is reactivated first (answer 2).
        if existing
          reactivated = existing.ended?
          RelationLifecycle.reactivate!(existing, valid_from: relation_params[:valid_from].presence,
                                                  valid_until: relation_params[:valid_until].presence)
          return render json: reactivated ? existing.as_json.merge("reactivated" => true) : existing, status: :ok
        end

        @memory_relation = MemoryRelation.new(
          from_entity: from_entity,
          to_entity: to_entity,
          relation_type: canonical_type,
          weight: relation_params[:weight],
          confidence: relation_params[:confidence],
          properties: relation_params[:properties] || {},
          valid_from: relation_params[:valid_from],
          valid_until: relation_params[:valid_until]
        )

        # A part_of moves membership: the lock before the transaction, the validating create (one
        # parent, no cycle) and the child's sync in it, so a name collision rolls the edge back.
        part_of = canonical_type == "part_of"
        saved = with_membership_lock_if(part_of) do
          ActiveRecord::Base.transaction do
            next false unless @memory_relation.save

            ProjectMembership.sync!(@memory_relation.from_entity) if part_of
            true
          end
        end
        saved ? render(json: @memory_relation, status: :created) : render_validation_errors(@memory_relation)
      rescue ActiveRecord::RecordInvalid => e
        render_validation_errors(e.record)
      rescue ProjectMembership::Collision, ProjectMembership::LockTimeout => e
        render_membership_error(e)
      end

      # GET /api/v1/memory_relations/:id
      def show
        render json: @memory_relation
      end

      # PATCH/PUT /api/v1/memory_relations/:id
      # `status` ("ended" with `ended_reason`, or "active") goes through RelationLifecycle, with the
      # other fields in the same save; `valid_from` / `valid_until` are editable on any row.
      def update
        lifecycle = update_relation_params.to_h.slice("status", "ended_reason")
        refusal = lifecycle_refusal(lifecycle)
        return render_error(refusal) if refusal
        return change_status(lifecycle) if lifecycle["status"].present? && lifecycle["status"] != @memory_relation.status

        if update_relation_params[:relation_type].present?
          canonical_type = MemoryRelation.canonical_relation_type(update_relation_params[:relation_type])
          existing = MemoryRelation.find_by(
            from_entity_id: @memory_relation.from_entity_id,
            to_entity_id: @memory_relation.to_entity_id,
            relation_type: canonical_type
          )
          if existing && existing.id != @memory_relation.id
            return render_error(
              "Relation already exists for this from/to pair and type",
              details: { existing_relation_id: existing.id }
            )
          end
        end

        attributes = update_relation_params.to_h.except("status", "ended_reason")
        attributes["relation_type"] = canonical_type if canonical_type

        # A type change into or out of part_of moves membership (RelationMembershipWrite).
        RelationMembershipWrite.update!(@memory_relation, attributes)
        render json: @memory_relation
      rescue ActiveRecord::RecordInvalid => e
        render_validation_errors(e.record)
      rescue ProjectMembership::Collision, ProjectMembership::LockTimeout, RelationSemantics::ValidationError => e
        render_membership_error(e)
      end

      # DELETE /api/v1/memory_relations/:id
      # Deleting a part_of edge syncs the former child's membership in the same transaction, under
      # the lock (RelationMembershipWrite): a name collision in the scope it moves to, or a busy
      # lock, answers 422 with nothing deleted.
      def destroy
        RelationMembershipWrite.destroy!(@memory_relation, reason: params[:reason])
        head :no_content
      rescue ProjectMembership::Collision, ProjectMembership::LockTimeout => e
        render_membership_error(e)
      end

      private

      # @return [String, nil] why the lifecycle part of a PATCH is refused
      def lifecycle_refusal(lifecycle)
        status = lifecycle["status"].presence
        return STATUS_ERROR if status && !MemoryRelation::STATUSES.include?(status)
        return "ended_reason is set only when ending a relation (status: ended)" if lifecycle.key?("ended_reason") && status != MemoryRelation::ENDED_STATUS
        return "relation_type can't change with status: send them in two requests" if status && update_relation_params[:relation_type].present?
        if status == MemoryRelation::ENDED_STATUS && @memory_relation.ended? && lifecycle.key?("ended_reason")
          return "relation ##{@memory_relation.id} is already ended: nothing was written (reactivate it to end it again)"
        end

        nil
      end

      # Ends or reactivates the relation with the other fields of the PATCH (no relation_type, so no
      # membership change: an ended relation is never part_of).
      def change_status(lifecycle)
        attributes = update_relation_params.to_h.except("status", "ended_reason", "relation_type")
        dates = attributes.extract!("valid_from", "valid_until")
        @memory_relation.assign_attributes(attributes)
        if lifecycle["status"] == MemoryRelation::ENDED_STATUS
          @memory_relation.valid_from = dates["valid_from"] if dates.key?("valid_from")
          valid_until = ActiveModel::Type::DateTime.new.cast(dates["valid_until"].presence)
          return render_error(VALID_UNTIL_ERROR) if dates["valid_until"].present? && valid_until.nil?

          RelationLifecycle.end!(@memory_relation, reason: lifecycle["ended_reason"], valid_until: valid_until)
        else
          RelationLifecycle.reactivate!(@memory_relation, valid_from: dates["valid_from"].presence, valid_until: dates["valid_until"].presence)
        end
        render json: @memory_relation
      rescue RelationLifecycle::Refused => e
        render_error(e.message)
      rescue ActiveRecord::RecordInvalid => e
        render_validation_errors(e.record)
      end

      def set_relation
        @memory_relation = MemoryRelation.find(params[:id])
      end

      # A refusal from the membership rules, as a validation failure (422, the error this API documents).
      def render_membership_error(error)
        message = error.is_a?(ProjectMembership::LockTimeout) ? "#{error.message}; retry shortly" : error.message
        render_error("Validation failed", details: { base: [ message ] })
      end

      def relation_params
        params.require(:memory_relation).permit(
          :from_entity_id,
          :to_entity_id,
          :relation_type,
          :weight,
          :confidence,
          :valid_from,
          :valid_until,
          properties: {}
        )
      end

      def update_relation_params
        params.require(:memory_relation).permit(
          :relation_type,
          :weight,
          :confidence,
          :valid_from,
          :valid_until,
          :status,
          :ended_reason,
          properties: {}
        )
      end
    end
  end
end
