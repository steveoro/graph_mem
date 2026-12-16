# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The dry run's re-parenting (plan item 4): the root's direct children, less the excluded ones, get a
  # topic path in batches of BATCH_SIZE; each moves under the deepest root Topic its path reaches (by
  # label, once mapped onto the vocabulary), or under a new root Topic when MIN_TOPIC_FACTS entities and
  # root facts left in place share its first label; else it stays under the root. Nothing moves: the
  # result is counts and rows.
  #
  #   result = Placement.new(config: config, vocabulary: vocabulary, tree: tree, data: data, ask: asker_block).call
  #   result.counts[:to_existing] # => 4
  class Placement
    EXCLUSIONS = %i[code_map_or_scan dependency nested_project conventions].freeze

    # @!attribute entity [MemoryEntity]
    # @!attribute reason [Symbol, nil] an EXCLUSIONS reason
    # @!attribute path [Array<String>, nil] the answer's labels
    # @!attribute target [String, nil] the root Topic's name it would move under
    # @!attribute level [Integer, nil] that Topic's level (1 for a root Topic)
    # @!attribute how [Symbol] :excluded, :to_existing, :to_new, :no_path, :alone or :not_answered
    Row = Struct.new(:entity, :reason, :path, :target, :level, :how, keyword_init: true) do
      # @param values [Hash] attributes to set
      # @return [self]
      def assign(**values)
        values.each { |name, value| self[name] = value }
        self
      end
    end

    # @!attribute rows [Array<Row>] one per direct child of the root
    # @!attribute counts [Hash{Symbol => Integer}]
    # @!attribute new_topics [Hash{String => Boolean}] each new root Topic's label, and whether only entities hold it
    Result = Data.define(:rows, :counts, :new_topics)

    # @param config [Config]
    # @param vocabulary [Vocabulary]
    # @param tree [TopicTree]
    # @param data [GraphReader::Project]
    # @param ask [#call] (entities, topics text) → `{ entity id => path or nil }` for the answered ones
    def initialize(config:, vocabulary:, tree:, data:, ask:)
      @config = config
      @vocabulary = vocabulary
      @tree = tree
      @data = data
      @ask = ask
      @root = data.root
      @root_node = tree.node_for(@root)
    end

    # @return [Result]
    def call
      rows = Array(@data.children_of[@root.id]).map { |id| Row.new(entity: @data.entities.fetch(id), reason: exclusion(id)) }
      rows.each { |row| row.how = :excluded if row.reason }
      eligible = rows.reject(&:reason)
      paths = eligible.each_slice(Config::BATCH_SIZE).each_with_object({}) do |batch, found|
        found.merge!(@ask.call(batch.map(&:entity), topics_text))
      end
      eligible.each { |row| place(row, paths) }
      new_topics = settle_new(eligible)
      Result.new(rows: rows, counts: counts(rows, eligible, new_topics), new_topics: new_topics)
    end

    # @return [String] the root's Topics with their facts, biggest first, and their sub-topics
    #   ("deployment (12): backup; security (5)"); "" when there is none
    def topics_text
      @root_node.children.sort_by { |topic| [ -@tree.active_count(topic), topic.label ] }.map do |topic|
        subs = topic.children.map(&:label)
        "#{topic.label} (#{@tree.active_count(topic)})#{subs.any? ? ": #{subs.join(', ')}" : ''}"
      end.join("; ")
    end

    private

    def exclusion(id)
      entity = @data.entities.fetch(id)
      return :code_map_or_scan if scanned?(id)
      return :dependency if dependency_types.entity?(entity)
      return :nested_project if entity.entity_type == GraphReader::PROJECT_TYPE
      return :conventions if entity.name.to_s.casecmp?("#{@root.name} Conventions")

      nil
    end

    def scanned?(id)
      @data.scan_entity_ids.include?(id) || @data.edge_sources[id].to_s.start_with?("project_scan")
    end

    def dependency_types = (@dependency_types ||= DependencyLikeTypes.current)

    def place(row, paths)
      return row.how = :not_answered unless paths.key?(row.entity.id)

      row.path = paths[row.entity.id]
      return row.how = :no_path if row.path.blank?

      node = @root_node
      row.path.each do |label|
        child = node.children.find { |topic| topic.label_key == @vocabulary.map(label).form_key }
        break unless child

        node = child
      end
      return row.how = :pending if node.equal?(@root_node)

      row.target = node.name
      row.level = node.level
      row.how = :to_existing
    end

    # A first label no root Topic has: a new root Topic when MIN_TOPIC_FACTS entities and root facts left
    # in place share it, else the entities stay under the root.
    def settle_new(eligible)
      pending = eligible.select { |row| row.how == :pending }.group_by { |row| @vocabulary.map(row.path.first).form_key }
      left = @root_node.facts.filter_map { |id| (path = @tree.path_of(id)) && @data.facts[id]&.active && @vocabulary.map(path.first).form_key }.tally
      pending.each_with_object({}) do |(key, rows), topics|
        facts = left.fetch(key, 0)
        if rows.size + facts >= @config.min_topic_facts
          label = @vocabulary.map(rows.first.path.first).form
          topics[label] = facts.zero?
          rows.each { |row| row.assign(target: "#{@root.name}#{Vocabulary::PATH_SEPARATOR}#{label}", level: 1, how: :to_new) }
        else
          rows.each { |row| row.how = :alone }
        end
      end
    end

    def counts(rows, eligible, new_topics)
      moved = eligible.select { |row| %i[to_existing to_new].include?(row.how) }
      found = EXCLUSIONS.to_h { |reason| [ reason, rows.count { |row| row.reason == reason } ] }
      found.merge(rows.map(&:how).tally.slice(:to_existing, :to_new, :no_path, :alone, :not_answered))
           .merge(children: rows.size, eligible: eligible.size, answered: eligible.count { |row| row.how != :not_answered },
                  new_root_topics: new_topics.size, entity_only_topics: new_topics.count { |_label, only| only },
                  moved: moved.size, moved_along: moved.sum { |row| descendants(row.entity.id).size },
                  depth_before: depths.values.max.to_i, depth_after: depth_after(moved))
    end

    def descendants(id)
      Array(@data.children_of[id]).flat_map { |child| [ child, *descendants(child) ] }
    end

    # @return [Hash{Integer => Integer}] each entity's depth under the root (the root is 0)
    def depths
      @depths ||= begin
        found = { @root.id => 0 }
        queue = [ @root.id ]
        until queue.empty?
          id = queue.shift
          Array(@data.children_of[id]).each do |child|
            next if found.key?(child)

            found[child] = found[id] + 1
            queue << child
          end
        end
        found
      end
    end

    # The deepest entity once the moved ones sit under their Topic: a Topic at level n puts the entity at n + 1.
    def depth_after(moved)
      shifted = depths.dup
      moved.each do |row|
        shift = row.level + 1 - depths.fetch(row.entity.id, 1)
        [ row.entity.id, *descendants(row.entity.id) ].each { |id| shifted[id] = depths.fetch(id, 1) + shift }
      end
      shifted.values.max.to_i
    end
  end
end
