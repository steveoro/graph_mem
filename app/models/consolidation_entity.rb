# frozen_string_literal: true

# The knowledge consolidation pass's state for one entity (Dream State R4-1a, docs/plans/done/knowledge-consolidation-plan.md
# item 3): the SHA-256 of the name, type and description it answered, the attempts and when it was classified.
# Not audited and never exported; Relabel deletes it.
#
#   ConsolidationEntity.find_by(memory_entity_id: entity.id)&.classified_at
class ConsolidationEntity < ApplicationRecord
  belongs_to :memory_entity

  validates :content_sha, presence: true
end
