# frozen_string_literal: true

# A change set groups the writes of one user-visible change (a graph_write batch, a merge, a
# review action) so an operator can undo them together (UI-4a, docs/architecture.md "Change sets
# and undo"). Audit rows point at their set through `audit_logs.change_set_id`; merges and review
# actions also store what the audit trail lacks in `snapshot`.
#
# Recording is lazy: {.record} only puts a {ChangeSet::Context} in `Current.change_set`; the row
# is inserted by the first write that needs it, inside that write's transaction, so a change set
# with no changes never exists and a rolled-back write takes its set with it.
#
#   ChangeSet.record(kind: "graph.edit") { GraphEditService.call(operations: ops) }
#   ChangeSet.find_by(uuid: uuid).undoable? # => true within the window
class ChangeSet < ApplicationRecord
  KINDS = %w[
    merge compaction.auto_merge compaction.auto_parent graph.write graph.edit graph.delete
    review.apply review.bulk_apply review.dismiss review.bulk_dismiss review.restore review.ignore review.snooze review.group_apply review.group_dismiss review.group_snooze
    api.write maintenance.merge_node maintenance.delete_node maintenance.membership_repair project.cloud_access undo redo dream.relation_types
    dream.relation_links dream.consolidation
  ].freeze
  # Reserved for UI-5 policy runs and UI-4b Explore actions.
  KIND_PATTERNS = [ /\Apolicy\.[a-z_]+\z/, /\Aexplore\.[a-z_]+\z/ ].freeze
  STRATEGIES = %w[audit merge none].freeze
  NOT_UNDOABLE_REASONS = %w[hard_delete mixed_merge audit_incomplete snapshot_too_large relation_canonicalization entity_restored].freeze
  # Kinds that are never undoable through the generic undo, with the reason stored on the set.
  # `dream.relation_types` (RelationTypeSweep, R1a): a restored variant type would be canonicalized
  # again on save, and a merged variant row would collide with its canonical twin. The sweep's
  # report lists every change (relation id, old and new type, merged-into id) to reverse one by hand.
  NOT_UNDOABLE_KINDS = { "dream.relation_types" => "relation_canonicalization" }.freeze
  # What each not-undoable reason means, for refusals that need more than the reason code.
  NOT_UNDOABLE_EXPLANATIONS = {
    "entity_restored" => "this undo brought a deleted entity back; to remove it again, delete it",
    "relation_canonicalization" => "relation types canonicalized by the sweep can't be restored (a variant would be " \
                                   "canonicalized again on save, a merged row would collide with its twin); " \
                                   "reverse a change by hand from the relation type sweep report, or, past the " \
                                   "changes it lists, from this change set's audit rows (Audit log)"
  }.freeze
  # The longest option list of an Activity filter select.
  FILTER_OPTIONS_LIMIT = 50
  # An actor's family: the part before the first ":" ("compaction:12" => "compaction").
  ACTOR_FAMILY_SQL = "SUBSTRING_INDEX(change_sets.actor, ':', 1)"
  WINDOWS = { "merge" => 7.days, "audit" => 30.days }.freeze
  MAX_SNAPSHOT_BYTES = 4.megabytes
  SNAPSHOT_VERSION = 1

  serialize :snapshot, coder: JSON

  belongs_to :undo_of, class_name: "ChangeSet", optional: true
  has_many :undos, class_name: "ChangeSet", foreign_key: :undo_of_id, inverse_of: :undo_of, dependent: nil
  has_many :audit_logs, dependent: nil

  validates :uuid, presence: true
  validates :kind, presence: true
  validate :kind_is_known
  validates :undo_strategy, inclusion: { in: STRATEGIES }
  validates :not_undoable_reason, inclusion: { in: NOT_UNDOABLE_REASONS }, allow_nil: true

  # Change sets of one kind (exact), or all of them for a blank kind.
  # @param kind [String, nil]
  # @return [ActiveRecord::Relation]
  scope :of_kind, ->(kind) { kind.present? ? where(kind: kind.to_s) : all }

  # Change sets written through one tool (exact `tool_name`), or all of them for a blank tool.
  # @param tool [String, nil]
  # @return [ActiveRecord::Relation]
  scope :by_tool, ->(tool) { tool.present? ? where(tool_name: tool.to_s) : all }

  # Change sets of one actor. A value without ":" is a family and matches the bare actor and every
  # "family:..." one (`mcp` matches `mcp` and `mcp:codex`); a value with ":" matches exactly, so a link
  # can target one compaction run. Bound parameters only; LIKE wildcards in the value are literal.
  # @param actor [String, nil]
  # @return [ActiveRecord::Relation]
  scope :by_actor, lambda { |actor|
    value = actor.to_s
    if value.blank? then all
    elsif value.include?(":") then where(actor: value)
    else where("change_sets.actor = ? OR change_sets.actor LIKE ?", value, "#{sanitize_sql_like(value)}:%")
    end
  }

  # System › Activity's filters, newest first.
  #   ChangeSet.filtered(kind: "graph.write", actor: "mcp", tool: "graph_write")
  # @param params [Hash, ActionController::Parameters] kind, actor, tool (blank = any)
  # @return [ActiveRecord::Relation]
  def self.filtered(params)
    values = params.to_h.with_indifferent_access
    of_kind(values[:kind]).by_actor(values[:actor]).by_tool(values[:tool]).order(created_at: :desc, id: :desc)
  end

  # @return [Array<String>] up to FILTER_OPTIONS_LIMIT distinct kinds, sorted
  def self.kind_options
    distinct.order(:kind).limit(FILTER_OPTIONS_LIMIT).pluck(:kind)
  end

  # @return [Array<String>] up to FILTER_OPTIONS_LIMIT distinct non-null tool names, sorted
  def self.tool_options
    where.not(tool_name: [ nil, "" ]).distinct.order(:tool_name).limit(FILTER_OPTIONS_LIMIT).pluck(:tool_name)
  end

  # @return [Array<String>] up to FILTER_OPTIONS_LIMIT distinct actor families (`mcp`, `operator`,
  #   `compaction`, ...), sorted
  def self.actor_family_options
    family = Arel.sql(ACTOR_FAMILY_SQL)
    where.not(actor: [ nil, "" ]).group(family).order(family).limit(FILTER_OPTIONS_LIMIT).pluck(family)
  end

  # @param kind [String] one of KINDS or matching KIND_PATTERNS
  # @return [Boolean]
  def self.valid_kind?(kind)
    KINDS.include?(kind.to_s) || KIND_PATTERNS.any? { |pattern| pattern.match?(kind.to_s) }
  end

  # Runs the block with a change set open in `Current.change_set`. Inside an open set it joins
  # that set (the arguments are ignored): a merge inside a graph_delete batch or a review apply
  # belongs to the outer change. Opens no transaction and takes no lock.
  #
  # @param kind [String] see KINDS
  # @param summary [String, nil] one line for the history ("merged 'A' into 'B'")
  # @param subject [ActiveRecord::Base, nil] anchor record; nil = the first entity written
  # @param actor [String, nil] defaults to Current.actor
  # @param actor_claim [String, nil] defaults to Current.actor_claim (display only, see ActorClaim)
  # @param undo_of [ChangeSet, nil] the set this one undoes (kinds undo/redo)
  # The set also keeps Current.tool_name and Current.request_id (write provenance, internal only).
  # @yieldparam context [ChangeSet::Context]
  # @return [Object] the block's value
  def self.record(kind:, summary: nil, subject: nil, actor: Current.actor, actor_claim: Current.actor_claim, undo_of: nil)
    return yield(Current.change_set) if Current.change_set
    raise ArgumentError, "unknown change set kind: #{kind}" unless valid_kind?(kind)

    context = Context.new(kind: kind, summary: summary, subject: subject, actor: actor, actor_claim: actor_claim, undo_of: undo_of,
                          provenance: { tool_name: Current.tool_name, request_id: Current.request_id })
    Current.set(change_set: context) { yield context }
  end

  # A record's columns as snapshot JSON, keeping times at microsecond precision (plain as_json
  # rounds them to milliseconds).
  # @param record [ActiveRecord::Base]
  # @return [Hash{String => Object}]
  def self.snapshot_attributes(record)
    record.attributes.transform_values { |value| value.acts_like?(:time) ? value.utc.iso8601(6) : value.as_json }
  end

  # @param now [Time]
  # @return [Boolean] true while the set can still be undone
  def undoable?(now = Time.current)
    undo_strategy != "none" && undone_at.nil? && undoable_until.present? && undoable_until > now
  end

  # @return [Boolean] whether the set's writes no longer stand: it was undone, or it is an undo in force, which
  #   together with the set it undid leaves things as they were. A redo stands.
  def cancelled_out?
    undone_at.present? || kind == "undo"
  end

  # @return [ActiveRecord::Base, nil] the anchor record, if it still exists
  def subject
    subject_type.presence && subject_type.safe_constantize&.find_by(id: subject_id)
  end

  # @param name [String, Symbol] a snapshot section ("merges", "review_rows", ...)
  # @return [Array<Hash>] the section's entries (empty when absent or pruned)
  def section(name)
    Array(snapshot.is_a?(Hash) ? snapshot[name.to_s] : nil)
  end

  private

  def kind_is_known
    errors.add(:kind, "is not a known change set kind") unless self.class.valid_kind?(kind)
  end
end
