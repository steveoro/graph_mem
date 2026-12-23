# frozen_string_literal: true

# A "fixed by" link (Dream State R4-1a, docs/plans/done/knowledge-consolidation-plan.md item 7; approval item A9):
# the fix fact resolves the problem the issue fact reports. One row per pair; created or deleted, never
# updated; audited (Auditable), so its audit rows join the open change set. Either fact deleted takes the row
# (ON DELETE CASCADE). R4-2's link step writes source `pass` (KnowledgeConsolidation::Resolutions), R4-3b's `fixes`
# source `agent`; `operator` is reserved.
#
#   FactResolution.create!(issue_observation: issue, fix_observation: fix, source: "pass")
class FactResolution < ApplicationRecord
  include Auditable

  SOURCES = TopicAssignment::SOURCES

  # The links someone stated (never the pass's): their fix side reads as a `fix`, whatever kind the pass gave it.
  scope :stated, -> { where(source: %w[agent operator]) }

  belongs_to :issue_observation, class_name: "MemoryObservation"
  belongs_to :fix_observation, class_name: "MemoryObservation"

  validates :source, inclusion: { in: SOURCES }
  validates :fix_observation_id, uniqueness: { scope: :issue_observation_id }
  validate :not_self

  before_update { raise ActiveRecord::ReadOnlyRecord, "a fact resolution is created or deleted, never updated" }

  private

  def not_self
    errors.add(:fix_observation, "can't fix itself") if issue_observation_id && issue_observation_id == fix_observation_id
  end
end
