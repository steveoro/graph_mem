# frozen_string_literal: true

# Deterministic temporal search channel for hybrid recall.
#
# Ranks entities by how many active observations fall inside the requested
# TemporalWindow — the observation-level predicate (occurred window for dated
# facts, retention time for undated ones) lives in TemporalWindow so the SQL and
# Ruby-side checks cannot drift apart.
class TemporalSearchStrategy
  # @param window [TemporalWindow]
  # @param limit [Integer, nil] max entities returned; nil = no LIMIT (callers
  #   that need the complete candidate list, e.g. temporal-only pagination)
  # @param entity_ids [Array<Integer>, nil] optional scope — when given the SQL
  #   only counts observations of these entities (scope applied inside the query,
  #   not after the global top-N). `nil` means unscoped; an empty array is an
  #   explicit "no candidates" and returns nothing (never the whole graph).
  # @param scope [ActiveRecord::Relation, nil] MemoryEntity relation the entities must belong to
  #   (SearchFilter#entity_scope), applied in the query
  # @param facts [ActiveRecord::Relation, nil] MemoryObservation relation the counted facts must be in
  #   (SearchFilter#fact_scope)
  # @return [Array<Integer>] entity ids ordered by in-window observation count
  def search(window, limit: 50, entity_ids: nil, perspective: nil, scope: nil, facts: nil)
    return [] if entity_ids && entity_ids.empty?

    sql, binds = window.observation_predicate
    observations = MemoryObservation.active.where(sql, **binds)
    observations = observations.where(memory_entity_id: entity_ids) if entity_ids
    observations = observations.where(memory_entity_id: scope.select(:id)) if scope
    observations = observations.where(id: facts.select(:id)) if facts
    observations = observations.where(perspective: perspective) if perspective.present?

    observations = observations
      .group(:memory_entity_id)
      .order(Arel.sql("COUNT(*) DESC, memory_entity_id ASC"))
    observations = observations.limit(limit) if limit
    observations.pluck(:memory_entity_id)
  end
end
