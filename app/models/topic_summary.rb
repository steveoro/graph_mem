# frozen_string_literal: true

# The summary of one label's facts on one entity with a long fact list (Dream State R4-3a,
# docs/plans/done/knowledge-consolidation-plan.md item 6), written by KnowledgeConsolidation::Summarizer and shown on
# `get_entities`' topic outline and on `search`'s topic listing. One row per (entity, label), rewritten when
# `facts_digest` changes. Not audited and never exported; an entity deleted takes its rows (ON DELETE CASCADE).
#
#   TopicSummary.texts([ hub.id ], TopicLabels::Effective.new)[[ hub.id, release.id ]]
#   # => "Each release bumps the minor version."
class TopicSummary < ApplicationRecord
  # The longest summary stored; a longer answer is dropped.
  MAX_LENGTH = 450

  belongs_to :memory_entity
  belongs_to :topic_label

  validates :summary, presence: true, length: { maximum: MAX_LENGTH }
  validates :facts_digest, :summarized_at, presence: true

  # Each entity's summaries, under the label as read: a variant's row reads as its canonical label's, and where both
  # have one the larger group's is shown (the row whose own label sits on more of the entity's active facts).
  #
  # @param entity_ids [Array<Integer>]
  # @param effective [TopicLabels::Effective]
  # @return [Hash{Array(Integer, Integer) => String}] summary by [ entity id, canonical label id ]
  def self.texts(entity_ids, effective)
    rows = where(memory_entity_id: entity_ids).order(:id).pluck(:memory_entity_id, :topic_label_id, :summary)
    groups = rows.group_by { |entity_id, label_id, _text| [ entity_id, effective.canonical(label_id)&.id ] }.select { |key, _rows| key.last }
    sizes = groups.values.any?(&:many?) ? group_sizes(entity_ids) : {}
    groups.transform_values { |list| list.max_by { |entity_id, label_id, _text| sizes.fetch([ entity_id, label_id ], 0) }.last }
  end

  # @return [Hash{Array(Integer, Integer) => Integer}] active facts by [ entity id, label row id ]
  def self.group_sizes(entity_ids)
    TopicAssignment.joins(:memory_observation).merge(MemoryObservation.active).where(memory_observations: { memory_entity_id: entity_ids })
                   .group("memory_observations.memory_entity_id", :topic_label_id).count
  end
  private_class_method :group_sizes
end
