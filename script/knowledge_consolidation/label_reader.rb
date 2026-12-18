# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Reads the dry run's labels as R4-1b would read them (plan item 1, "Inheritance"): an entity's labels
  # are its own plus those of its active `part_of` ancestors below the Project root (the pass never
  # labels a root, so nothing is lost by leaving it out); a fact's are its own plus its entity's. And
  # the three ways item 7 pairs facts by (R4-0 item 6): own themes; own and inherited themes; any label,
  # aspects included.
  #
  #   reader = LabelReader.new(runs: runs, labeller: labeller)
  #   reader.inherited(run, entity_id)     # => [#<data Label …>]: its own and its ancestors'
  #   reader.fact_keys(fact_id, :inherited) # => Set["backup"]
  class LabelReader
    WAYS = %i[own inherited any].freeze

    # @param runs [Array<Runner::Run>]
    # @param labeller [Labeller]
    def initialize(runs:, labeller:)
      @labeller = labeller
      @facts = {}
      runs.each do |run|
        run.data.facts.each_value { |fact| @facts[fact.id] = [ run, fact.entity_id ] }
        run.data.scan_facts.each_value { |fact| @facts[fact.id] = [ run, fact.entity_id ] }
      end
      @chains = {}
    end

    # @param fact_id [Integer]
    # @return [Boolean] the fact belongs to a measured project
    def located?(fact_id) = @facts.key?(fact_id)

    # @param fact_id [Integer]
    # @return [Boolean] the pass answered it
    def answered?(fact_id) = !@labeller.answer(:fact, fact_id).nil?

    # @param fact_id [Integer]
    # @return [String, nil] its kind: work_log for a `perspective: "experience"` fact, whatever the
    #   answer says (plan item 2), else the answer's (nil when not answered, or answered with no kind)
    def kind(fact_id)
      run, = @facts[fact_id]
      return nil unless run

      fact = run.data.facts[fact_id] || run.data.scan_facts[fact_id]
      fact&.experience? ? "work_log" : @labeller.answer(:fact, fact_id)&.kind
    end

    # @param run [Runner::Run]
    # @param entity_id [Integer]
    # @return [Array<Vocabulary::Label>] the entity's own labels and its ancestors' below the root, one per key
    def inherited(run, entity_id)
      @chains[[ run.label, entity_id ]] ||= ([ entity_id ] + run.data.ancestors(entity_id)).reject { |id| id == run.data.root.id }
                                                                                    .flat_map { |id| @labeller.labels_of(:entity, id) }.uniq(&:key)
    end

    # @param fact_id [Integer]
    # @param way [Symbol] one of WAYS: :own (its own themes), :inherited (its own themes and its entity's
    #   chain's), :any (every label of both, aspects included)
    # @return [Set<String>] the label keys a pairing compares; empty for a fact outside the measured projects
    def fact_keys(fact_id, way)
      run, entity_id = @facts[fact_id]
      return Set.new unless run

      own = @labeller.labels_of(:fact, fact_id)
      labels = way == :own ? own : own + inherited(run, entity_id)
      labels = labels.select(&:theme?) unless way == :any
      labels.to_set(&:key)
    end

    # @param fact_id [Integer]
    # @return [Array<Vocabulary::Label>] its own labels and its entity's chain's, one per key (what a `topics` load matches)
    def fact_labels(fact_id)
      run, entity_id = @facts[fact_id]
      return [] unless run

      (@labeller.labels_of(:fact, fact_id) + inherited(run, entity_id)).uniq(&:key)
    end
  end
end
