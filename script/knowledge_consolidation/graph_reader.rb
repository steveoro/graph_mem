# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Reads one project for the dry run, with SELECTs only: its root and members, their active facts
  # (scan facts kept apart: they never move), the `part_of` tree, and the inactive facts of the review
  # pairs items 9 and 10 re-run (measure-only: they follow their label, and count nowhere else).
  #
  #   data = GraphReader.load(root, extra_fact_ids: Set[12])
  #   data.nodes_over_bar(20) # => [[<MemoryEntity>, [3, 4, …]], …], biggest first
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

    # One project's rows.
    Project = Struct.new(:root, :entities, :facts, :scan_fact_ids, :scan_entity_ids, :parent_of, :children_of, :edge_sources,
                         keyword_init: true) do
      # @return [Hash{Integer => Array<Integer>}] the non-scan active facts per entity id, by id
      def own_facts
        @own_facts ||= facts.values.select(&:active).group_by(&:entity_id).transform_values { |list| list.map(&:id).sort }
      end

      # @param bar [Integer] SPLIT_BAR
      # @return [Array<Array(MemoryEntity, Array<Integer>)>] the entities with more than `bar` own facts,
      #   biggest first (then by id)
      def nodes_over_bar(bar)
        own_facts.select { |_id, ids| ids.size > bar }.sort_by { |id, ids| [ -ids.size, id ] }.map { |id, ids| [ entities.fetch(id), ids ] }
      end

      # @param bar [Integer] SPLIT_BAR
      # @return [Array<Integer>] the non-scan active facts of the entities at or under the bar, by id
      def facts_under_bar(bar)
        own_facts.values.select { |ids| ids.size <= bar }.flatten.sort
      end

      # @param entity_id [Integer]
      # @return [Array<Integer>] the measure-only facts the entity holds
      def measure_only(entity_id)
        facts.values.reject(&:active).select { |fact| fact.entity_id == entity_id }.map(&:id).sort
      end

      # @return [Integer] non-scan active facts
      def fact_count = own_facts.values.sum(&:size)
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
      rows = MemoryObservation.where(memory_entity_id: ids).active
                              .pluck(:id, :memory_entity_id, :content, :perspective, :source)
      extra = extra_fact_ids.empty? ? [] : MemoryObservation.where(memory_entity_id: ids, id: extra_fact_ids.to_a).inactive
                                                                .pluck(:id, :memory_entity_id, :content, :perspective, :source)
      facts = {}
      scan = []
      rows.each { |row| (fact = build(row, true)).scan? ? scan << fact : facts[fact.id] = fact }
      extra.each { |row| facts[row.first] = build(row, false) }
      parent_of, edge_sources = part_of_tree(ids)
      nested_projects(root).each do |nested|
        entities[nested.id] ||= nested
        parent_of[nested.id] ||= root.id
      end
      Project.new(root: root, entities: entities, facts: facts, scan_fact_ids: scan.map(&:id).sort,
                  scan_entity_ids: scan.to_set(&:entity_id), parent_of: parent_of,
                  children_of: parent_of.keys.group_by { |child| parent_of[child] }.transform_values(&:sort), edge_sources: edge_sources)
    end

    def build(row, active)
      id, entity_id, text, perspective, source = row
      Fact.new(id: id, entity_id: entity_id, text: text.to_s, perspective: perspective, source: source, active: active)
    end

    # @return [Array(Hash{Integer => Integer}, Hash{Integer => String})] each member's parent (its
    #   first active part_of inside the project, by id) and that edge's `source` property
    def part_of_tree(ids)
      parent_of = {}
      sources = {}
      MemoryRelation.active.where(relation_type: "part_of", from_entity_id: ids, to_entity_id: ids).order(:id)
                    .pluck(:from_entity_id, :to_entity_id, :properties).each do |child, parent, properties|
        next if parent_of.key?(child)

        parent_of[child] = parent
        sources[child] = (properties.is_a?(Hash) ? properties : {})["source"].to_s
      end
      [ parent_of, sources ]
    end
    # @return [Array<MemoryEntity>] the Project entities a part_of joins to the root: each is its own
    #   scope (ProjectMembership leaves it no project_id), so only placement's exclusion counts them
    def nested_projects(root)
      parents = MemoryRelation.active.where(relation_type: "part_of", to_entity_id: root.id).select(:from_entity_id)
      MemoryEntity.where(entity_type: PROJECT_TYPE, id: parents).where.not(id: root.id).order(:id).to_a
    end
    private_class_method :build, :part_of_tree, :nested_projects
  end
end
