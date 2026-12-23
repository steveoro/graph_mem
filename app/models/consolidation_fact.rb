# frozen_string_literal: true

# The knowledge consolidation pass's state for one fact (Dream State R4-1a, docs/plans/done/knowledge-consolidation-plan.md
# item 2): the kind it answered, the SHA-256 of the text it answered (another text makes the fact pending again),
# the attempts and when it was classified. Not audited and never exported: an Undo leaves it, so the next pass
# doesn't ask again; Relabel deletes it on purpose. `resolutions_checked_at` is R4-2's link step's.
#
#   ConsolidationFact.find_by(memory_observation_id: fact.id)&.kind # => "rule"
class ConsolidationFact < ApplicationRecord
  belongs_to :memory_observation

  validates :kind, inclusion: { in: KnowledgeConsolidation::KINDS }, allow_nil: true
  validates :content_sha, presence: true
end
