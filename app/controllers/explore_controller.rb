# frozen_string_literal: true

# Explore (UI-4b): the graph canvas, its toolbar and the entity panel, for the operator and the
# guest. The page only carries the starting view; explore_controller.js reads the graph from
# GET /api/v1/graph_data. Every parameter is checked as an id (or 1/2 for depth) and an invalid
# one is ignored, so a bad link opens the root view instead of an error.
#
#   GET /explore?project_id=7 | ?entity_id=42&depth=2 | ?ids=1,2,3 | ?scope=full, each with &ended=1 to
#   draw ended relations too (R2-3)
#   GET /explore?observation_id=41 (1.100.2, GraphLinksHelper#fact_graph_link): the fact's entity's
#   neighbourhood, its panel open at the fact; with an entity_id, only a fact of that entity
#   GET /explore?...&topic=12[&topic_mode=filter] (R4-1b): the Topic select's label (an id), highlighted or filtered
class ExploreController < ApplicationController
  allow_guest :show

  SCOPES = %w[root full project entity search].freeze

  def show
    @explore = start_view
    @project_options = GraphSearch::Page.project_options
    @type_options = GraphSearch::Page.type_options
    @relation_type_options = (RelationVocabulary.types + MemoryRelation.distinct.order(:relation_type).limit(50).pluck(:relation_type)).uniq
    @topic_options = topic_options
  end

  private

  # @return [Hash{String => Array<TopicLabel>}] the labels in use (some assignment carries them, read as their
  #   canonical label; an ignored one left out), by group, by form
  def topic_options
    match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
    labels = TopicAssignment.distinct.pluck(:topic_label_id).filter_map { |id| (row = match.label(id)) && match.read(row) }
    labels.uniq.sort_by { |label| label.label.downcase }.group_by(&:label_group)
  end

  # @return [Hash] scope, entity_id, project_id, ids (a comma-separated string), depth, include_ended,
  #   observation_id (the fact the panel opens at, in the entity scope only), topic (a label id) and topic_mode
  def start_view
    depth = params[:depth].to_s == "2" ? 2 : 1
    ids = EntityIdList.parse(params[:ids])
    project_id = EntityIdList.id(params[:project_id])
    fact = EntityIdList.id(params[:observation_id]).then { |id| id && MemoryObservation.find_by(id: id) }
    entity_id = EntityIdList.id(params[:entity_id]) || fact&.memory_entity_id
    scope = if ids then "search"
    elsif project_id then "project"
    elsif entity_id then "entity"
    elsif params[:scope] == "full" then "full"
    else "root"
    end
    { scope: scope, entity_id: (entity_id if scope == "entity"), project_id: (project_id if scope == "project"),
      ids: (ids&.join(",") if scope == "search"), depth: depth, include_ended: params[:ended].to_s == "1",
      observation_id: (fact.id if scope == "entity" && fact&.memory_entity_id == entity_id),
      topic: EntityIdList.id(params[:topic]), topic_mode: params[:topic_mode] == "filter" ? "filter" : "highlight" }
  end
end
