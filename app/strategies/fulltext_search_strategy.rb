# frozen_string_literal: true

# The FULLTEXT channel of entity search (step 6b of docs/plans/mariadb-vector-search-plan.md, 1.98.0): a
# boolean-mode prefix match on the existing `index_memory_entities_fulltext (name, aliases)`, run only when
# the `search_fulltext_enabled` setting is on. It finds words and word prefixes in any order ("order serv"
# finds "Synth Order Service"); it can't split CamelCase or `_`-joined names (one token each to the index)
# and never sees words of 1-2 letters, so it is fused with the `LIKE` matching, never in its place.
#
# The query string is built from user text, so only word characters survive: the text is cut at
# MAX_INPUT_LENGTH (invalid bytes become spaces) and split on anything that isn't a word character, which
# drops every boolean operator (`+ - < > ( ) ~ * " @`). The tokens of MIN_TOKEN_LENGTH to MAX_TOKEN_LENGTH
# characters that aren't stopwords are kept, at most MAX_TOKENS of them, each followed by `*`. The string is
# a bound parameter of a fixed SQL text. No token left, no query.
#
#   FulltextSearchStrategy.boolean_query("order serv")                  # => "order* serv*"
#   FulltextSearchStrategy.boolean_query("order serv", require_all: true) # => "+order* +serv*"
#   FulltextSearchStrategy.boolean_query("+a -b (c)")                     # => nil
#   FulltextSearchStrategy.new.search("order serv", limit: 40)            # => [entity_id, ...] best first
class FulltextSearchStrategy
  # The match, its columns those of the index. `?` is the boolean string, bound.
  MATCH_SQL = "MATCH(memory_entities.name, memory_entities.aliases) AGAINST(? IN BOOLEAN MODE)"
  # InnoDB's innodb_ft_min_token_size and innodb_ft_max_token_size defaults: shorter or longer words
  # are not in the index.
  MIN_TOKEN_LENGTH = 3
  MAX_TOKEN_LENGTH = 84
  MAX_TOKENS = 8
  MAX_INPUT_LENGTH = 1_000
  # InnoDB's default stopword list (INFORMATION_SCHEMA.INNODB_FT_DEFAULT_STOPWORD), the words of 3 or more
  # letters. They are not indexed, so a required one (`+the*`) would match nothing.
  STOPWORDS = %w[about are com for from how that the this und was what when where who will with www].to_set.freeze

  # @param query [String, nil] user text
  # @return [Array<String>] the kept tokens, downcased, unique, in query order (at most MAX_TOKENS)
  def self.tokens(query)
    query.to_s[0, MAX_INPUT_LENGTH].scrub(" ").downcase.scan(/[[:word:]]+/).select do |token|
      token.length.between?(MIN_TOKEN_LENGTH, MAX_TOKEN_LENGTH) && token.match?(/[[:alnum:]]/) && !STOPWORDS.include?(token)
    end.uniq.first(MAX_TOKENS)
  end

  # @param query [String, nil] user text
  # @param require_all [Boolean] true: every token must match (`+tok*`); false: any (ranked by how many)
  # @return [String, nil] the boolean-mode string, nil when no token is left
  def self.boolean_query(query, require_all: false)
    tokens = tokens(query)
    return if tokens.empty?

    tokens.map { |token| "#{'+' if require_all}#{token}*" }.join(" ")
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
