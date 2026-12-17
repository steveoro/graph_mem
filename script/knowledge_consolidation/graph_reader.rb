# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Reads one project for the dry run, with SELECTs only: its root and members, their active facts
  # (scan facts kept apart: the pass never labels them, they read their entity's labels), the active
  # `part_of` tree, the other active edges inside the project (the entity pass's hints), and the
  # inactive facts of the review pairs items 6 and 7 re-run (measure-only: they are labelled, and count
  # nowhere else).
  #
  #   data = GraphReader.load(root, extra_fact_ids: Set[12])
  #   data.fact_order     # => [3, 4, …]: the facts to ask, grouped by entity, the entity with the most first
  #   data.neighbours(5)  # => [[9, "governs", "out"], …]
  module GraphReader
    PROJECT_TYPE = NodeOperationsStrategy::PROJECT_ENTITY_TYPE

    # @!attribute id [Integer]
    # @!attribute entity_id [Integer]
    # @!attribute text [String]
    # @!attribute perspective [String, nil]
    # @!attribute source [String, nil]
    # @!attribute active [Boolean] false for a measure-only fact
    Fact = Data.define(:id, :entity_id, :text, :perspective, :source, :active) do
      # @return [Boolean] a project scan's fact (source project_scan…, or the Rails code map's)
      def scan? = GraphReader.scan_source?(source)

      # @return [Boolean] a work-log entry
      def experience? = perspective == "experience"
    end

    # One project's rows. `entities` holds the root and every member, by id; `facts` the facts the pass
    # labels plus the measure-only ones; `scan_facts` the active scan facts.
    Project = Struct.new(:root, :entities, :facts, :scan_facts, :parent_of, :children_of, :edges, keyword_init: true) do
      # @return [Array<MemoryEntity>] the members (never the root), by id: the entities the pass labels
      def members = entities.values.reject { |entity| entity.id == root.id }

      # @return [Hash{Integer => Array<Integer>}] the active facts the pass labels, per entity id, by id
      def own_facts
        @own_facts ||= facts.values.select(&:active).group_by(&:entity_id).transform_values { |list| list.map(&:id).sort }
      end

      # @return [Array<Integer>] active and measure-only facts, grouped by entity, the entity with the
      #   most first (then by id), each entity's facts by id
      def fact_order
        facts.values.group_by(&:entity_id).sort_by { |id, list| [ -list.size, id ] }.flat_map { |_id, list| list.map(&:id).sort }
      end

      # @return [Integer] the active facts the pass labels
      def fact_count = own_facts.values.sum(&:size)

      # @param entity_id [Integer]
      # @return [Array<Integer>] its part_of ancestors, nearest first, below the root (the root left out)
      def ancestors(entity_id)
        chain = []
        seen = Set[entity_id]
        while (parent = parent_of[chain.last || entity_id]) && parent != root.id && seen.add?(parent)
          chain << parent
        end
        chain
      end

      # @param entity_id [Integer]
      # @return [Array<Array(Integer, String, String)>] the entities of this project another active edge
      #   joins to it, once each, by edge id: `[other id, relation type, "out" or "in"]`
      def neighbours(entity_id) = edges.fetch(entity_id, [])
    end

    module_function

    # @param source [String, nil]
    # @return [Boolean]
    def scan_source?(source)
      source.to_s.start_with?("project_scan") || source.to_s == RailsCodeMap::SOURCE
    end

    # @return [Array<MemoryEntity>] every Project root, by id
    def roots
      MemoryEntity.where(entity_type: PROJECT_TYPE, project_id: nil).order(:id).to_a
    end

    # @param root [MemoryEntity] a Project root
    # @param extra_fact_ids [Set<Integer>] inactive facts to load too (measure-only)
    # @return [Project]
    def load(root, extra_fact_ids: Set.new)
      entities = MemoryEntity.where(project_id: root.id).order(:id).to_a.unshift(root).index_by(&:id)
      ids = entities.keys
      columns = %i[id memory_entity_id content perspective source]
      facts = {}
      scan = {}
      MemoryObservation.where(memory_entity_id: ids).active.pluck(*columns).each do |row|
        fact = build(row, true)
        (fact.scan? ? scan : facts)[fact.id] = fact
      end
      unless extra_fact_ids.empty?
        MemoryObservation.where(memory_entity_id: ids, id: extra_fact_ids.to_a).inactive.pluck(*columns).each { |row| facts[row.first] = build(row, false) }
      end
      parent_of = part_of_tree(ids)
      Project.new(root: root, entities: entities, facts: facts, scan_facts: scan, parent_of: parent_of,
                  children_of: parent_of.keys.group_by { |child| parent_of[child] }.transform_values(&:sort), edges: typed_edges(ids))
    end

    def build(row, active)
      id, entity_id, text, perspective, source = row
      Fact.new(id: id, entity_id: entity_id, text: text.to_s, perspective: perspective, source: source, active: active)
    end

    # @return [Hash{Integer => Integer}] each member's parent: its first active part_of inside the project, by id
    def part_of_tree(ids)
      parent_of = {}
      MemoryRelation.active.where(relation_type: "part_of", from_entity_id: ids, to_entity_id: ids).order(:id)
                    .pluck(:from_entity_id, :to_entity_id).each { |child, parent| parent_of[child] ||= parent }
      parent_of
    end

    # @return [Hash{Integer => Array}] per entity, the other ends of its active edges other than part_of
    #   inside the project, once each, by edge id
    def typed_edges(ids)
      edges = Hash.new { |hash, key| hash[key] = [] }
      MemoryRelation.active.where.not(relation_type: "part_of").where(from_entity_id: ids, to_entity_id: ids).order(:id)
                    .pluck(:from_entity_id, :to_entity_id, :relation_type).each do |from, to, type|
        next if from == to

        edges[from] << [ to, type, "out" ] unless edges[from].any? { |other, *| other == to }
        edges[to] << [ from, type, "in" ] unless edges[to].any? { |other, *| other == from }
      end
      edges.default_proc = nil
      edges
    end
    private_class_method :build, :part_of_tree, :typed_edges
  end
end
