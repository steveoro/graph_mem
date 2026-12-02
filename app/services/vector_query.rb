# frozen_string_literal: true

# The query vector of a vector-distance query, as the search channels send it (1.98.0, step 2 of
# docs/plans/mariadb-vector-search-plan.md): a binary literal of the packed float32 vector, as
# MariaDB stores it. A `VEC_FromText('<text>')` that no HAVING references is parsed again for every
# row the query reads (about 40-130 µs a row for 768 floats); the binary literal is parsed once, and
# it is the same float32 vector VEC_FromText builds from the same floats, so the distances are the
# same (spec/db/vector_search_exact_identity_spec.rb).
#
#   VectorQuery.literal([1.0, -2.5, 0]) # => "x'0000803f000020c000000000'"
module VectorQuery
  module_function

  # @param vector [Array<Numeric>] the query vector
  # @return [String] an SQL hex literal of the packed float32 vector, "x'…'" (hex digits only)
  # @raise [TypeError] an element that isn't a number
  def literal(vector)
    "x'#{vector.pack('e*').unpack1('H*')}'"
  end
end
