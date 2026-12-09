# frozen_string_literal: true

# One verb of dream state's mention rule in one shape (Dream State R3-2, plan item 3): what the
# latest run counted for it, and what the operator decided. A verb is MentionWording's key ("add",
# "cause by"); a shape is the holder's class and the mentioned entity's class (SHAPES). Counting never
# writes an edge: a confirmed verb's mapping (`relation_type`, `direction`) is what R3-3 will apply.
#
#   RelationVerb.find_by(verb: "add", shape: "knowledge_code")
#   # => #<RelationVerb status: "confirmed", source: "seed", relation_type: "implements", direction: "to">
#   RelationVerb.waiting_counts # => { candidates: 2, suspended: 1 }
class RelationVerb < ApplicationRecord
  STATUSES = %w[counting candidate confirmed suspended ignored].freeze
  SOURCES = %w[seed learned].freeze
  # "from": the edge runs from the holder to the mentioned entity; "to": the other way.
  DIRECTIONS = %w[from to].freeze
  # The eight shapes, in item 3's tie order for the main shape. Code to code never qualifies.
  SHAPES = %w[knowledge_code issue_code knowledge_issue knowledge_knowledge issue_knowledge issue_issue code_knowledge
              code_issue].freeze
  # Statuses a run never changes: they are the operator's (or the seed's) decisions.
  DECIDED = %w[confirmed suspended ignored].freeze

  serialize :type_pairs, coder: JSON
  serialize :example_observation_ids, coder: JSON

  validates :verb, presence: true, length: { maximum: 24 }, uniqueness: { scope: :shape, case_sensitive: false }
  validates :shape, inclusion: { in: SHAPES }
  validates :status, inclusion: { in: STATUSES }
  validates :source, inclusion: { in: SOURCES }
  validates :direction, inclusion: { in: DIRECTIONS }, allow_nil: true
  validates :relation_type, presence: true, if: -> { status.in?(%w[confirmed suspended]) }

  scope :with_status, ->(status) { where(status: status) }

  # @param shape [String] one of SHAPES
  # @return [Array(String, String)] the holder's class and the mentioned entity's ("knowledge", "code")
  def self.classes(shape) = shape.to_s.split("_", 2)

  # @return [Hash{Symbol => Integer}] `candidates:` and `suspended:`, for the card and Home
  def self.waiting_counts
    counts = where(status: %w[candidate suspended]).group(:status).count
    { candidates: counts["candidate"].to_i, suspended: counts["suspended"].to_i }
  end

  # Why each suspended verb stopped (R3-3a), most removals first, for Home and the page.
  # @param limit [Integer]
  # @return [Array<String>] "add (knowledge → code): 6 of 30 removed"
  def self.suspensions(limit: 3)
    with_status("suspended").where("applied_count > 0").order(reverted_count: :desc, verb: :asc).limit(limit)
                            .map { |row| "#{row.verb} (#{row.classes.join(' → ')}): #{row.reverted_count} of #{row.applied_count} removed" }
  end

  # @return [Array(String, String)] the holder's class and the mentioned entity's
  def classes = self.class.classes(shape)

  # @return [Boolean] true when the operator (or the seed) decided, so a run keeps the status
  def decided? = DECIDED.include?(status)
end
