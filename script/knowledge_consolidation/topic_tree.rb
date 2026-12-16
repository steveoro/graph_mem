# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The dry run's Level 1 (plan item 3), in memory: a node's facts grouped by the label of their path at
  # the node's level, each group sent to a target (a Topic child with the same label once mapped onto
  # the vocabulary, or a knowledge child whose name has the label's key; else a Topic child within
  # TOPIC_REUSE_DISTANCE; else a new Topic for a group of MIN_TOPIC_FACTS), no split without progress
  # (one target only), and each Topic over SPLIT_BAR split again from the next label, down to
  # MAX_TOPIC_DEPTH levels. A Topic over the bar that its stored paths can't split is asked again
  # (Level 0 of its own, through `reasker`), once.
  #
  # Only active facts decide; a measure-only fact (an inactive fact of a review pair) follows its
  # label to a target of the same key, else stays.
  #
  #   tree = TopicTree.new(config: config, vocabulary: vocabulary, embedder: embedder, facts: data.facts,
  #                        answers: answers, knowledge: ->(entity_id) { [[hub, "convention"]] }, reasker: ->(topic, ids) { {} })
  #   tree.split!(entity, own_fact_ids)
  #   tree.holder_of(fact_id).name # => "SynthApp Conventions › testing"
  class TopicTree
    # A node of the tree: a real entity (`entity` set) or a Topic the pass would create.
    Node = Struct.new(:id, :entity, :label, :label_key, :parent, :level, :top, :children, :facts, keyword_init: true) do
      def topic? = entity.nil?

      # @return [String] the full path name: the split node's name, then each label (plan item 1)
      def name = topic? ? "#{parent.name}#{Vocabulary::PATH_SEPARATOR}#{label}" : entity.name.to_s

      # @return [String] the labels from the first Topic down ("testing › factory"), what prompts carry
      def label_path = topic? ? [ parent.label_path, label ].reject(&:empty?).join(Vocabulary::PATH_SEPARATOR) : ""

      # @return [Array<Node>] the Topics above, nearest first (the split node not included)
      def topic_ancestors
        list = []
        node = parent
        while node&.topic?
          list << node
          node = node.parent
        end
        list
      end
    end

    # Reuse counts of one split node (item 4): label groups after the first, matched by name, and the
    # nearest Topic child's distance at the item's three distances.
    REUSE_DISTANCES = [ 0.10, 0.15, 0.20 ].freeze

    # @return [Array<Node>] every Topic, in creation order
    attr_reader :topics

    # @return [Hash{Integer => Symbol}] per fact of a node first split: how it left the node
    #   (:new, :name, :knowledge, :embedding) or :stays
    attr_reader :first_moves

    # @return [Hash{Integer => Hash}] per split node's id: item 4's counts
    attr_reader :reuse

    # @return [Hash{Symbol => Array<Node>}] Topics left over the bar: :depth_limit, :no_progress, :not_asked
    attr_reader :over_bar

    # @return [Array<Node>] the Topics asked again
    attr_reader :reasked

    # @return [Array<Node>] split nodes over the bar left whole: their labels give one target at most
    attr_reader :unsplit

    # @param config [Config]
    # @param vocabulary [Vocabulary]
    # @param embedder [Embedder]
    # @param facts [Hash{Integer => GraphReader::Fact}]
    # @param answers [Hash{Integer => Hash}] Level 0's `{ path:, kind: }` per fact
    # @param knowledge [#call] entity id → `[[MemoryEntity, name key], …]`, its knowledge children
    # @param reasker [#call] (topic, fact ids) → `{ fact id => path }` (empty when not asked)
    def initialize(config:, vocabulary:, embedder:, facts:, answers:, knowledge:, reasker:)
      @config = config
      @vocabulary = vocabulary
      @embedder = embedder
      @facts = facts
      @answers = answers
      @knowledge = knowledge
      @reasker = reasker
      @nodes = {}
      @topics = []
      @holders = {}
      @cursor = {}
      @first_moves = {}
      @reuse = Hash.new { |hash, id| hash[id] = { groups: 0, name: 0, no_vector: 0, **REUSE_DISTANCES.to_h { |d| [ d, 0 ] } } }
      @over_bar = { depth_limit: [], no_progress: [], not_asked: [] }
      @reasked = []
      @unsplit = []
      @sequence = 0
    end

    # @param entity [MemoryEntity]
    # @return [Node] the entity's node (one per entity)
    def node_for(entity)
      @nodes[entity.id] ||= Node.new(id: entity.id, entity: entity, label: nil, label_key: nil, parent: nil, level: 0, top: nil,
                                     children: [], facts: [])
    end

    # @param fact_id [Integer]
    # @return [Node, nil] where the dry run left the fact; nil for a fact no split touched
    def holder_of(fact_id) = @holders[fact_id]

    # Splits a node over the bar from its facts' stored paths.
    #
    # @param entity [MemoryEntity]
    # @param fact_ids [Array<Integer>] its own facts (and measure-only ones)
    # @return [Node]
    def split!(entity, fact_ids)
      node = node_for(entity)
      node.facts |= fact_ids
      fact_ids.each do |id|
        @holders[id] = node
        @cursor[id] = 0
        @first_moves[id] = :stays if @facts[id]&.active
      end
      split(node, fact_ids)
      node
    end

    # @param node [Node] a split node
    # @return [Array<Node>] its Topics, at any depth
    def topics_under(node) = @topics.select { |topic| topic.top.equal?(node) }

    # @param node [Node]
    # @return [Integer] its active facts
    def active_count(node) = node.facts.count { |id| @facts[id]&.active }

    # @param id [Integer] a fact
    # @return [Array<String>, nil] its current path (a Topic asked again replaces it)
    def path_of(id)
      return @paths[id] if @paths&.key?(id)

      @answers.dig(id, :path)
    end

    private

    def split(holder, fact_ids, asked_again: false)
      active, follow = fact_ids.partition { |id| @facts[id]&.active }
      groups = active.group_by { |id| key_at(id) }
      groups.delete(nil)
      plan = plan_targets(holder, groups)
      return no_progress(holder, fact_ids, asked_again) if plan.filter_map { |entry| entry[:target] }.uniq.size <= 1

      commit(holder, plan, follow)
      plan.filter_map { |entry| entry[:target] }.uniq.select(&:topic?).each { |topic| descend(topic) if over?(topic) }
    end

    def no_progress(holder, fact_ids, asked_again)
      return @unsplit << holder unless holder.topic?
      return unless over?(holder)
      return ask_again(holder, fact_ids) unless asked_again

      @over_bar[:no_progress] << holder
    end

    def descend(topic)
      return @over_bar[:depth_limit] << topic if topic.level >= @config.max_topic_depth

      split(topic, topic.facts.dup)
    end

    # A Topic over the bar that its stored paths don't split: its facts get a Level 0 answer of their own.
    def ask_again(topic, fact_ids)
      paths = @reasker.call(topic, fact_ids)
      return @over_bar[:not_asked] << topic if paths.blank?

      @reasked << topic
      @paths ||= {}
      fact_ids.each do |id|
        @paths[id] = paths[id]
        @cursor[id] = 0
      end
      split(topic, fact_ids, asked_again: true)
    end

    def over?(node) = active_count(node) > @config.split_bar

    def label_at(id)
      path = path_of(id)
      path && path[@cursor[id].to_i]
    end

    def key_at(id)
      label = label_at(id)
      label && Vocabulary.key(label)
    end

    # @return [Array<Hash>] per label group, biggest first: `key`, `ids`, `mapping`, `target` (a Node,
    #   or nil), `how`
    def plan_targets(holder, groups)
      planned = holder.children.dup
      reuse = @reuse[(holder.top || holder).id]
      groups.sort_by { |key, ids| [ -ids.size, key ] }.map do |key, ids|
        mapping = @vocabulary.map(ids.map { |id| label_at(id) }.tally.max_by { |label, count| [ count, label ] }.first)
        compared = planned.any?(&:topic?)
        target, how = by_name(holder, planned, mapping)
        target, how = by_embedding(holder, planned, mapping, compared ? reuse : nil) unless target
        if !target && ids.size >= @config.min_topic_facts
          target = new_topic(holder, mapping)
          planned << target
          how = :new
        end
        reuse[:groups] += 1 if compared
        reuse[:name] += 1 if compared && how == :name
        { key: key, ids: ids, mapping: mapping, target: target, how: how || :too_few }
      end
    end

    def by_name(holder, planned, mapping)
      topic = planned.find { |child| child.topic? && child.label_key == mapping.form_key }
      return [ topic, :name ] if topic
      return nil if holder.topic?

      keys = [ mapping.form_key, mapping.key ]
      entity, = @knowledge.call(holder.entity.id).find { |_child, name_key| keys.include?(name_key) }
      entity && [ node_for(entity), :knowledge ]
    end

    def by_embedding(holder, planned, mapping, reuse)
      text = "#{holder.name}#{Vocabulary::PATH_SEPARATOR}#{mapping.form}"
      nearest = planned.select(&:topic?).filter_map do |child|
        distance = @embedder.distance(text, "#{holder.name}#{Vocabulary::PATH_SEPARATOR}#{child.label}")
        distance && [ child, distance ]
      end.min_by { |child, distance| [ distance, child.id ] }
      count_reuse(reuse, nearest&.last) if reuse
      nearest && nearest.last <= @config.topic_reuse_distance ? [ nearest.first, :embedding ] : nil
    end

    def count_reuse(reuse, distance)
      return reuse[:no_vector] += 1 if distance.nil?

      REUSE_DISTANCES.each { |limit| reuse[limit] += 1 if distance <= limit }
    end

    # A Topic planned, not yet attached: it joins the tree only when the split makes progress.
    def new_topic(holder, mapping)
      @sequence += 1
      Node.new(id: -@sequence, entity: nil, label: mapping.form, label_key: mapping.form_key, parent: holder, level: holder.level + 1,
               top: holder.top || holder, children: [], facts: [])
    end

    def commit(holder, plan, follow)
      targets_by_key = {}
      plan.each do |entry|
        target = entry[:target]
        next unless target

        attach(holder, target)
        targets_by_key[entry[:key]] = target
        targets_by_key[entry[:mapping].form_key] ||= target
        entry[:ids].each { |id| move(id, holder, target, entry[:how]) }
      end
      follow.each do |id|
        key = key_at(id)
        target = key && (targets_by_key[key] || targets_by_key[@vocabulary.map(label_at(id)).form_key])
        move(id, holder, target, nil) if target
      end
    end

    def attach(holder, target)
      return unless target.topic? && !holder.children.include?(target)

      holder.children << target
      @topics << target
    end

    def move(id, holder, target, how)
      holder.facts.delete(id)
      target.facts << id
      @holders[id] = target
      @cursor[id] = @cursor[id].to_i + 1
      @first_moves[id] = how if how && holder.level.zero? && !holder.topic? && @first_moves[id] == :stays
    end
  end
end
