# frozen_string_literal: true

class ProjectScanValidator
  # Which entities a validation pass covers, and which of their facts and edges (private methods of
  # ProjectScanValidator; they read its instance variables).
  #
  # - The project's part_of subtree (ProjectSubtree), less the entities this scan created and the
  #   root: every fact of theirs is checked, as before.
  # - Dream State R1b: the global entities of a dependency-like type the project depends_on
  #   (ProjectScanner::GlobalDependencies.entity_ids). Such a node is shared, so only the facts this
  #   project's scans wrote onto it (source `project_scan:<scan id>:dependency:<project id>`) are
  #   checked, and its relations are not: another project's facts and edges, and the manual ones,
  #   are never moved, obsoleted or queued by this project's validation.
  # - Dream State R3-1: an entity of a knowledge type (DiscoveryKnowledgeTypes, the
  #   `discovery_knowledge_types` setting) keeps its manual facts and its edges: the files are the
  #   truth for code, not for a task's history. The facts an earlier scan wrote on it are checked
  #   as before. No edge into a knowledge entity is questioned either (only a usage edge ever is),
  #   nor one dream state's relation discovery wrote. A blank setting checks every entity.
  module Scope
    # `properties.source` of the edges dream state's relation discovery writes (Dream State R3).
    RELATION_DISCOVERY_SOURCE = "relation_discovery"

    private

    def compute_entity_ids!
      ids = ProjectSubtree.resolve(@project_entity.id).entity_ids - @created_entity_ids.to_a - [ @project_entity.id ]
      @pending_entity_ids = (ids + dependency_entity_ids).uniq
      @processed_entity_ids = []
    end

    # @return [Array<Integer>] the project's global dependencies (read once per validator)
    def dependency_entity_ids
      @dependency_entity_ids ||= ProjectScanner::GlobalDependencies.entity_ids(@project_entity)
    end

    # @return [Boolean] a global dependency of the project (not a member of its subtree)
    def global_dependency?(entity)
      entity.project_id.nil? && dependency_entity_ids.include?(entity.id)
    end

    # @return [Boolean] this validation may judge the observation
    def covered_observation?(entity, observation)
      return false if knowledge_entity?(entity) && !from_project_scan_source?(observation.source)

      !global_dependency?(entity) || ProjectScanner::GlobalDependencies.fact_source?(observation.source, @project_entity.id)
    end

    # @return [Boolean] this validation may judge the entity's outgoing edges
    def covered_relations?(entity)
      !global_dependency?(entity) && !knowledge_entity?(entity)
    end

    # @param relation [MemoryRelation] an outgoing edge of a covered entity
    # @return [Boolean] this validation may judge the edge: not this scan's, the code map's or
    #   relation discovery's, and not into a knowledge entity
    def covered_relation?(relation)
      properties = relation.properties.to_h
      source = properties["source"]
      return false if from_current_scan?(source) || properties["scan_id"] == @scan_id
      return false if [ RailsCodeMap::SOURCE, RELATION_DISCOVERY_SOURCE ].include?(source)

      !knowledge_entity?(relation.to_entity)
    end

    # @return [Boolean] an entity of a knowledge type (the setting, read once per validator)
    def knowledge_entity?(entity)
      @knowledge_types ||= DiscoveryKnowledgeTypes.current
      @knowledge_types.entity?(entity)
    end
  end
end
