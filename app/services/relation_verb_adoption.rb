# frozen_string_literal: true

# Which verbs wait for the operator (Dream State R3-2, plan item 3), run at the end of each dream-state
# run's counting (RelationDiscoveryRun.finish, in RelationDiscoveryFinishJob, outside the run's lock). A verb becomes a candidate in its main shape when that
# shape has at least `relation_verb_min_count` uses from at least `relation_verb_min_holders` holders,
# and holds at least `relation_verb_min_consistency` percent of the verb's uses (every bound inclusive).
# The denominator is the verb's counted uses in every shape: qualifying uses only. The main shape has
# the most uses; on a tie, more holders, then RelationVerb::SHAPES' order.
#
# The early path: a (verb, shape) with at least EARLY_USES uses from EARLY_HOLDERS holders that is at
# least RelationVerbSuggestion::THRESHOLD similar to a confirmed verb of its shape is a candidate too,
# as that verb's variant. Every row at that floor gets a suggestion. A candidate below both bars goes
# back to `counting`, keeping its suggestion; a confirmed, suspended or ignored verb keeps its status.
#
#   RelationVerbAdoption.call # => { candidates: 3, counting: 41 }
class RelationVerbAdoption
  EARLY_USES = 3
  EARLY_HOLDERS = 2

  # @param suggestion [RelationVerbSuggestion]
  # @return [Hash{Symbol => Integer}] how many undecided rows are candidates and counting afterwards
  def self.call(suggestion: RelationVerbSuggestion.new)
    new(suggestion).call
  end

  def initialize(suggestion)
    @suggestion = suggestion
    @min_count = AppSettings.review_number("relation_verb_min_count")
    @min_holders = AppSettings.review_number("relation_verb_min_holders")
    @min_consistency = AppSettings.review_number("relation_verb_min_consistency")
  end

  # @return [Hash{Symbol => Integer}]
  def call
    rows = RelationVerb.all.to_a
    confirmed = rows.select { |row| row.status == "confirmed" }
    rows.group_by(&:verb).each_value do |list|
      total = list.sum(&:uses)
      main = list.max_by { |row| [ row.uses, row.holders, -RelationVerb::SHAPES.index(row.shape) ] }
      list.reject(&:decided?).each { |row| adopt(row, row.equal?(main) && bar?(row, total), confirmed) }
    end
    undecided = rows.reject(&:decided?)
    { candidates: undecided.count { |row| row.status == "candidate" }, counting: undecided.count { |row| row.status == "counting" } }
  end

  private

  def bar?(row, total)
    total.positive? && row.uses >= @min_count && row.holders >= @min_holders && row.uses * 100 >= @min_consistency * total
  end

  def adopt(row, bar, confirmed)
    early = row.uses >= EARLY_USES && row.holders >= EARLY_HOLDERS
    suggest(row, confirmed) if bar || early
    row.status = bar || (early && row.suggested_from_verb.present?) ? "candidate" : "counting"
    row.save! if row.changed?
  end

  def suggest(row, confirmed)
    found = @suggestion.call(row, confirmed: confirmed)
    # Without embeddings this run, an earlier embedding suggestion stays.
    return if found.nil? || (found.similarity.nil? && row.suggested_similarity)

    row.assign_attributes(suggested_type: found.relation_type, suggested_direction: found.direction,
                          suggested_similarity: found.similarity, suggested_from_verb: found.from_verb)
  end
end
