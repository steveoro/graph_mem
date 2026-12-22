# frozen_string_literal: true

module SqlExport
  # The label rows of a graph_mem-sql script (format v3, Dream State R4-1c): the topic labels its facts and
  # entities carry, each assignment with its origin, and the "fixed by" links between two of its facts.
  # Labels are written as this machine reads them (TopicLabelMatch#read, no cloud rule): a variant as its
  # canonical label, an ignored one not at all. A dropped duplicate fact stands for its kept copy
  # (Scope#link), and a fact the export leaves out carries nothing. Where that makes several rows one, the
  # strongest origin's is written (TopicAssignment::RANK), of two equal ones the earliest. References
  # (Scope#ref_ids), summaries, state rows and the vocabulary's counts and decisions stay behind.
  #
  #   rows = SqlExport::LabelRows.new(scope, entity_keys: { 12 => 1 }, observation_keys: { 501 => 1 })
  #   rows.labels      # => [[1, "retry policy", "retry policy", "theme"]]
  #   rows.assignments # => [[1, nil, 1, "operator", 2026-12-21 10:00:00 UTC]] (label, entity, observation)
  #   rows.resolutions # => [] (issue, fix, source, created_at)
  class LabelRows
    BATCH = 1_000

    # @param scope [SqlExport::Scope]
    # @param entity_keys [Hash{Integer => Integer}] entity id => staging key
    # @param observation_keys [Hash{Integer => Integer}] kept observation id => staging key
    def initialize(scope, entity_keys:, observation_keys:)
      @scope = scope
      @entity_keys = entity_keys
      @observation_keys = observation_keys
    end

    # @return [Array<Array>] sk, label_key, label, label_group: the labels the assignments use
    def labels
      label_keys.map do |id, sk|
        label = match.label(id)
        [ sk, label.key, label.label, label.label_group ]
      end
    end

    # @return [Array<Array>] label_sk, entity_sk, observation_sk, source, created_at, by label then target
    def assignments
      @assignments ||= folded.map { |(label_id, entity_sk, observation_sk), row| [ label_keys.fetch(label_id), entity_sk, observation_sk, *row ] }
                             .sort_by { |label_sk, entity_sk, observation_sk| [ label_sk, entity_sk.to_i, observation_sk.to_i ] }
    end

    # @return [Array<Array>] issue_observation_sk, fix_observation_sk, source, created_at, by pair
    def resolutions
      @resolutions ||= begin
        rows = by_entity(FactResolution.joins(:issue_observation), "memory_observations.memory_entity_id",
                         :issue_observation_id, :fix_observation_id, :source, :created_at)
        pairs = rows.map { |issue_id, fix_id, *row| [ [ fact_key(issue_id), fact_key(fix_id) ], row ] }
        strongest(pairs.reject { |pair, _row| pair.include?(nil) || pair.uniq.one? }).sort.map(&:flatten)
      end
    end

    private

    # @return [Hash{Array => Array}] [canonical label id, entity key, observation key] => [source, created_at]
    def folded
      @folded ||= begin
        on_entities = by_entity(TopicAssignment.all, :memory_entity_id, :topic_label_id, :memory_entity_id, :source, :created_at)
        on_facts = by_entity(TopicAssignment.joins(:memory_observation), "memory_observations.memory_entity_id",
                             :topic_label_id, :memory_observation_id, :source, :created_at)
        rows = on_entities.map { |label_id, id, *row| [ [ read(label_id), @entity_keys[id], nil ], row ] } +
               on_facts.filter_map { |label_id, id, *row| (key = fact_key(id)) && [ [ read(label_id), nil, key ], row ] }
        strongest(rows.reject { |(label_id, *), _row| label_id.nil? })
      end
    end

    # @return [Hash{Integer => Integer}] canonical label id => staging key
    def label_keys = @label_keys ||= folded.keys.map(&:first).uniq.sort.each_with_index.to_h { |id, index| [ id, index + 1 ] }

    # @return [Integer, nil] the id of the label as read; nil when it is ignored
    def read(label_id) = match.read(match.label(label_id))&.id

    # The vocabulary, loaded at the first label read, after the assignments: the pass may add labels while
    # an export runs, and a row's label must be in it.
    def match = @match ||= TopicLabelMatch.new(project_id: nil, cloud_capable: false)

    # @return [Integer, nil] the staging key of the fact, or of the copy kept for it; nil outside the export
    def fact_key(observation_id) = @observation_keys[@scope.link(observation_id)]

    # @param rows [Array<Array>] [key, [source, created_at]]
    # @return [Hash{Array => Array}] key => the row of the strongest origin, then the earliest
    def strongest(rows)
      rows.group_by(&:first).transform_values do |group|
        group.map(&:last).min_by { |source, created_at| [ -TopicAssignment::RANK.index(source), created_at ] }
      end
    end

    # The columns of the relation's rows whose `column` is an exported entity.
    def by_entity(relation, column, *columns)
      columns = columns.map { |name| relation.model.arel_table[name] }
      @entity_keys.keys.each_slice(BATCH).flat_map { |ids| relation.where(column => ids).pluck(*columns) }
    end
  end
end
