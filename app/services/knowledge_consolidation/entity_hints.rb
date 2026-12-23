# frozen_string_literal: true

module KnowledgeConsolidation
  # What the entity prompt shows beside an entity (docs/plans/done/knowledge-consolidation-plan.md item 3): its
  # `part_of` parent's name and, as a hint, up to HINT_NEIGHBOURS entities of the same project an active edge
  # other than `part_of` joins to it, each with the edge's type, its direction and the labels it has so far.
  # A hint only: the LLM decides, and nothing is inherited. Neighbours of another project are left out, so the
  # batch's scope stays its project.
  #
  #   hints = EntityHints.new(entities_by_id, match)
  #   hints.neighbours(widget.id) # => [{ name: "SynthController", relation: "governs", direction: "in", labels: ["implementation"] }]
  class EntityHints
    # @param entities [Hash{Integer => MemoryEntity}] the project's root and members
    # @param match [TopicLabelMatch] how the project reads labels
    def initialize(entities, match)
      @entities = entities
      @match = match
    end

    # @param entity_id [Integer]
    # @return [String, nil] the name of its first active part_of parent inside the project
    def parent_name(entity_id)
      parent = parents[entity_id]
      parent && @entities[parent]&.name
    end

    # @param entity_id [Integer]
    # @return [Array<Hash>] at most HINT_NEIGHBOURS, by edge id: `name`, `relation`, `direction`, `labels`
    def neighbours(entity_id)
      edges.fetch(entity_id, []).first(HINT_NEIGHBOURS).map do |other, type, direction|
        { name: @entities[other].name.to_s, relation: type, direction: direction, labels: labels.fetch(other, []) }
      end
    end

    private

    def parents
      @parents ||= MemoryRelation.active.where(relation_type: "part_of", from_entity_id: @entities.keys, to_entity_id: @entities.keys)
                                 .order(:id).pluck(:from_entity_id, :to_entity_id)
                                 .each_with_object({}) { |(child, parent), found| found[child] ||= parent }
    end

    def edges
      @edges ||= MemoryRelation.active.where.not(relation_type: "part_of").where(from_entity_id: @entities.keys, to_entity_id: @entities.keys)
                               .order(:id).pluck(:from_entity_id, :to_entity_id, :relation_type)
                               .each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(from, to, type), found|
        next if from == to

        found[from] << [ to, type, "out" ] unless found[from].any? { |other, *| other == to }
        found[to] << [ from, type, "in" ] unless found[to].any? { |other, *| other == from }
      end
    end

    # The labels each entity of the project carries itself, as the project reads them.
    def labels
      @labels ||= TopicAssignment.where(memory_entity_id: @entities.keys).includes(:topic_label).order(:id)
                                 .each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |assignment, found|
        label = @match.read(assignment.topic_label)
        found[assignment.memory_entity_id] |= [ label.label ] if label && @match.listable?(label, own: true)
      end
    end
  end
end
