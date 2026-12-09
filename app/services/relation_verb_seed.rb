# frozen_string_literal: true

# The seed vocabulary (Dream State R3-2, plan item 3; answers 13 and 29): 48 `relation_verbs` rows,
# `source: seed`, `status: confirmed`, one per (key, shape) below. Answer 13 is their confirmation.
# `modifies` is a learned type, created first through the new-type path with its gloss
# (RelationVocabulary.create_type); its four change rows are written only once it exists.
#
# Idempotent, written by a service rather than a migration (a schema load would carry no data): run at
# the end of every dream-state run's counting (RelationDiscoveryRun.finish, RelationDiscoveryFinishJob); the Relation vocabulary
# page only reads. It only
# creates the rows that are missing, or turns an undecided learned row into the seed's; a row the
# operator decided (confirmed, suspended, ignored) is never touched, nor is a seed row once written.
#
#   RelationVerbSeed.ensure! # => 48 the first time, 0 after
module RelationVerbSeed
  WORK_SHAPES = %w[knowledge_knowledge knowledge_issue issue_knowledge issue_issue].freeze
  MODIFIES = "modifies"
  MODIFIES_GLOSS = "a work item modifies code: it changes code that already exists"
  # [keys, shapes, type, direction]: "to" reads towards the holder (SynthService implements SynthStep).
  GROUPS = [
    [ %w[add implement build create introduce write], %w[knowledge_code issue_code], "implements", "to" ],
    [ [ "fix", "solve", "resolve", "work around" ], %w[knowledge_issue], "solves", "from" ],
    [ [ "cause by", "due to", "because of", "regression from" ], %w[issue_code], "caused_by", "from" ],
    [ [ "need", "require", "depend on", "rely on", "block by", "wait for" ], WORK_SHAPES, "depends_on", "from" ],
    [ %w[refactor update touch change], %w[knowledge_code], MODIFIES, "from" ]
  ].freeze
  ROWS = GROUPS.flat_map { |keys, shapes, type, direction| keys.product(shapes).map { |key, shape| [ key, shape, type, direction ] } }.freeze
  ACTOR = "seed"

  module_function

  # @return [Integer] the rows written
  def ensure!
    return 0 if RelationVerb.where(source: "seed").count >= ROWS.size

    existing = RelationVerb.where(verb: ROWS.map(&:first).uniq).index_by { |row| [ row.verb, row.shape ] }
    writable = ROWS.reject { |key, shape, *| (row = existing[[ key, shape ]]) && (row.source == "seed" || row.decided?) }
    return 0 if writable.empty?

    modifies = writable.any? { |*, type, _| type == MODIFIES } && ensure_modifies!
    writable.count do |key, shape, type, direction|
      next false if type == MODIFIES && !modifies

      row = existing[[ key, shape ]] || RelationVerb.new(verb: key, shape: shape)
      row.update!(source: "seed", status: "confirmed", relation_type: type, direction: direction, confirmed_by: ACTOR,
                  confirmed_at: Time.current)
    end
  end

  # @return [Boolean] true when `modifies` is a known type, created now or before
  def ensure_modifies!
    return true if RelationVocabulary.include?(MODIFIES)

    result = RelationVocabulary.create_type(MODIFIES, gloss: MODIFIES_GLOSS)
    Rails.logger.warn("[RelationVerbSeed] modifies not created (#{result.key}): its change rows wait") unless result.ok
    result.ok
  end
end
