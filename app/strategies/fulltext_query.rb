# frozen_string_literal: true

# The boolean-mode string of a FULLTEXT search, built from user text: shared by the entity channel
# (FulltextSearchStrategy, step 6b of docs/plans/done/mariadb-vector-search-plan.md) and the facts' channel
# (ObservationFulltextSearchStrategy, step 6c).
#
# Only word characters survive: the text is cut at MAX_INPUT_LENGTH (invalid bytes become spaces) and split on
# anything that isn't a word character, which drops every boolean operator (`+ - < > ( ) ~ * " @`). The tokens
# of MIN_TOKEN_LENGTH to MAX_TOKEN_LENGTH characters that aren't stopwords are kept, at most MAX_TOKENS of them,
# each followed by `*`. The caller binds the string into a fixed SQL text. No token left, no query.
#
#   FulltextQuery.boolean_query("order serv")                    # => "order* serv*"
#   FulltextQuery.boolean_query("order serv", require_all: true) # => "+order* +serv*"
#   FulltextQuery.boolean_query("+a -b (c)")                     # => nil
module FulltextQuery
  # InnoDB's innodb_ft_min_token_size and innodb_ft_max_token_size defaults: shorter or longer words
  # are not in the index.
  MIN_TOKEN_LENGTH = 3
  MAX_TOKEN_LENGTH = 84
  MAX_TOKENS = 8
  MAX_INPUT_LENGTH = 1_000
  # InnoDB's default stopword list (INFORMATION_SCHEMA.INNODB_FT_DEFAULT_STOPWORD), the words of 3 or more
  # letters. They are not indexed, so a required one (`+the*`) would match nothing.
  STOPWORDS = %w[about are com for from how that the this und was what when where who will with www].to_set.freeze

  module_function

  # @param query [String, nil] user text
  # @return [Array<String>] the kept tokens, downcased, unique, in query order (at most MAX_TOKENS)
  def tokens(query)
    query.to_s[0, MAX_INPUT_LENGTH].scrub(" ").downcase.scan(/[[:word:]]+/).select do |token|
      token.length.between?(MIN_TOKEN_LENGTH, MAX_TOKEN_LENGTH) && token.match?(/[[:alnum:]]/) && !STOPWORDS.include?(token)
    end.uniq.first(MAX_TOKENS)
  end

  # @param query [String, nil] user text
  # @param require_all [Boolean] true: every token must match (`+tok*`); false: any (ranked by how many)
  # @return [String, nil] the boolean-mode string, nil when no token is left
  def boolean_query(query, require_all: false)
    tokens = tokens(query)
    return if tokens.empty?

    tokens.map { |token| "#{'+' if require_all}#{token}*" }.join(" ")
  end
end
