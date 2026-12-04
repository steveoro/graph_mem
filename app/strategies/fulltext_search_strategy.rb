# frozen_string_literal: true

# The FULLTEXT channel of entity search (step 6b of docs/plans/done/mariadb-vector-search-plan.md, 1.98.0): a
# boolean-mode prefix match on the existing `index_memory_entities_fulltext (name, aliases)`, run only when
# the `search_fulltext_enabled` setting is on. It finds words and word prefixes in any order ("order serv"
# finds "Synth Order Service"); it can't split CamelCase or `_`-joined names (one token each to the index)
# and never sees words of 1-2 letters, so it is fused with the `LIKE` matching, never in its place.
#
# The query string is built from user text by FulltextQuery (shared with the facts' channel,
# ObservationFulltextSearchStrategy): only word characters survive, and it is a bound parameter of a fixed SQL
# text. No token left, no query.
#
#   FulltextSearchStrategy.boolean_query("order serv")                  # => "order* serv*"
#   FulltextSearchStrategy.boolean_query("order serv", require_all: true) # => "+order* +serv*"
#   FulltextSearchStrategy.boolean_query("+a -b (c)")                     # => nil
#   FulltextSearchStrategy.new.search("order serv", limit: 40)            # => [entity_id, ...] best first
class FulltextSearchStrategy
  # The match, its columns those of the index. `?` is the boolean string, bound.
  MATCH_SQL = "MATCH(memory_entities.name, memory_entities.aliases) AGAINST(? IN BOOLEAN MODE)"
  # FulltextQuery's limits and stopwords, as FulltextSearchStrategy::MAX_TOKENS and so on.
  include FulltextQuery

  class << self
    # @see FulltextQuery.tokens
    delegate :tokens, :boolean_query, to: FulltextQuery
  end

  def initialize
    @logger = Rails.logger
  end

  # @param query [String] user text
  # @param limit [Integer] the most ids returned
  # @param scope [ActiveRecord::Relation, nil] MemoryEntity relation the entities must belong to
  #   (SearchFilter#entity_scope), applied in the query
  # @param require_all [Boolean] see .boolean_query
  # @return [Array<Integer>] entity ids, highest relevance first (then lowest id); [] when no token is
  #   left or the query fails
  def search(query, limit:, scope: nil, require_all: false)
    against = self.class.boolean_query(query, require_all: require_all)
    return [] unless against

    relevance = Arel.sql(MATCH_SQL, against)
    entities = MemoryEntity.where(relevance)
    entities = entities.and(scope) if scope
    entities.order(Arel::Nodes::Descending.new(relevance), :id).limit(limit).pluck(:id)
  rescue *ToolError::TIMEOUT_CLASSES
    raise
  rescue StandardError => e
    @logger.error "FulltextSearchStrategy: #{e.message}"
    []
  end
end
