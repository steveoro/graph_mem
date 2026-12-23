# frozen_string_literal: true

# One label on one fact or one entity (Dream State R4-1a, docs/plans/done/knowledge-consolidation-plan.md item 1).
# Created or deleted, never updated; audited (Auditable), so each one a pass writes or removes has its audit row
# in the pass's change set and its Undo. A fact or an entity deleted takes its assignments (ON DELETE CASCADE).
# One row per (label, fact) and per (label, entity): a label given twice is the stronger origin's (RANK).
#
#   TopicAssignment.create!(topic_label: label, memory_observation: fact, source: "pass")
#   TopicAssignment.stronger?("operator", "pass") # => true
class TopicAssignment < ApplicationRecord
  include Auditable

  SOURCES = %w[pass operator agent].freeze
  # The origins from the weakest to the strongest: operator, then agent, then pass.
  RANK = %w[pass agent operator].freeze

  belongs_to :topic_label
  belongs_to :memory_observation, optional: true
  belongs_to :memory_entity, optional: true

  validates :source, inclusion: { in: SOURCES }
  validate :one_target

  before_update { raise ActiveRecord::ReadOnlyRecord, "a topic assignment is created or deleted, never updated" }

  # @param source [String]
  # @param other [String]
  # @return [Boolean] whether `source` ranks above `other`
  def self.stronger?(source, other) = RANK.index(source.to_s).to_i > RANK.index(other.to_s).to_i

  private

  def one_target
    return if memory_observation_id.nil? ^ memory_entity_id.nil?

    errors.add(:base, "an assignment labels exactly one fact or one entity")
  end
end
