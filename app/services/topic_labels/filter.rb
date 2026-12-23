# frozen_string_literal: true

module TopicLabels
  # The `topics` parameter of `get_entities` and `search` (Dream State R4-3a, docs/plans/done/knowledge-consolidation-plan.md
  # item 5): each requested label goes by its key to the vocabulary, a variant's to its canonical label. An ignored
  # or unknown one matches nothing and is listed in `unknown`. A fact matches when its own or its entity's labels
  # (inherited ones included) hold one of them; an entity, when its own or inherited labels do.
  #
  #   filter = TopicLabels::Filter.build([ "Factories", "synth word" ])
  #   filter.labels    # => [#<TopicLabel "factory">]
  #   filter.unknown   # => ["synth word"]
  #   filter.facts     # => the facts that match, of any status, as a MemoryObservation relation
  class Filter
    # The most labels one call takes.
    MAX_TOPICS = 10
    UNKNOWN_NEXT_MOVE = "Call `search` with `list_topics: true` and a `query` to find the labels in use."

    # @return [Array<TopicLabel>] the labels as read (canonical), in the order asked for
    attr_reader :labels
    # @return [Array<String>] the requested names that name no label, or an ignored one
    attr_reader :unknown
    # @return [TopicLabels::Effective]
    attr_reader :effective

    # @param names [Array<String>, nil]
    # @param effective [TopicLabels::Effective, nil] the call's labels; nil reads them, once a label is asked for
    # @return [TopicLabels::Filter, nil] nil when no label is asked for
    # @raise [GraphMem::InvalidArgumentsError] for more than MAX_TOPICS names, or one that isn't 1-40 characters
    def self.build(names, effective: nil)
      return nil if names.nil? || (names.respond_to?(:empty?) && names.empty?)

      forms = names.is_a?(Array) && names.all?(String) ? names.map(&:squish).uniq : []
      unless forms.size.between?(1, MAX_TOPICS) && forms.all? { |form| form.length.between?(1, TopicLabel::MAX_LENGTH) }
        raise GraphMem::InvalidArgumentsError, "topics must be a list of 1 to #{MAX_TOPICS} labels of 1 to #{TopicLabel::MAX_LENGTH} characters."
      end

      new(forms, effective || Effective.new)
    end

    def initialize(names, effective)
      found = names.index_with { |name| effective.find(name) }
      @effective = effective
      @labels = found.values.compact.uniq
      @unknown = found.select { |_name, label| label.nil? }.keys
      @label_ids = @labels.flat_map { |label| effective.folding_ids(label) }
    end
    private_class_method :new

    # @param facts [Array<MemoryObservation>]
    # @return [Set<Integer>] the ids of those that match
    def matching_ids(facts)
      wanted = labels.to_set(&:id)
      @effective.facts(facts).filter_map { |id, entries| id if entries.any? { |entry| wanted.include?(entry.label.id) } }.to_set
    end

    # @return [Array<Integer>] the entities whose own or inherited labels match, in the whole graph
    def carriers = @carriers ||= @effective.carriers(@label_ids)

    # @return [ActiveRecord::Relation<MemoryObservation>] the facts that match, of any status
    def facts
      own = TopicAssignment.where(topic_label_id: @label_ids).where.not(memory_observation_id: nil).select(:memory_observation_id)
      MemoryObservation.where(id: own).or(MemoryObservation.where(memory_entity_id: carriers))
    end
  end
end
