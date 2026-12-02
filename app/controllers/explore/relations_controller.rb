# frozen_string_literal: true

module Explore
  # Add relation (the drag menu's type picker, in the explore-dialog frame), Remove relation (the
  # panel and the edge menu, with turbo_confirm), and since R2-3 End… and Reactivate (the panel).
  class RelationsController < BaseController
    SUGGESTIONS = 3

    # GET /explore/relations/new?from_id=&to_id=
    def new
      @from = find_entity(params[:from_id])
      @to = find_entity(params[:to_id])
      @suggested = suggested_types(@from, @to)
      @types = @suggested + (GraphVocabulary::RELATION_TYPES - @suggested)
    end

    # POST /explore/relations (from_id, to_id, relation_type, optional valid_from / valid_until)
    def create
      from = find_entity(params[:from_id])
      to = find_entity(params[:to_id])
      result = edits.add_relation(from, to, params[:relation_type], valid_from: params[:valid_from], valid_until: params[:valid_until])
      respond_with_explore(result, entity: from)
    end

    # DELETE /explore/relations/:id
    def destroy
      relation = find_relation
      respond_with_explore(edits.remove_relation(relation), entity: relation.from_entity)
    end

    # POST /explore/relations/:id/end_relation (reason, optional valid_until; panel_id: the panel to show)
    def end_relation
      relation = find_relation
      result = edits.end_relation(relation, reason: params[:reason].to_s.strip, valid_until: params[:valid_until])
      respond_with_explore(result, entity: panel_entity(relation),
                                   panel_state: { form: "end_relation_#{relation.id}", values: params.permit(:reason, :valid_until).to_h })
    end

    # POST /explore/relations/:id/reactivate (panel_id: the panel to show)
    def reactivate
      relation = find_relation
      respond_with_explore(edits.reactivate_relation(relation), entity: panel_entity(relation))
    end

    private

    def find_relation
      id = EntityIdList.id(params[:id].to_s)
      raise ActiveRecord::RecordNotFound, "Relation not found" unless id

      MemoryRelation.find(id)
    end

    # The panel the button sat in: either end of the relation (its from entity otherwise).
    def panel_entity(relation)
      relation.to_entity_id.to_s == params[:panel_id].to_s ? relation.to_entity : relation.from_entity
    end

    # The types most used between these two entity types (part_of first under a project root).
    def suggested_types(from, to)
      counts = MemoryRelation.where(from_entity_id: MemoryEntity.where(entity_type: from.entity_type).select(:id),
                                    to_entity_id: MemoryEntity.where(entity_type: to.entity_type).select(:id))
                             .group(:relation_type).order(Arel.sql("COUNT(*) DESC"), :relation_type).limit(10).count.keys
      counts = [ "part_of" ] + counts if to.entity_type == NodeOperationsStrategy::PROJECT_ENTITY_TYPE
      (counts & GraphVocabulary::RELATION_TYPES).first(SUGGESTIONS)
    end
  end
end
