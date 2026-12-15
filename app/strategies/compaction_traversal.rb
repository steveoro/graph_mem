# frozen_string_literal: true

# Builds deterministic entity ID lists for dream-state compaction phases.
class CompactionTraversal
  CHILD_RELATION_TYPES = OrphanMatchingStrategy::CHILD_RELATION_TYPES

  PHASES = CompactionRun::PHASES
  # The entity phases whose list (#entity_ids_for_phase) is in ascending id order. A run whose cursor
  # entity is gone resumes one of these after the cursor's id; any other phase, tree_walk's
  # breadth-first list or one added later, starts over instead, and goes back after an auto-merge
  # (DreamStateCompactor#cursor_start_index, #rewind_cursor!). Add a phase only if its list is sorted.
  ID_SORTED_PHASES = %w[orphans relationship_discovery].freeze

  # @param phase [String, Symbol, nil] a run's phase
  # @return [Boolean] true when the phase's list is in ascending id order (ID_SORTED_PHASES)
  def self.id_sorted?(phase) = ID_SORTED_PHASES.include?(phase.to_s)

  # @param phase [String] one of PHASES
  # @return [Array<Integer>] the entity ids the phase visits, in order; [] for `relation_types`,
  #   which walks relation ids (DreamStateCompactor::RelationTypesPhase)
  def entity_ids_for_phase(phase)
    case phase
    when "orphans"
      orphan_ids
    when "tree_walk"
      tree_walk_ids
    when "relationship_discovery"
      relationship_discovery_ids
    else
      []
    end
  end

  def next_phase_after(phase)
    idx = PHASES.index(phase)
    return nil unless idx

    PHASES[idx + 1]
  end

  private

  def orphan_ids
    OrphanMatchingStrategy.new.orphan_nodes.pluck(:id).sort
  end

  # Breadth-first walk from the Project roots (ordered by id) down the child edges, then the
  # non-Project entities the walk didn't reach (ordered by id). The child edges come from one
  # query, grouped by parent in memory. A run still asks for this list on every batch, so a phase
  # costs O(N + E) per batch, N × O(N + E) in all; what's gone is the query per visited entity,
  # which made each batch cost N queries. The order is the
  # cursor's contract (a run resumes at `cursor_entity_id`'s index in this list, which isn't in id
  # order: tree_walk is not in ID_SORTED_PHASES): the children of
  # a parent are in `from_entity_id` order, a child with two child-type edges to one parent is
  # queued twice (the second visit is skipped), and the first visit of an entity wins. Edges are
  # read whatever their status, as before.
  def tree_walk_ids
    ids = []
    visited = Set.new
    queue = MemoryEntity.where(entity_type: "Project").order(:id).pluck(:id)
    children = child_ids_by_parent

    until queue.empty?
      entity_id = queue.shift
      next if visited.include?(entity_id)

      visited.add(entity_id)
      ids << entity_id
      queue.concat(children.fetch(entity_id, []))
    end

    disconnected_non_project_ids = MemoryEntity
      .where.not(entity_type: NodeOperationsStrategy::PROJECT_ENTITY_TYPE)
      .where.not(id: visited)
      .order(:id)
      .pluck(:id)

    ids.concat(disconnected_non_project_ids)
  end

  # @return [Hash{Integer => Array<Integer>}] parent id => its children's ids, ascending (a child
  #   repeats once per edge)
  def child_ids_by_parent
    MemoryRelation
      .where(relation_type: CHILD_RELATION_TYPES)
      .pluck(:to_entity_id, :from_entity_id)
      .group_by(&:first)
      .transform_values { |pairs| pairs.map(&:last).sort }
  end

  def relationship_discovery_ids
    MemoryEntity.where.not(entity_type: NodeOperationsStrategy::PROJECT_ENTITY_TYPE).order(:id).pluck(:id)
  end
end
