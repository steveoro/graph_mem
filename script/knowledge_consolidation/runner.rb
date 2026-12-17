# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Wires one measuring run (plan, "R4-0: the measuring run for labels"): per project, this
  # repository's own first and then the others by size, the fact batches (Level 0: labels and a kind),
  # then the entity batches (labels, with the neighbours' hint); for one project production keeps off
  # the cloud, the local model's first PROBE_BATCHES fact batches with the cloud refused for those calls;
  # then the review pairs. Reads only; the CLI wraps it in Guard.read_only.
  #
  #   result = Runner.new(config: config, options: options, client: client, embedder: embedder, store: store, chain: "ollama",
  #                       request_options: {}).call
  #   result.runs.first.label # => "own"
  class Runner
    # One project's dry run.
    #
    # @!attribute label [String] "own" or "project N"
    # @!attribute data [GraphReader::Project]
    # @!attribute copy_cloud [Boolean] the copy's gate for the project (cloud_allowed)
    # @!attribute prod_cloud [Boolean] allowed to the cloud in production (the copy's gate, less --production-cloud-off)
    # @!attribute probe [Boolean] the local probe ran on it
    Run = Struct.new(:label, :data, :copy_cloud, :prod_cloud, :probe, keyword_init: true)
    # @!attribute runs [Array<Run>]
    # @!attribute pairs [Array<Hash>] Pairs#measure's rows
    # @!attribute own [Boolean] whether this repository's own Project was found
    # @!attribute vocabulary [Vocabulary]
    # @!attribute labeller [Labeller]
    # @!attribute reader [LabelReader]
    # @!attribute asker [Asker]
    Result = Data.define(:runs, :pairs, :own, :vocabulary, :labeller, :reader, :asker)
    # The local model's batches the probe sends (plan, R4-0 "Order").
    PROBE_BATCHES = 5

    # @param config [Config]
    # @param options [Hash] :project, :dry_llm, :max_calls, :production_cloud_off (root ids), :cloud_chain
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
      @labeller = Labeller.new(vocabulary: @vocabulary, config: config)
      @asker = Asker.new(client: client, store: store, max_calls: options.fetch(:max_calls), dry: options[:dry_llm], chain: chain,
                         options: request_options)
      @now = now
      @cloud_off = Array(options[:production_cloud_off]).to_set
    end

    # @return [Result]
    # @raise [Refused] when --project names no Project root, or --production-cloud-off an id that is no Project root
    def call
      pairs = Pairs.load(now: @now).fill_distances
      roots, own = ordered_roots
      probe_id = probe_root_id(roots)
      runs = roots.each_with_index.map do |root, index|
        measure(root, own && index.zero? ? "own" : "project #{own ? index : index + 1}", pairs, probe: root.id == probe_id)
      end
      reader = LabelReader.new(runs: runs, labeller: @labeller)
      Result.new(runs: runs, pairs: pairs.measure(reader), own: own, vocabulary: @vocabulary, labeller: @labeller, reader: reader, asker: @asker)
    end

    private

    # @return [Array(Array<MemoryEntity>, Boolean)] the roots in order, and whether the first is this repository's own
    def ordered_roots
      roots = GraphReader.roots
      unknown = @cloud_off - roots.to_set(&:id)
      raise Refused, "refused: --production-cloud-off holds an id that is no Project root" if unknown.any?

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

    # @return [Integer, nil] the first root, in run order, production keeps off the cloud; nil without a
    #   cloud entry in the chain (every batch is the local model's already)
    def probe_root_id(roots)
      return nil unless @options[:cloud_chain]

      roots.find { |root| @cloud_off.include?(root.id) }&.id
    end

    def measure(root, label, pairs, probe:)
      data = GraphReader.load(root, extra_fact_ids: pairs.fact_ids)
      name_rule = NameRule.new(data.members, @vocabulary)
      @asker.start(label)
      first = fact_batches(label, data, name_rule)
      first.each { |prompt, ids| ask(local_copy(prompt), [ label, :probe ], ids, kinds: true, route: :local) } if probe
      entity_batches(label, data, name_rule)
      Run.new(label: label, data: data, copy_cloud: root.cloud_allowed?, prod_cloud: root.cloud_allowed? && !@cloud_off.include?(root.id), probe: probe)
    end

    # Level 0, BATCH_SIZE facts a batch, grouped by entity.
    #
    # @return [Array<Array(Llm::Prompt, Array<Integer>)>] the first PROBE_BATCHES prompts, for the local probe
    def fact_batches(label, data, name_rule)
      first = []
      data.fact_order.each_slice(Config::BATCH_SIZE) do |ids|
        chunks = ids.chunk_while { |a, b| data.facts.fetch(a).entity_id == data.facts.fetch(b).entity_id }.to_a
        groups = chunks.map do |chunk|
          { entity: data.entities.fetch(data.facts.fetch(chunk.first).entity_id).name,
            facts: chunk.map { |id| { id: id, text: data.facts.fetch(id).text } } }
        end
        prompt = Prompts.facts(groups: groups, themes: @labeller.project_themes(label), config: @config)
        first << [ prompt, ids ] if first.size < PROBE_BATCHES
        scope = Llm::Scope.for_entities(chunks.map { |chunk| data.entities.fetch(data.facts.fetch(chunk.first).entity_id) })
        parsed = ask(prompt.scoped(scope), [ label, :facts ], ids, kinds: true)
        @labeller.apply(project: label, target: :fact, ids: ids, parsed: parsed, name_rule: name_rule) if parsed
      end
      first
    end

    # Labels per member, BATCH_SIZE a batch, each with its parent and up to HINT_NEIGHBOURS neighbours.
    def entity_batches(label, data, name_rule)
      data.members.each_slice(Config::BATCH_SIZE) do |entities|
        hinted = {}
        entries = entities.map do |entity|
          near = data.neighbours(entity.id).first(@config.hint_neighbours)
          hinted[entity.id] = near.flat_map { |other_id, *| @labeller.labels_of(:entity, other_id).map(&:key) }.to_set
          neighbours = near.map do |other_id, type, direction|
            { name: data.entities.fetch(other_id).name.to_s, relation: type, direction: direction,
              labels: @labeller.labels_of(:entity, other_id).map(&:label) }
          end
          { id: entity.id, name: entity.name, type: entity.entity_type, description: entity.description,
            parent: data.entities[data.parent_of[entity.id]]&.name, neighbours: neighbours }
        end
        prompt = Prompts.entities(entities: entries, themes: @labeller.project_themes(label), config: @config)
        parsed = ask(prompt.scoped(Llm::Scope.for_entities(entities)), [ label, :entities ], entities.map(&:id), kinds: false)
        @labeller.apply(project: label, target: :entity, ids: entities.map(&:id), parsed: parsed, name_rule: name_rule, hinted: hinted) if parsed
      end
    end

    # The same text with a scope no project allows (unscoped data: Llm::CloudGate refuses it), so the
    # chain's cloud entry refuses these calls, nothing is sent to the cloud, and the next entry, the
    # local model, answers: the copy's gate is off for those calls only, and nothing is written.
    def local_copy(prompt)
      copy = Llm::Prompt.new
      prompt.segments.each { |segment| copy.public_send(segment.kind, segment.text) }
      copy.scoped(Llm::Scope.new(-> { nil }))
    end

    def ask(prompt, tag, ids, kinds:, route: :chain)
      @asker.ask(prompt, tag, route: route) { |text| AnswerParser.parse(text, ids, vocabulary: @vocabulary, config: @config, kinds: kinds) }
    end
  end
end
