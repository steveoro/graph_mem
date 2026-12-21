# frozen_string_literal: true

module Explore
  # The entity panel's topic labels (Dream State R4-1b, plan item 5): add a label to the entity or to one of its
  # facts, remove an own label from either (each an `explore.topic_label` change set, undoable), and Relabel, which
  # has the next pass ask again for the entity and its facts. Operator only, as every Explore edit (ExploreEdits::Labels).
  class TopicLabelsController < BaseController
    # POST /explore/entities/:entity_id/topic_labels | /explore/observations/:observation_id/topic_labels (name)
    def create
      target = find_target
      respond_with_explore(edits.add_topic_label(target, params[:name]), entity: panel_entity(target))
    end

    # DELETE /explore/entities/:entity_id/topic_labels/:id | /explore/observations/:observation_id/topic_labels/:id
    # (:id is the label as the panel shows it)
    def destroy
      target = find_target
      respond_with_explore(edits.remove_topic_label(target, params[:id]), entity: panel_entity(target))
    end

    # POST /explore/entities/:id/relabel
    def relabel
      entity = find_entity(params[:id])
      respond_with_explore(edits.relabel(entity), entity: entity)
    end

    private

    # @return [MemoryEntity, MemoryObservation] raises RecordNotFound (404) for anything but a known id
    def find_target
      return find_entity(params[:entity_id]) if params[:entity_id]

      id = EntityIdList.id(params[:observation_id].to_s)
      raise ActiveRecord::RecordNotFound, "Observation not found" unless id

      MemoryObservation.find(id)
    end

    def panel_entity(target) = target.is_a?(MemoryEntity) ? target : target.memory_entity
  end
end
