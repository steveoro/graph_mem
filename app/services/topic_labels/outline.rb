# frozen_string_literal: true

module TopicLabels
  # The topic outline of an entity with a long fact list (Dream State R4-3a, docs/plans/done/knowledge-consolidation-plan.md
  # item 5), shown by `get_entities`: one row per label its active facts carry as their own, the most facts first, with
  # the summary a pass wrote (TopicSummary), then one for the facts with no own label. A fact with two labels counts in
  # both rows. Past OUTLINE_ROWS a row is the label and its count only, so a small topic is still seen. One of the first
  # rows with more than OUTLINE_SPLIT_FACTS facts lists the labels of the other group among its facts, so an agent loads
  # one theme's slice instead of the whole aspect.
  #
  #   TopicLabels::Outline.new(effective).rows(hub.id => hub.active_memory_observations.to_a)[hub.id]
  #   # => [ { label: "testing", group: "aspect", facts: 41, summary: "…", themes: [ { label: "fixture", facts: 19 }, … ] },
  #   #      { label: "release", group: "aspect", facts: 22 }, …, { label: "backup", facts: 2 }, { label: nil, facts: 6 } ]
  class Outline
    # Active facts past which an entity has an outline (and summaries: KnowledgeConsolidation::Summarizer).
    OUTLINE_MIN_FACTS = 20
    # The most labels an outline lists in full, and one row's breakdown lists at all.
    OUTLINE_ROWS = 15
    OUTLINE_SPLIT_FACTS = 40
    # The group each group's rows are broken down by.
    SPLIT_BY = { "aspect" => "theme", "theme" => "aspect" }.freeze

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
      labels = tally(lists)
      full = labels.first(OUTLINE_ROWS).map do |label, count|
        row = { label: label.label, group: label.label_group, facts: count, summary: summaries[[ entity_id, label.id ]] }.compact
        row.merge(breakdown(label, lists.select { |own| own.include?(label) }))
      end
      full + counts(labels.drop(OUTLINE_ROWS)) + unlabelled(lists)
    end

    # @return [Hash] `{ themes: [ { label:, facts: }, …, { label: nil, facts: } ] }` for an aspect's row over the bar,
    #   `{ aspects: … }` for a theme's, else empty
    def breakdown(label, lists)
      return {} unless lists.size > OUTLINE_SPLIT_FACTS

      group = SPLIT_BY.fetch(label.label_group)
      others = lists.map { |labels| labels.select { |other| other.label_group == group } }
      { group.pluralize.to_sym => counts(tally(others).first(OUTLINE_ROWS)) + unlabelled(others) }
    end

    # @return [Array<Array(TopicLabel, Integer)>] the labels on the most facts first, then by name
    def tally(lists) = lists.flatten.tally.sort_by { |label, count| [ -count, label.label ] }

    # @param tallied [Array<Array(TopicLabel, Integer)>]
    # @return [Array<Hash>] `{ label:, facts: }` rows
    def counts(tallied) = tallied.map { |label, count| { label: label.label, facts: count } }

    # @return [Array<Hash>] the row of the facts with no label; none when every fact has one
    def unlabelled(lists)
      count = lists.count(&:empty?)
      count.zero? ? [] : [ { label: nil, facts: count } ]
    end
  end
end
