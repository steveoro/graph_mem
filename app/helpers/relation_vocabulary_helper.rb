# frozen_string_literal: true

# Labels for the Relation vocabulary page (Dream State R3-2).
module RelationVocabularyHelper
  # @param shape [String] a RelationVerb shape ("knowledge_code")
  # @return [String] "knowledge → code"
  def relation_shape_label(shape) = RelationVerb.classes(shape).join(" → ")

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
