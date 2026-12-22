# frozen_string_literal: true

# The facts' FULLTEXT channel (step 6c of docs/plans/done/mariadb-vector-search-plan.md, 1.98.0): a boolean-mode
# prefix match on `index_memory_observations_fulltext (content)`, run only while the
# `search_fulltext_observations_enabled` setting is on. It finds the entities whose active facts hold the
# query's words or word prefixes, in any order ("manifest parcel" finds a fact about "parcel manifests"), and
# ranks each entity by its best-matching fact, as the observation-vector channel ranks by the closest one. Like
# the entity channel (FulltextSearchStrategy) it can't split CamelCase or `_`-joined words and never sees words
# of 1-2 letters. The boolean string comes from FulltextQuery and is bound into one fixed SQL text.
#
#   strategy = ObservationFulltextSearchStrategy.new
#   strategy.search("manifest parcel", limit: 40)                        # => [entity_id, ...] best first
#   strategy.search("manifest parcel", limit: 500, require_all: true)    # every word in one fact
#   strategy.search("dock", limit: 40, perspective: "world", scope: SearchFilter.build(project_id: 7).entity_scope)
class ObservationFulltextSearchStrategy
  # The match, its column that of the index. `?` is the boolean string, bound.
  MATCH_SQL = "MATCH(memory_observations.content) AGAINST(? IN BOOLEAN MODE)"

  def initialize
    @logger = Rails.logger
  end

  # @param query [String] user text
  # @param limit [Integer] the most entity ids returned
  # @param perspective [String, nil] "world" or "experience": only facts of that perspective count
  # @param scope [ActiveRecord::Relation, nil] MemoryEntity relation the facts' entities must belong to
  #   (SearchFilter#entity_scope), joined into the query as the observation-vector channel does
  # @param facts [ActiveRecord::Relation, nil] MemoryObservation relation the facts must be in (SearchFilter#fact_scope)
  # @param require_all [Boolean] true: one fact must hold every word (`+tok*`); false: any word (FulltextQuery)
  # @return [Array<Integer>] entity ids, the entity with the highest-relevance active fact first (then lowest
  #   id); [] when no token is left or the query fails
  def search(query, limit:, perspective: nil, scope: nil, facts: nil, require_all: false)
    against = FulltextQuery.boolean_query(query, require_all: require_all)
    return [] unless against

    relevance = Arel.sql(MATCH_SQL, against)
    observations = MemoryObservation.active.where(relevance)
    observations = observations.where(perspective: perspective) if perspective.present?
    observations = observations.joins(:memory_entity).merge(scope) if scope
    observations = observations.where(id: facts.select(:id)) if facts
    observations.group(:memory_entity_id)
                .order(Arel::Nodes::Descending.new(Arel::Nodes::NamedFunction.new("MAX", [ relevance ])), :memory_entity_id)
                .limit(limit)
                .pluck(:memory_entity_id)
  rescue *ToolError::TIMEOUT_CLASSES
    raise
  rescue StandardError => e
    @logger.error "ObservationFulltextSearchStrategy: #{e.message}"
    []
  end
end
