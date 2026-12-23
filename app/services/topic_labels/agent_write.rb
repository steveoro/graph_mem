# frozen_string_literal: true

module TopicLabels
  # The `topics` of `graph_write`'s create_observation (Dream State R4-3b, docs/plans/done/knowledge-consolidation-plan.md
  # item 5, "Labels on write"): an agent's labels on the facts it writes, `source: agent`, mapped onto the vocabulary
  # by the pass's own steps (TopicLabelMatch: key, variant, near form, else a new `counting` theme) under its caps,
  # name rule and cloud rule. A topic that can't be written is dropped and listed with its reason; it never fails the
  # write. One instance per call, in two steps, since the write runs under the membership lock, which is never held
  # across a network call:
  #
  # - .prepare, before the lock: the seed, and the vectors of the names no label has (at most FOLD_EMBEDS_PER_CALL
  #   embedded; the first failure stops the others);
  # - #label!, inside the lock and the write's transaction: the choice, on the fact's final entity and project and
  #   the vocabulary as it is then, with those vectors and the labels' cached ones.
  #
  #   labels = TopicLabels::AgentWrite.prepare(operations)   # => nil when no fact has `topics`
  #   labels.label!(fact, [ "releases", "feature toggle", "SynthBilling" ])
  #   # => { topics: [ { label: "release", group: "aspect", from: "own" }, { label: "feature flag", … } ],
  #   #      topics_mapped: [ { given: "feature toggle", used: "feature flag", by: "variant" } ],
  #   #      topics_dropped: [ { topic: "SynthBilling", reason: "names an entity, a project or a person" } ] }
  class AgentWrite
    # Names of one call embedded to fold onto a near label.
    FOLD_EMBEDS_PER_CALL = 6
    REASONS = {
      off: "labels are off on this server",
      form: "not a label: 1-40 characters, a letter, no separators",
      ignored: "ignored on this server",
      global: "a new theme needs a project",
      names: "names an entity, a project or a person",
      cap: "over the cap"
    }.freeze
    NEXT_MOVE = "Some `topics` were dropped (see `topics_dropped`); the facts are saved. Use a label `get_context` lists or " \
                "`search` with `list_topics: true` finds, or a general theme of 1-3 words."
    CAPS = { "aspect" => KnowledgeConsolidation::MAX_ASPECTS, "theme" => KnowledgeConsolidation::MAX_THEMES }.freeze

    # What a topic becomes.
    # @!attribute row [TopicLabel] the label assigned
    # @!attribute label [TopicLabel] the label that reads as: the end of its variant chain
    # @!attribute key [String] the topic's own key
    # @!attribute near [Boolean] folded by its embedding
    Choice = Data.define(:row, :label, :key, :near) do
      # @return [String, nil] how it became another label than the one named: "near" or "variant"; nil when it didn't
      def by = (near ? "near" : "variant" unless label.key == key)

      # @return [Boolean] the fact's project used the row's own words
      def own_words? = row.key == key
    end

    # A project's vocabulary, as its pass maps it, and once a new theme comes the names it must not hold. `id` is nil
    # for a global entity's fact.
    class View
      # @return [Integer, nil]
      attr_reader :id
      # @return [TopicLabelMatch]
      attr_reader :match

      # @param project_id [Integer, nil] a Project root's id
      # @param vectors [Hash{String => Array<Float>}] see TopicLabelMatch
      def initialize(project_id, vectors)
        @root = MemoryEntity.find_by(id: project_id) if project_id
        @id = @root&.id
        @match = TopicLabelMatch.new(project_id: @id, cloud_capable: !@root.nil? && KnowledgeConsolidation.cloud_capable?(@root), vectors: vectors)
      end

      # The pass's name rule (an entity of the project, by its name or an alias), then the check adoption makes (also
      # every Project root and person).
      #
      # @param theme [String] a clean theme
      # @return [Boolean]
      def names?(theme)
        @name_keys ||= KnowledgeConsolidation::Labeller.new(@root, @match).name_keys
        return true if @name_keys.include?(KnowledgeConsolidation::Answer.name_key(theme))

        @dictionary ||= TopicLabelMatch.dictionary([ @id ])
        @dictionary.nil? || @dictionary.matches(theme).any?
      end
    end

    # Before the membership lock: it may call the embedding service.
    #
    # @param operations [Array<Hash>] normalized operations (GraphMutationBatch.normalize_operations)
    # @return [AgentWrite, nil] nil when no create_observation gives `topics`: nothing is read then
    # @raise [GraphMem::InvalidArgumentsError] for `topics` that isn't a list of strings
    def self.prepare(operations)
      names = operations.select { |operation| operation[:type] == "create_observation" }.flat_map do |operation|
        topics = operation[:attributes][:topics]
        next topics.to_a if topics.nil? || (topics.is_a?(Array) && topics.all?(String))

        raise GraphMem::InvalidArgumentsError, "create_observation[#{operation[:index]}]: topics must be a list of strings."
      end
      new(names) if names.any?
    end

    # @param names [Array<String>] every topic of the call
    def initialize(names)
      @enabled = KnowledgeConsolidation.enabled?
      @vectors = @enabled ? vectors(names) : {}
      restart!
    end
    private_class_method :new

    # Forgets what a transaction that was rolled back had read and made. The vectors stay.
    #
    # @return [void]
    def restart!
      @views = {}
      @new_themes = {}
      @dropped = false
    end

    # Inside the lock and the write's transaction, once every operation of the call has run.
    #
    # @param fact [MemoryObservation] a fact the call created
    # @param names [Array<String>, nil] its `topics`
    # @return [Hash] `topics` (the labels it got, as `get_entities` shows them), with `topics_mapped` and
    #   `topics_dropped` when there are any; empty for a fact with no `topics`
    def label!(fact, names)
      return {} if names.blank?

      project_id = fact.fact_project_id
      view = @views[project_id] ||= View.new(project_id, @vectors) if @enabled
      kept, mapped, dropped = {}, [], []
      names.each do |name|
        choice = @enabled ? choose(name, view, kept) : :off
        next dropped << { topic: name, reason: REASONS.fetch(choice) } if choice.is_a?(Symbol)

        mapped << { given: name, used: choice.label.label, by: choice.by } if choice.by
        choice.row.used_by!(view.id) if view.id && choice.own_words?
        kept[choice.label.id] ||= choice
      end
      kept.each_value { |choice| TopicAssignment.create!(topic_label: choice.row, memory_observation: fact, source: "agent") }
      @dropped ||= dropped.any?
      { topics: kept.values.map { |choice| Effective::Entry.new(choice.label, "own", "agent").to_h },
        topics_mapped: mapped.presence, topics_dropped: dropped.presence }.compact
    end

    # @return [String, nil] the result's `next_move` once a topic was dropped
    def next_move = (NEXT_MOVE if @dropped)

    private

    # The names no label has, by their framed vectors: the cached ones, and at most FOLD_EMBEDS_PER_CALL embedded now.
    # A name left without one is a new theme, which the next count folds (TopicLabelCount).
    def vectors(names)
      TopicLabelSeed.ensure!
      match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
      forms = names.filter_map { |name| TopicLabel.clean(name) }.uniq.reject { |form| match.label_named(form) }
      cached = match.cached_vectors(forms)
      (forms - cached.keys).first(FOLD_EMBEDS_PER_CALL).index_with { |form| match.vector(form) }.compact.merge(cached)
    end

    # @return [Choice, Symbol] a key of REASONS when the topic is dropped
    def choose(name, view, kept)
      theme = TopicLabel.clean(name)
      return :form unless theme

      result = view.match.map(theme)
      return :ignored unless result

      row = result.label || @new_themes[result.key]
      if row.nil?
        refusal = refusal(theme, view, kept)
        return refusal if refusal

        row = new_theme(theme, view)
        return :ignored unless row
      end
      label = view.match.canonical(row)
      return :cap if !kept.key?(label.id) && full?(kept, label.label_group)

      Choice.new(row: row, label: label, key: TopicLabel.key_for(theme), near: result.how == :near)
    end

    # @return [Symbol, nil] why this fact can't have the new theme
    def refusal(theme, view, kept)
      return :global unless view.id
      return :names if view.names?(theme)

      :cap if full?(kept, "theme") || @new_themes.size >= KnowledgeConsolidation::NEW_THEMES_PER_BATCH
    end

    def full?(kept, group) = kept.values.count { |choice| choice.label.label_group == group } >= CAPS.fetch(group)

    # @return [TopicLabel, nil] the `counting` row; the one a pass wrote meanwhile, as it is read; nil when that is ignored
    def new_theme(theme, view)
      row = TopicLabel.write_or_find!(theme, label_group: "theme", status: "counting", source: "agent", own_project_ids: [ view.id ])
      return view.match.read(row) unless row.previously_new_record?

      @new_themes[row.key] = row
    end
  end
end
