# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Wires one measuring run (plan, "R4-0: the measuring run"): per project, own first, Level 0 for the
  # nodes over the bar (biggest first) and their split, then the root's direct children; with
  # --kind-batches, the kind-only batches last; then the review pairs. Reads only; the CLI wraps it in
  # Guard.read_only.
  #
  #   result = Runner.new(config: config, options: options, client: client, embedder: embedder, store: store).call
  #   result.runs.first.label # => "own"
  class Runner
    # One project's dry run.
    Run = Struct.new(:label, :data, :tree, :answers, :over, :placement, keyword_init: true)
    # @!attribute runs [Array<Run>]
    # @!attribute pairs [Array<Hash>] Pairs#measure's rows
    # @!attribute own [Boolean] whether this repository's own Project was found
    # @!attribute vocabulary [Vocabulary]
    # @!attribute asker [Asker]
    Result = Data.define(:runs, :pairs, :own, :vocabulary, :asker)
    # Stands in for an entity outside every split node, for the pairs.
    Loose = Data.define(:id, :name)
    # Labels a Level 0 prompt's "Topics so far" shows at most.
    MAX_TOPICS_SO_FAR = 40

    # @param config [Config]
    # @param options [Hash] :project, :dry_llm, :kind_batches, :max_calls
    # @param client [#generate]
    # @param embedder [Embedder]
    # @param store [ScratchStore]
    # @param chain [String] the judge chain's setting (cache key)
    # @param request_options [Hash] the LLM request options
    # @param now [Time]
    def initialize(config:, options:, client:, embedder:, store:, chain:, request_options:, now: Time.current)
      @config = config
      @options = options
      @vocabulary = Vocabulary.new(config: config, embedder: embedder)
      @asker = Asker.new(client: client, store: store, max_calls: options.fetch(:max_calls), dry: options[:dry_llm], chain: chain,
                         options: request_options)
      @embedder = embedder
      @now = now
      @knowledge_types = DiscoveryKnowledgeTypes.current
    end

    # @return [Result]
    # @raise [Refused] when --project names no Project root
    def call
      pairs = Pairs.load(now: @now).fill_distances
      roots, own = ordered_roots
      runs = roots.each_with_index.map { |root, index| measure(root, own && index.zero? ? "own" : "project #{own ? index : index + 1}", pairs) }
      runs.each { |run| kind_batches(run) } if @options[:kind_batches]
      holders = MemoryObservation.where(id: pairs.fact_ids.to_a).pluck(:id, :memory_entity_id).to_h
      Result.new(runs: runs, pairs: pairs.measure(locator(runs, holders), holders), own: own, vocabulary: @vocabulary, asker: @asker)
    end

    private

    # @return [Array(Array<MemoryEntity>, Boolean)] the roots in order, and whether the first is this repository's own
    def ordered_roots
      roots = GraphReader.roots
      if @options[:project]
        chosen = roots.find { |root| root.name.to_s.casecmp?(@options[:project].to_s.strip) }
        raise Refused, "refused: no Project root has the name given to --project" unless chosen

        return [ [ chosen ], true ]
      end
      sizes = MemoryObservation.active.joins(:memory_entity).group(Arel.sql("COALESCE(memory_entities.project_id, memory_entities.id)")).count
      roots = roots.sort_by { |root| [ -sizes.fetch(root.id, 0), root.id ] }
      own = roots.find { |root| name_key(root.name) == name_key(Rails.application.class.module_parent_name) }
      own ? [ [ own, *(roots - [ own ]) ], true ] : [ roots, false ]
    end

    def name_key(name) = name.to_s.downcase.gsub(/[^\p{L}\p{N}]/, "")

    def measure(root, label, pairs)
      data = GraphReader.load(root, extra_fact_ids: pairs.fact_ids)
      answers = {}
      tree = TopicTree.new(config: @config, vocabulary: @vocabulary, embedder: @embedder, facts: data.facts, answers: answers,
                           knowledge: ->(id) { knowledge_children(data, id) }, reasker: ->(topic, ids) { ask_again(label, data, topic, ids) })
      over = data.nodes_over_bar(@config.split_bar)
      over.each do |entity, ids|
        all = ids + data.measure_only(entity.id)
        classify(label, data, entity, all, answers)
        tree.split!(entity, all)
      end
      placement = Placement.new(config: @config, vocabulary: @vocabulary, tree: tree, data: data,
                                ask: ->(entities, topics) { place(label, data.root, entities, topics) }).call
      Run.new(label: label, data: data, tree: tree, answers: answers, over: over, placement: placement)
    end

    # Level 0 for one node, BATCH_SIZE facts a batch, the labels so far carried to the next batch.
    def classify(label, data, entity, ids, answers)
      ids.each_slice(Config::BATCH_SIZE) do |batch|
        prompt = Prompts.level0(entity: entity.name.to_s, topics: topics_text(ids.filter_map { |id| answers.dig(id, :path) }),
                                facts: batch.map { |id| { id: id, text: data.facts.fetch(id).text } }, depth: @config.max_topic_depth,
                                seeds: @config.vocabulary_in_prompt)
        parsed = ask(prompt.scoped(Llm::Scope.for_entities([ entity ])), [ label, :path ], batch, :path)
        parsed&.entries&.each { |id, entry| answers[id] = entry }
      end
    end

    # A Topic over the bar that its stored paths don't split, asked with its label path as the entity.
    def ask_again(label, data, topic, ids)
      paths = {}
      ids.each_slice(Config::BATCH_SIZE) do |batch|
        prompt = Prompts.level0(entity: topic.label_path, topics: topics_text(paths.values.compact),
                                facts: batch.map { |id| { id: id, text: data.facts.fetch(id).text } }, depth: @config.max_topic_depth,
                                seeds: @config.vocabulary_in_prompt)
        parsed = ask(prompt.scoped(Llm::Scope.for_entities([ topic.top.entity ])), [ label, :reask ], batch, :path)
        parsed&.entries&.each { |id, entry| paths[id] = entry[:path] }
      end
      paths
    end

    def place(label, root, entities, topics)
      entries = entities.map { |entity| { id: entity.id, name: entity.name, type: entity.entity_type, description: entity.description } }
      prompt = Prompts.placement(topics: topics, entities: entries, depth: @config.max_topic_depth, seeds: @config.vocabulary_in_prompt)
      parsed = ask(prompt.scoped(Llm::Scope.for_entities([ root ])), [ label, :place ], entities.map(&:id), :place)
      parsed ? parsed.entries.transform_values { |entry| entry[:path] } : {}
    end

    def kind_batches(run)
      run.data.facts_under_bar(@config.split_bar).each_slice(Config::BATCH_SIZE) do |batch|
        facts = batch.map { |id| run.data.facts.fetch(id) }
        scope = Llm::Scope.for_entities(facts.map { |fact| run.data.entities.fetch(fact.entity_id) }.uniq)
        parsed = ask(Prompts.kinds(facts: facts.map { |fact| { id: fact.id, text: fact.text } }).scoped(scope), [ run.label, :kind ], batch, :kind)
        parsed&.entries&.each { |id, entry| run.answers[id] ||= entry }
      end
    end

    def ask(prompt, tag, ids, mode)
      parsed = @asker.ask(prompt, tag) { |text| AnswerParser.parse(text, ids, mode: mode, depth: @config.max_topic_depth) }
      @asker.stats[tag].answered += parsed.entries.size if parsed
      parsed
    end

    # "testing (12): factory, fixture; release (9)": first labels by use, biggest first, each with its
    # second labels, at most MAX_TOPICS_SO_FAR labels in all (one per key).
    def topics_text(paths)
      firsts = paths.group_by { |path| Vocabulary.key(path.first) }.sort_by { |key, list| [ -list.size, key ] }
      room = MAX_TOPICS_SO_FAR
      parts = []
      firsts.each do |_key, list|
        break if room <= 0

        room -= 1
        subs = list.filter_map { |path| path[1] }.uniq { |sub| Vocabulary.key(sub) }.first(room)
        room -= subs.size
        parts << "#{list.first.first} (#{list.size})#{subs.any? ? ": #{subs.join(', ')}" : ''}"
      end
      parts.join("; ")
    end

    # @return [Array<Array(MemoryEntity, String)>] the entity's knowledge children with their name's key
    #   once the node's and the project's names are taken out
    def knowledge_children(data, id)
      node = data.entities.fetch(id)
      Array(data.children_of[id]).filter_map do |child_id|
        child = data.entities.fetch(child_id)
        next unless @knowledge_types.entity?(child)

        rest = [ node.name, data.root.name ].compact.uniq.reduce(child.name.to_s) { |name, part| name.gsub(/#{Regexp.escape(part.to_s)}/i, " ") }.squish
        rest.empty? ? nil : [ child, Vocabulary.key(rest) ]
      end
    end

    def locator(runs, holders)
      loose = {}
      lambda do |fact_id|
        node = runs.lazy.filter_map { |run| run.tree.holder_of(fact_id) }.first
        next node if node

        entity_id = holders[fact_id]
        entity_id && (loose[entity_id] ||= TopicTree::Node.new(id: entity_id, entity: Loose.new(id: entity_id, name: ""), level: 0,
                                                               children: [], facts: []))
      end
    end
  end
end
