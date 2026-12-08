# frozen_string_literal: true

# The relation types graph_mem knows at runtime (Dream State R3-2, plan item 4): the code vocabulary
# (GraphVocabulary::RELATION_TYPES, which `graph_write`'s schema examples keep showing) plus the
# learned types, each an accepted row of `relation_type_mappings` (a type mapped to itself, as R1a's
# Accept stores one) whose `description` is its gloss. The one reader for the type decision's map
# target, the review applier, Explore's add-relation and type lists, the Relation vocabulary page and
# the review card's select. A learned type is directed, not hierarchical and not symmetric.
#
#   RelationVocabulary.include?("modifies") # => true once it is created
#   RelationVocabulary.create_type("modifies", gloss: "a work item modifies code: ...")
#   # => #<data RelationTypeDecision::Result ok=true, key=:accepted, type="modifies", ...>
module RelationVocabulary
  # One sentence per type a verb's suggestion can reach, with the classes of its two ends (:work is a
  # knowledge or an issue entity). Types whose two ends are code (calls, has_many, ...) have none: the
  # mention rule never counts a code-to-code pair. None for REFUSED_TYPES (answer 31).
  GLOSSES = {
    "implements" => [ "code implements a work item: the work added or built that code", :code, :work ],
    "solves" => [ "a work item solves an issue: it fixes it", :knowledge, :issue ],
    "caused_by" => [ "an issue is caused by code: the code is where it comes from", :issue, :any ],
    "depends_on" => [ "a work item depends on another work item: it needs it first", :work, :work ],
    "replaces" => [ "an item replaces another item, which it supersedes", :any, :any ],
    "tested_by" => [ "code is tested by a test that checks it", :code, :any ]
  }.freeze
  # Types no verb maps to and no new type folds to (plan items 3 and 4, answer 31): ownership, which
  # agents, scans and the orphan phase write (every pair the mention rule counts is outside the holder's
  # part_of chain, and a part_of can't be ended), and the untyped link (0 of 143 applied).
  REFUSED_TYPES = %w[part_of relates_to].freeze
  MAX_GLOSS = 500

  module_function

  # @return [Array<String>] the code types, then the learned ones by name
  def types = (GraphVocabulary::RELATION_TYPES + learned.keys.sort).uniq

  # @param type [String, nil]
  # @return [Boolean]
  def include?(type) = types.include?(type.to_s)

  # @param type [String, nil] any spelling
  # @return [Boolean] true when it is part_of or relates_to, or a variant of either (a mapping row's too)
  def refused?(type)
    folded = MemoryRelation.fold_relation_type(type)
    folded.present? && (REFUSED_TYPES.include?(folded) || REFUSED_TYPES.include?(MemoryRelation.canonical_relation_type(folded)))
  end

  # @return [Array<String>] the types a verb may map to: every type but the refused ones
  def verb_types = types.reject { |type| refused?(type) }

  # @return [Hash{String => String, nil}] each learned type and its gloss
  def learned
    RelationTypeMapping.order(:variant).select { |mapping| RelationTypeDecision.kind(mapping) == :accepted }
                       .to_h { |mapping| [ mapping.canonical_type, mapping.description.presence ] }
  end

  # @return [Hash{String => Array(String, Symbol, Symbol)}] every gloss: GLOSSES, and each learned type's
  #   own (its ends read as any class)
  def glosses
    GLOSSES.merge(learned.compact.transform_values { |gloss| [ gloss, :any, :any ] }).reject { |type, _| refused?(type) }
  end

  # @param type [String]
  # @param shape [String] a RelationVerb shape
  # @return [String, nil] "from" when the gloss reads from the holder in that shape, "to" when it reads
  #   towards it, nil when its ends don't fit the shape
  def direction(type, shape, glosses: self.glosses)
    _, from, to = glosses[type]
    holder, mentioned = RelationVerb.classes(shape)
    return "from" if from.nil? || (fits?(from, holder) && fits?(to, mentioned))

    "to" if fits?(from, mentioned) && fits?(to, holder)
  end

  def fits?(role, klass) = role == :any || role.to_s == klass || (role == :work && klass != "code")

  # Creates a learned type (the new-type path): an accepted row with its gloss. Refused when the name
  # folds to part_of or relates_to or one of their variants (refused?), to a type graph_mem already knows
  # (then it is that type), or when the gloss is missing: a type nobody can explain in a sentence isn't
  # created.
  #
  # @param name [String] any spelling; stored folded (MemoryRelation.fold_relation_type)
  # @param gloss [String] one sentence
  # @return [RelationTypeDecision::Result] key :accepted, or :blank, :too_long, :gloss_required,
  #   :refused_type, :canonical, :already_mapped
  def create_type(name, gloss:)
    type = MemoryRelation.fold_relation_type(name)
    gloss = gloss.to_s.squish
    return refused(:blank, type) if type.blank?
    return refused(:gloss_required, type) if gloss.empty? || gloss.length > MAX_GLOSS

    RelationTypeMapping.reset_canonicalize_cache!
    return refused(:refused_type, type) if refused?(type)

    RelationTypeDecision.accept(type, description: gloss)
  end

  def refused(key, type)
    RelationTypeDecision::Result.new(ok: false, key: key, type: type, canonical_type: nil, relations: 0)
  end
end
