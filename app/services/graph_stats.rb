# frozen_string_literal: true

# The live graph-health numbers, read by one class instead of three copies: the `get_graph_stats` tool,
# `GET /api/v1/maintenance/stats`, Background jobs' totals line (MaintenanceDashboardSnapshot) and the
# System › Graph stats page. Every method is a read; nothing is cached across instances, and the
# degrees (the costliest read) are computed once per instance.
#
#   stats = GraphStats.new
#   stats.totals          # => { entities: 12, observations: 30, relations: 9, ended_relations: 1, audit_logs: 80 }
#   stats.god_node_count  # => 0
class GraphStats
  # An entity with more relations than this (either end, ended ones included) is a god node.
  GOD_NODE_DEGREE_THRESHOLD = 100
  # How many entities the most connected, god node and recently updated lists hold.
  LIST_SIZE = 10

  # @return [Hash] `{ entities:, observations:, relations:, ended_relations:, audit_logs: }` (Integers;
  #   `relations` counts every row, ended ones too)
  def totals
    {
      entities: MemoryEntity.count,
      observations: MemoryObservation.count,
      relations: MemoryRelation.count,
      ended_relations: MemoryRelation.ended.count,
      audit_logs: AuditLog.count
    }
  end

  # @return [Hash{String => Integer}] entity count per `entity_type`, biggest first
  def entity_type_distribution
    MemoryEntity.group(:entity_type).order("count_all DESC").count
  end

  # @return [Integer] entities with no observation and no relation at either end
  def orphan_count
    MemoryEntity
      .left_joins(:memory_observations)
      .where(memory_observations: { id: nil })
      .where.not(id: MemoryRelation.select(:from_entity_id))
      .where.not(id: MemoryRelation.select(:to_entity_id))
      .count
  end

  # @return [Array<Hash>] the ten entities with the most relations, most first:
  #   `{ id:, name:, entity_type:, relation_count: }`
  def most_connected
    entity_rows(ranked_degrees.first(LIST_SIZE))
  end

  # @return [Array<Hash>] the first ten entities whose degree is above GOD_NODE_DEGREE_THRESHOLD, same shape
  #   as #most_connected
  def god_nodes
    entity_rows(ranked_degrees.select { |_id, count| count > GOD_NODE_DEGREE_THRESHOLD }.first(LIST_SIZE))
  end

  # @return [Integer] how many entities are above GOD_NODE_DEGREE_THRESHOLD (not capped at ten)
  def god_node_count
    ranked_degrees.count { |_id, count| count > GOD_NODE_DEGREE_THRESHOLD }
  end

  # @return [Array<Hash>] the ten entities changed last, newest first:
  #   `{ id:, name:, entity_type:, updated_at: (ISO 8601 String) }`
  def recently_updated
    MemoryEntity
      .order(updated_at: :desc)
      .limit(LIST_SIZE)
      .pluck(:id, :name, :entity_type, :updated_at)
      .map { |id, name, type, at| { id: id, name: name, entity_type: type, updated_at: at.iso8601 } }
  end

  # @return [Hash{String => Hash}] per report type (MaintenanceReport::REPORT_TYPES order) that has a
  #   report, the newest one's `{ created_at: (ISO 8601 String), count: Integer, nil }`
  def latest_maintenance
    MaintenanceReport::REPORT_TYPES.each_with_object({}) do |type, hash|
      report = MaintenanceReport.by_type(type).recent.first
      next unless report

      hash[type] = { created_at: report.created_at.iso8601, count: report.data["count"] }
    end
  end

  # The relations by type, for the Graph stats page (not in the tool or the REST answer).
  #
  # @return [Array<Hash>] `{ relation_type: String, active: Integer, ended: Integer }` per stored type, the
  #   most relations (active plus ended) first, then by name
  def relation_type_counts
    counts = MemoryRelation.group(:relation_type, :status).count
    counts.keys.map(&:first).uniq.map do |type|
      { relation_type: type, active: counts.fetch([ type, MemoryRelation::ACTIVE_STATUS ], 0),
        ended: counts.fetch([ type, MemoryRelation::ENDED_STATUS ], 0) }
    end.sort_by { |row| [ -(row[:active] + row[:ended]), row[:relation_type] ] }
  end

  # The facts by status, for the Graph stats page.
  #
  # @return [Hash{String => Integer}] a count for every value of MemoryObservation::STATUSES, zeros included
  def fact_status_mix
    counts = MemoryObservation.group(:status).count
    MemoryObservation::STATUSES.index_with { |status| counts.fetch(status, 0) }
  end

  # The graph by project, for the Graph stats page: one row per Project root (entity_type Project, no
  # project_id) plus one for the entities of no project that aren't roots. A root belongs to its own
  # project. Three grouped queries, however many projects there are.
  #
  # `active_relations` counts the active relations with at least one end in the project, so a relation
  # between two projects counts in both and the column doesn't add up to the total of active relations.
  #
  # @return [Array<Hash>] `{ id: Integer, nil, name: String, nil, entities:, active_facts:, active_relations: }`
  #   (Integers); the Global row has a nil `id` and `name`. Most entities first, then by name, Global last
  #   among equals
  def per_project
    entities = MemoryEntity.group(project_key).count
    facts = MemoryObservation.active.joins(:memory_entity).group(project_key).count
    relations = relations_per_project
    roots = MemoryEntity.where(entity_type: NodeOperationsStrategy::PROJECT_ENTITY_TYPE, project_id: nil).pluck(:id, :name)
    rows = roots.map { |id, name| project_row(id, name, entities, facts, relations) }
    rows << project_row(nil, nil, entities, facts, relations)
    rows.sort_by { |row| [ -row[:entities], row[:id].nil? ? 1 : 0, row[:name].to_s ] }
  end

  private

  # The project an entity belongs to, as an Arel CASE on `table` (no SQL string, so the type is quoted by
  # the connection): its project_id, or its own id for a Project root; NULL for the rest.
  #
  # @param table [Arel::Table, Arel::Nodes::TableAlias] memory_entities, or an alias of it
  # @return [Arel::Nodes::Case]
  def project_key(table = MemoryEntity.arel_table)
    Arel::Nodes::Case.new
                     .when(table[:project_id].not_eq(nil)).then(table[:project_id])
                     .when(table[:entity_type].eq(NodeOperationsStrategy::PROJECT_ENTITY_TYPE)).then(table[:id])
  end

  # @return [Hash{Integer, nil => Integer}] project id (nil: Global) => active relations with an end in it
  def relations_per_project
    to_entities = MemoryEntity.arel_table.alias("to_entities")
    pairs = MemoryRelation.active
                          .joins(:from_entity)
                          .joins("INNER JOIN memory_entities to_entities ON to_entities.id = memory_relations.to_entity_id")
                          .group(project_key, project_key(to_entities)).count
    pairs.each_with_object(Hash.new(0)) do |((from_project, to_project), count), totals|
      totals[from_project] += count
      totals[to_project] += count unless to_project == from_project
    end
  end

  def project_row(id, name, entities, facts, relations)
    { id: id, name: name, entities: entities.fetch(id, 0), active_facts: facts.fetch(id, 0), active_relations: relations.fetch(id, 0) }
  end

  # @return [Array<Array(Integer, Integer)>] `[entity_id, relation_count]`, most relations first; an
  #   entity counts every relation it is an end of (a self-relation twice)
  def ranked_degrees
    @ranked_degrees ||= begin
      from_counts = MemoryRelation.group(:from_entity_id).count
      to_counts = MemoryRelation.group(:to_entity_id).count
      from_counts.merge(to_counts) { |_id, a, b| a + b }.sort_by { |_id, count| -count }
    end
  end

  def entity_rows(pairs)
    pairs.filter_map do |entity_id, count|
      entity = MemoryEntity.find_by(id: entity_id)
      next unless entity

      { id: entity.id, name: entity.name, entity_type: entity.entity_type, relation_count: count }
    end
  end
end
