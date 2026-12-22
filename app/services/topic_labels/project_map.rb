# frozen_string_literal: true

module TopicLabels
  # A project's labels with how much of it each one covers (Dream State R4-3a,
  # docs/plans/knowledge-consolidation-plan.md item 5): `get_context`'s `topics`, and the counts of `search`'s label
  # lookup. A label's `facts` are the active facts that carry it, their own or their entity's (inherited ones
  # included), each once; its `entities`, those that carry it or hold such a fact, so what `search` finds with the
  # label and the project. One grouped query and Effective's walk; not cached.
  #
  #   map = TopicLabels::ProjectMap.new(root.id)
  #   map.counts[implementation] # => #<data Count facts=210, entities=40>
  #   map.top                    # => { aspects: [ { label: "implementation", facts: 210, entities: 40 }, … ], themes: [ … ] }
  class ProjectMap
    # The labels of each group #top lists.
    TOP = 10

    Count = Data.define(:facts, :entities)

    # @param root_id [Integer] a Project root's id
    # @param effective [TopicLabels::Effective]
    def initialize(root_id, effective: Effective.new)
      @effective = effective
      @ids = [ root_id, *MemoryEntity.where(project_id: root_id).pluck(:id) ]
    end

    # @return [Hash{TopicLabel => Count}] every label the project has, as read (canonical)
    def counts
      @counts ||= begin
        carried = @effective.entities(@ids).transform_values { |entries| entries.map(&:label) }
        totals = MemoryObservation.active.where(memory_entity_id: carried.reject { |_id, labels| labels.empty? }.keys).group(:memory_entity_id).count
        tally = Hash.new { |hash, label| hash[label] = [ 0, 0 ] }
        carried.each { |id, labels| labels.each { |label| add(tally[label], totals.fetch(id, 0)) } }
        own_facts.each { |(id, label_id), facts| (label = @effective.canonical(label_id)) && !carried[id].include?(label) && add(tally[label], facts) }
        tally.transform_values { |facts, entities| Count.new(facts: facts, entities: entities) }
      end
    end

    # @return [Hash, nil] `{ aspects:, themes: }`, the TOP labels of each on the most facts; nil when the project has none
    def top
      return nil if counts.empty?

      %w[aspect theme].to_h do |group|
        rows = counts.select { |label, _count| label.label_group == group }.sort_by { |label, count| [ -count.facts, -count.entities, label.label ] }
        [ group.pluralize.to_sym, rows.first(TOP).map { |label, count| { label: label.label, **count.to_h } } ]
      end
    end

    private

    # @return [Hash{Array(Integer, Integer) => Integer}] active facts by [ entity id, canonical label id ], own labels only
    def own_facts
      TopicAssignment.joins(:memory_observation).merge(MemoryObservation.active).where(memory_observations: { memory_entity_id: @ids })
                     .group("memory_observations.memory_entity_id", @effective.canonical_column).distinct.count(:memory_observation_id)
    end

    def add(sums, facts)
      sums[0] += facts
      sums[1] += 1
    end
  end
end
