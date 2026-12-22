# frozen_string_literal: true

module TopicLabels
  # The topic outline of an entity with a long fact list (Dream State R4-3a, docs/plans/knowledge-consolidation-plan.md
  # item 5), shown by `get_entities`: one row per label its active facts carry as their own, the most facts first, with
  # the summary a pass wrote (TopicSummary), then one for the facts with no own label. A fact with two labels counts in
  # both rows. A row of a group in SPLIT_BY with more than OUTLINE_SPLIT_FACTS facts lists the labels of the other
  # group among its facts, so an agent loads one theme's slice instead of the whole aspect.
  #
  #   TopicLabels::Outline.new(effective).rows(hub.id => hub.active_memory_observations.to_a)[hub.id]
  #   # => [ { label: "testing", group: "aspect", facts: 41, summary: "…", themes: [ { label: "fixture", facts: 19 }, … ] },
  #   #      { label: "release", group: "aspect", facts: 22 }, …, { label: nil, facts: 6 } ]
  class Outline
    # Active facts past which an entity has an outline (and summaries: KnowledgeConsolidation::Summarizer).
    OUTLINE_MIN_FACTS = 20
    # The most labels an outline, or one row's breakdown, lists.
    OUTLINE_ROWS = 15
    OUTLINE_SPLIT_FACTS = 40
    # Which rows are broken down, and by which group: a theme's row by aspects would be one more pair here.
    SPLIT_BY = { "aspect" => "theme" }.freeze

    # @param effective [TopicLabels::Effective] the call's labels
    def initialize(effective)
      @effective = effective
    end

    # @param facts [Hash{Integer => Array<MemoryObservation>}] each entity's active facts, by its id
    # @return [Hash{Integer => Array<Hash>}] the rows of each entity with more than OUTLINE_MIN_FACTS facts, at least
    #   one of them labelled; the others are absent
    def rows(facts)
      long = facts.select { |_id, list| list.size > OUTLINE_MIN_FACTS }
      return {} if long.empty?

      own = @effective.facts(long.values.flatten, inherited: false)
      labelled = long.transform_values { |list| list.map { |fact| own.fetch(fact.id).map(&:label) } }.reject { |_id, lists| lists.all?(&:empty?) }
      summaries = TopicSummary.texts(labelled.keys, @effective)
      labelled.to_h { |id, lists| [ id, outline(id, lists, summaries) ] }
    end

    private

    # @param lists [Array<Array<TopicLabel>>] each fact's own labels
    def outline(entity_id, lists, summaries)
      tally(lists).map do |label, count|
        row = { label: label.label, group: label.label_group, facts: count, summary: summaries[[ entity_id, label.id ]] }.compact
        row.merge(breakdown(label, lists.select { |labels| labels.include?(label) }))
      end + unlabelled(lists)
    end

    # @return [Hash] `{ themes: [ { label:, facts: }, …, { label: nil, facts: } ] }` for a row that is split, else empty
    def breakdown(label, lists)
      group = SPLIT_BY[label.label_group]
      return {} unless group && lists.size > OUTLINE_SPLIT_FACTS

      others = lists.map { |labels| labels.select { |other| other.label_group == group } }
      { group.pluralize.to_sym => tally(others).map { |other, count| { label: other.label, facts: count } } + unlabelled(others) }
    end

    # @return [Array<Array(TopicLabel, Integer)>] the OUTLINE_ROWS labels on the most facts, then by name
    def tally(lists) = lists.flatten.tally.sort_by { |label, count| [ -count, label.label ] }.first(OUTLINE_ROWS)

    # @return [Array<Hash>] the row of the facts with no label; none when every fact has one
    def unlabelled(lists)
      count = lists.count(&:empty?)
      count.zero? ? [] : [ { label: nil, facts: count } ]
    end
  end
end
