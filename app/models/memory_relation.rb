# frozen_string_literal: true

# A typed edge between two entities. Since R2-1 (relation lifecycle plan, items 1-2) it has a lifecycle,
# as observations do: `status` is `active` or `ended` (`ended_at` and `ended_reason` say when
# graph_mem learned it ended, and why); `valid_from` / `valid_until` say when it held in the world
# (NULL: unknown; independent of `ended_at`); `superseded_by_id` names the active relation of the same
# `from_entity_id` and `relation_type` that replaced an ended one. An ended row is history: it keeps
# its (from, to, type) key, so a triple has one row, active or ended. `RelationLifecycle` (R2-2) is
# the one writer of `status`: it ends a relation and reactivates it. There is no default scope (it would
# hide an ended twin from the unique-key checks, the merges and the deletes): readers that want what
# is connected now use `.active`.
#
#   MemoryRelation.active.where(from_entity_id: app.id)   # what SynthApp is connected to now
#   relation.ended?                                        # => false
#   relation.as_json.key?("status")                        # => false for an active, undated relation
class MemoryRelation < ApplicationRecord
  include Auditable

  ACTIVE_STATUS = "active"
  ENDED_STATUS = "ended"
  STATUSES = [ ACTIVE_STATUS, ENDED_STATUS ].freeze
  # Left out of the JSON of a relation that isn't ended (#serializable_hash).
  END_ATTRIBUTES = %w[status ended_at ended_reason].freeze
  # Left out of the JSON while NULL (#serializable_hash).
  OPTIONAL_ATTRIBUTES = %w[valid_from valid_until superseded_by_id].freeze

  belongs_to :from_entity, class_name: "MemoryEntity", foreign_key: "from_entity_id"
  belongs_to :to_entity, class_name: "MemoryEntity", foreign_key: "to_entity_id"
  # Deleting the replacement clears the link in the database (ON DELETE SET NULL), so no
  # `dependent:` here: a destroy doesn't pay an extra UPDATE per relation.
  belongs_to :superseded_by, class_name: "MemoryRelation", optional: true, inverse_of: :superseded_relations
  has_many :superseded_relations, class_name: "MemoryRelation", foreign_key: :superseded_by_id, inverse_of: :superseded_by

  scope :active, -> { where(status: ACTIVE_STATUS) }
  scope :ended, -> { where(status: ENDED_STATUS) }

  serialize :properties, coder: JSON

  after_commit :recompute_observation_trust_scores, on: [ :create, :destroy ]
  # An end or a reactivation changes what the structural boost counts (active edges only, R2-2).
  after_update_commit :recompute_trust_after_status_change

  # Only when the type is being set: a create, or an update that changes it. An update of other
  # columns (an entity merge re-pointing an endpoint, its undo) keeps the stored spelling, so it
  # never turns a variant into `part_of` behind the single-parent/cycle checks and the membership sync.
  before_validation :canonicalize_relation_type, if: -> { new_record? || will_save_change_to_relation_type? }
  before_validation :clear_gone_link, if: :restoring_link

  # When true, a save keeps `relation_type` exactly as assigned (no canonicalization): an undo
  # re-inserting a deleted relation or writing back an updated type (ChangeSetUndo::AuditInverse,
  # ChangeSetUndo::Merge) restores its stored type as it was, and the next RelationTypeSweep
  # canonicalizes it.
  # @return [Boolean, nil]
  attr_accessor :keep_stored_type

  # When true, a save writes the replacement link back as an undo stored it (ChangeSetUndo::AuditInverse,
  # ChangeSetUndo::Merge): the link's target checks are skipped, since the replacement may have ended
  # since, and a link to a relation deleted since comes back NULL, as ON DELETE SET NULL would have left
  # it. "Only on an ended relation" still holds.
  # @return [Boolean, nil]
  attr_accessor :restoring_link

  validates :relation_type, presence: true
  validates :weight, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :confidence, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1 }, allow_nil: true
  validates :status, inclusion: { in: STATUSES }
  validates :ended_reason, length: { maximum: 255 }, allow_nil: true
  validate :properties_are_an_object
  validate :relation_semantics_are_valid, on: :create
  validate :end_matches_status
  validate :validity_range_is_ordered
  validate :superseded_by_is_a_replacement

  # Folds a relation type to the spelling stored for it: trimmed, lower-cased, and every run of
  # whitespace, hyphens and underscores that holds at least one whitespace or hyphen turned into
  # one underscore ("Has Many", "has-many", " HAS  many ", "has_ many", "part_-of" all become
  # `has_many` / `part_of`). A run of underscores alone ("synth__type") is kept as typed, so a
  # stored snake-case type never changes. Any other character is kept as it is; no transliteration.
  #
  # @param raw_type [String, Symbol, nil]
  # @return [String] the folded type ("" for nil)
  def self.fold_relation_type(raw_type)
    raw_type.to_s.strip.downcase.gsub(/[\s_-]*[\s-][\s_-]*/, "_")
  end

  # Whether a stored type is `part_of` as SQL reads it: compared under the column's collation
  # (utf8mb4_general_ci: case and trailing spaces don't count), the way ProjectMembership,
  # RelationSemantics and the unique key see it. "Part_Of" is; "Part Of" and "child_of" aren't.
  #
  # @param stored_type [String, nil]
  # @return [Boolean]
  def self.reads_as_part_of?(stored_type)
    return false if stored_type.blank?

    type = stored_type.to_s
    # ASCII: the collation's rule in Ruby (case-insensitive, trailing spaces padded); else ask the DB.
    return type.sub(/ +\z/, "").casecmp?("part_of") if type.ascii_only?

    sql = sanitize_sql_array([ "SELECT CONVERT(? USING utf8mb4) COLLATE utf8mb4_general_ci = 'part_of'", type ])
    connection.select_value(sql).to_i == 1
  end

  # Whether a stored type is ownership for the lifecycle's rule "a part_of is never ended" (relation
  # lifecycle plan, item 3): it reads as `part_of` in SQL, or its canonical type, followed until
  # stable, is `part_of` ("child_of").
  #
  # @param stored_type [String, nil]
  # @return [Boolean]
  def self.part_of_type?(stored_type)
    return false if stored_type.blank?

    reads_as_part_of?(stored_type) || RelationTypeSweep.part_of?(RelationTypeSweep.target_type(stored_type))
  end

  # The canonical type a raw type maps to, or nil when nothing maps. The folded spelling is looked
  # up first, then the original one lower-cased, so a variant stored with spaces or hyphens (an
  # operator's table row) resolves as well as the underscore spelling.
  #
  # @param raw_type [String, Symbol, nil]
  # @return [String, nil]
  def self.mapped_relation_type(raw_type)
    return nil if raw_type.blank?

    folded = fold_relation_type(raw_type)
    RelationTypeMapping.canonicalize(folded) || RelationTypeMapping.canonicalize(raw_type.to_s.strip.downcase)
  end

  # The one place a relation type is normalized, on every write and lookup path: the canonical
  # type when it maps (table row, else the code vocabulary), else the folded type (novel types stay
  # allowed, stored in lower snake case). A blank type is returned as it came, so the presence
  # validation still catches it.
  #
  # @param raw_type [String, Symbol, nil] e.g. "Has Many", "has-many", "calls_method", "novel type"
  # @return [String, Symbol, nil] e.g. "has_many", "calls", "novel_type"
  def self.canonical_relation_type(raw_type)
    return raw_type if raw_type.blank?

    mapped_relation_type(raw_type) || fold_relation_type(raw_type)
  end

  # While true, the after_commit trust-score recompute is skipped (bulk
  # imports create too many relations for a recompute per edge); the caller
  # recomputes once per touched entity afterwards.
  def self.suppress_trust_recompute
    previous = Thread.current[:gmem_trust_recompute_suppressed]
    Thread.current[:gmem_trust_recompute_suppressed] = true
    yield
  ensure
    Thread.current[:gmem_trust_recompute_suppressed] = previous
  end

  def self.trust_recompute_suppressed?
    Thread.current[:gmem_trust_recompute_suppressed] == true
  end

  # The after_commit recomputes of the block's edges, once per touched entity when it ends instead of once per edge:
  # an undo that brings a hub back writes all its edges in one transaction (ChangeSetUndo, 1.103.0).
  # @return [Object] the block's value
  def self.batch_trust_recompute
    previous = Thread.current[:gmem_trust_recompute_batch]
    touched = Thread.current[:gmem_trust_recompute_batch] = Set.new
    value = yield
    recompute_trust_scores_for(touched)
    value
  ensure
    Thread.current[:gmem_trust_recompute_batch] = previous
  end

  # Recomputes the trust score of every active observation of the given entities (the structural
  # boost counts their relations): ObservationTrustRecompute. The after_commit hook runs it per
  # created or deleted edge; bulk writers that suppress the hook call it once per touched entity.
  #
  # @param entity_ids [Enumerable<Integer>]
  # @return [void]
  def self.recompute_trust_scores_for(entity_ids)
    ObservationTrustRecompute.call(entity_ids: entity_ids)
  end

  # @return [Boolean]
  def active?
    status == ACTIVE_STATUS
  end

  # @return [Boolean]
  def ended?
    status == ENDED_STATUS
  end

  # The suffix the rake tasks print after a relation: " (ended 2026-11-30: SynthLib was removed)".
  # @return [String] empty for an active relation
  def ended_label
    ended? ? " (ended #{ended_at&.to_date}: #{ended_reason})" : ""
  end

  # The JSON of the REST API and the MCP resources (`as_json`): `status`, `ended_at` and
  # `ended_reason` only on an ended relation, `valid_from`, `valid_until` and `superseded_by_id` only
  # when set. So an active relation with no dates reads byte for byte as before the lifecycle columns.
  #
  # @param options [Hash, nil] as ActiveModel::Serialization#serializable_hash
  # @return [Hash{String => Object}]
  def serializable_hash(options = nil)
    super.tap do |hash|
      hash.except!(*END_ATTRIBUTES) unless hash["status"] == ENDED_STATUS
      OPTIONAL_ATTRIBUTES.each { |key| hash.delete(key) if hash.key?(key) && hash[key].nil? }
    end
  end

  private

  # `ended_at` exactly when ended, as an observation's `obsoleted_at`; an ended relation is never
  # part_of (item 3), so membership never has to read the status.
  def end_matches_status
    if ended?
      errors.add(:ended_at, "must be present for an ended relation") if ended_at.blank?
      errors.add(:relation_type, "part_of can't be ended") if self.class.part_of_type?(relation_type)
    elsif ended_at.present?
      errors.add(:ended_at, "must be blank for an active relation")
    end
  end

  def validity_range_is_ordered
    return if valid_from.blank? || valid_until.blank? || valid_until >= valid_from

    errors.add(:valid_until, "must be on or after valid_from")
  end

  # The link names the relation that took an ended one's place: set only on an ended relation, and,
  # when it is written, another relation of the same from_entity_id and relation_type that is
  # active. The target checks run only when the link changes, so a later save of the ended relation
  # still passes once its replacement ended too (a chain A -> B, B ended since), and an entity merge
  # that re-points the two relations one at a time doesn't trip on the first of the two saves. An undo
  # restoring the link (#restoring_link) writes it back as it was, so the target checks don't run.
  def superseded_by_is_a_replacement
    return if superseded_by_id.blank?

    errors.add(:superseded_by, "is only valid for an ended relation") unless ended?
    return unless ended? && superseded_by_id_changed? && !restoring_link

    target = superseded_by
    if target.nil? || target.equal?(self) || (persisted? && target.id == id)
      errors.add(:superseded_by, "must be another relation")
    elsif target.from_entity_id != from_entity_id || target.relation_type != relation_type
      errors.add(:superseded_by, "must have the same from entity and relation type")
    elsif !target.active?
      errors.add(:superseded_by, "must be active when the link is written")
    end
  end

  def clear_gone_link
    self.superseded_by_id = nil if superseded_by_id.present? && !MemoryRelation.exists?(id: superseded_by_id)
  end

  def canonicalize_relation_type
    return if relation_type.blank? || keep_stored_type

    self.relation_type = MemoryRelation.canonical_relation_type(relation_type)
  end

  def properties_are_an_object
    return if properties.is_a?(Hash)

    errors.add(:properties, "must be an object")
  end

  def relation_semantics_are_valid
    # A restored row keeps its stored type: a variant SQL doesn't read as part_of (e.g. "Is Part Of")
    # is not a parent edge, so the hierarchy rules RelationSemantics would apply to its canonical
    # type don't hold it (it existed next to the child's real parent).
    return if keep_stored_type && !MemoryRelation.reads_as_part_of?(relation_type)

    RelationSemantics.validate_create!(
      from_entity_id: from_entity_id,
      to_entity_id: to_entity_id,
      relation_type: relation_type
    )
  rescue RelationSemantics::ValidationError => e
    errors.add(:base, e.message)
  end

  def recompute_trust_after_status_change
    recompute_observation_trust_scores if saved_change_to_status?
  end

  def recompute_observation_trust_scores
    return if self.class.trust_recompute_suppressed?

    ends = [ from_entity_id, to_entity_id ]
    batch = Thread.current[:gmem_trust_recompute_batch]
    batch ? batch.merge(ends) : self.class.recompute_trust_scores_for(ends)
  end
end
