# frozen_string_literal: true

# Labels for the Relation vocabulary page (Dream State R3-2).
module RelationVocabularyHelper
  # @param shape [String] a RelationVerb shape ("knowledge_code")
  # @return [String] "knowledge → code"
  def relation_shape_label(shape) = RelationVerb.classes(shape).join(" → ")

  # The two ends of a verb's edges as Change…'s direction hints (1.100.2): the entity types of its one type
  # pair when it has exactly one ("Step > Service"), else its shape's classes.
  #
  #   relation_verb_ends(verb) # => ["Step", "Service"], or ["knowledge", "code"]
  #
  # @param verb [RelationVerb]
  # @return [Array(String, String)] the holder's label (the fact's entity), then the mentioned entity's
  def relation_verb_ends(verb)
    pairs = verb.type_pairs.to_h
    return pairs.keys.first.split(" > ", 2) if pairs.size == 1 && pairs.keys.first.include?(" > ")

    RelationVerb.classes(verb.shape)
  end

  # @param verb [RelationVerb]
  # @param type [String, nil] the relation type (default: the verb's)
  # @param direction [String, nil] "from" or "to" (default: the verb's)
  # @return [String] the edge it maps to, read in its shape: "knowledge implements code" reads
  #   "code implements knowledge" for direction "to"
  def relation_mapping_label(verb, type: verb.relation_type, direction: verb.direction)
    return "—" if type.blank?

    holder, mentioned = RelationVerb.classes(verb.shape)
    direction == "to" ? "#{mentioned} #{type} #{holder}" : "#{holder} #{type} #{mentioned}"
  end
end
