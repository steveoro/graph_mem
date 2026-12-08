# frozen_string_literal: true

require "digest"

# The mapping a verb's confirmation preselects (Dream State R3-2, plan item 3), by embedding
# similarity through EmbeddingService. A (verb, shape) is embedded as a short phrase, the verb key and
# the mentioned entity's role words ("add code", "cause by code", "need a work item"), never a name or
# a fact. The frame was measured at R3-2's start: with the holder's role in it ("a work item added
# code"), antonyms reached 0.90 (enable/disable); this one keeps every antonym pair under 0.81.
#
# 1. Against the confirmed verbs of the same shape: one at least THRESHOLD similar gives its mapping,
#    and makes the verb its variant (the early path, RelationVerbAdoption).
# 2. Else against the glosses (RelationVocabulary.glosses) that fit the shape: the nearest type, with
#    the direction its gloss reads in that shape.
# 3. With no embeddings (no vector columns, or the endpoint fails), the spelling-nearest type and no
#    variant. Vectors are cached by model and text, so a phrase is embedded once.
#
# No path suggests part_of or relates_to (answer 31): neither has a gloss, the spelling fallback reads
# the glossed types only, and a confirmed verb mapped to one is no variant's model.
#
#   suggestion = RelationVerbSuggestion.new
#   suggestion.call(row, confirmed: RelationVerb.with_status("confirmed").to_a)
#   # => #<data Suggestion relation_type="implements", direction="to", similarity=0.91, from_verb="add">
class RelationVerbSuggestion
  THRESHOLD = 0.85
  ROLE_WORDS = { "knowledge" => "a work item", "issue" => "an issue", "code" => "code" }.freeze
  CACHE_TTL = 90.days

  Suggestion = Data.define(:relation_type, :direction, :similarity, :from_verb)

  # @param verb [String] a key
  # @param shape [String] a RelationVerb shape
  # @return [String] the phrase embedded for it ("add code")
  def self.phrase(verb, shape) = "#{verb} #{ROLE_WORDS.fetch(RelationVerb.classes(shape).last)}"

  def initialize
    @offline = !EmbeddingService.vector_enabled?
    @glosses = RelationVocabulary.glosses
  end

  # @param row [RelationVerb]
  # @param confirmed [Array<RelationVerb>] the confirmed verbs (any shape: only the row's is read)
  # @return [Suggestion, nil] nil when nothing comes near (no gloss fits, no spelling is close)
  def call(row, confirmed:)
    vector = vector(self.class.phrase(row.verb, row.shape))
    found = vector && (variant(row, vector, confirmed) || nearest_gloss(row, vector))
    found || (spelling(row) if @offline)
  end

  # The types for a verb's Change… choice: those whose gloss fits the shape, nearest first (by gloss
  # similarity when embeddings answer, else by spelling), then every other type by name; never part_of
  # or relates_to (RelationVocabulary.verb_types, answer 31).
  #
  # @param row [RelationVerb]
  # @return [Array<String>]
  def ordered_types(row)
    vector = vector(self.class.phrase(row.verb, row.shape))
    near = vector ? ranked(row, vector).map(&:first) : by_spelling(row, fitting(row.shape))
    near + (RelationVocabulary.verb_types - near).sort
  end

  private

  def variant(row, vector, confirmed)
    best = confirmed.select { |other| other.shape == row.shape && other.id != row.id && mappable?(other.relation_type) }
                    .filter_map { |other| (other_vector = vector(self.class.phrase(other.verb, row.shape))) && [ other, cosine(vector, other_vector) ] }
                    .max_by(&:last)
    return unless best && best.last >= THRESHOLD

    Suggestion.new(relation_type: best.first.relation_type, direction: best.first.direction, similarity: best.last.round(4),
                   from_verb: best.first.verb)
  end

  def nearest_gloss(row, vector)
    type, similarity = ranked(row, vector).first
    type && Suggestion.new(relation_type: type, direction: RelationVocabulary.direction(type, row.shape, glosses: @glosses),
                           similarity: similarity.round(4), from_verb: nil)
  end

  # @return [Array<Array(String, Float)>] the glosses that fit the shape, nearest first
  def ranked(row, vector)
    fitting(row.shape).filter_map { |type| (gloss = vector(@glosses[type].first)) && [ type, cosine(vector, gloss) ] }
                      .sort_by { |type, similarity| [ -similarity, type ] }
  end

  def mappable?(type) = type.present? && !RelationVocabulary.refused?(type)

  # The glossed types whose ends fit the shape (RelationVocabulary.glosses holds no refused type).
  def fitting(shape) = @glosses.keys.select { |type| RelationVocabulary.direction(type, shape, glosses: @glosses) }

  # GraphVocabulary.suggestion, as `graph_write`'s type hint reads it, among the types that fit the shape.
  def spelling(row)
    types = fitting(row.shape)
    name = row.verb.tr(" ", "_")
    type = types.include?(name) ? name : GraphVocabulary.suggestion(name, types)&.dig(:suggested)
    type && Suggestion.new(relation_type: type, direction: RelationVocabulary.direction(type, row.shape, glosses: @glosses),
                           similarity: nil, from_verb: nil)
  end

  # @return [Array<String>] the types DidYouMean finds near the verb, nearest first
  def by_spelling(row, types)
    DidYouMean::SpellChecker.new(dictionary: types).correct(row.verb.tr(" ", "_"))
  end

  # @return [Array<Float>, nil] the text's vector, cached by model and text; nil once the endpoint failed
  def vector(text)
    return if @offline

    key = "relation_vocabulary/vector/#{EmbeddingConfig.resolved_config[:model]}/#{Digest::SHA256.hexdigest(text)}"
    Rails.cache.fetch(key, expires_in: CACHE_TTL, skip_nil: true) { EmbeddingService.instance.embed(text) }.tap do |found|
      @offline = true if found.nil?
    end
  end

  def cosine(left, right)
    dot = left.zip(right).sum { |a, b| a * b }
    norm = Math.sqrt(left.sum { |a| a * a }) * Math.sqrt(right.sum { |b| b * b })
    norm.zero? ? 0.0 : dot / norm
  end
end
