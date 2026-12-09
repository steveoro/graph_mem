# frozen_string_literal: true

# What the mention rule's last link pass wrote (Dream State R3-3a, plan item 5's digest): the newest
# `dream.relation_links` change set, its summary line for the Dream State card (System › Activity lists the
# same set with its Undo), and its edges for the Relation vocabulary page's list of the last pass's edges, each with its
# verb, its two entities and the fact it came from.
#
#   RelationLinkDigest.line  # => { summary: "3 relation links: add 2, fix 1", at: <Time>, uuid: "…", undone: false }
#   RelationLinkDigest.links # => [#<data Link relation=#<MemoryRelation …>, verb="add", fact=#<MemoryObservation …>>]
module RelationLinkDigest
  Link = Data.define(:relation, :verb, :fact)

  module_function

  # @return [ChangeSet, nil] the newest pass's change set
  def latest = ChangeSet.where(kind: RelationLinkReverts::KIND).order(created_at: :desc, id: :desc).first

  # @return [Hash, nil] `{ summary:, at:, uuid:, undone: }` of the newest pass, nil before the first
  def line
    set = latest
    set && { summary: set.summary, at: set.created_at, uuid: set.uuid, undone: set.undone_at.present? }
  end

  # @param set [ChangeSet, nil] a `dream.relation_links` change set
  # @return [Array<Link>] its edges that still exist, active or ended
  def links(set = latest)
    return [] unless set

    ids = AuditLog.where(change_set_id: set.id, auditable_type: "MemoryRelation", action: "create").select(:auditable_id)
    relations = MemoryRelation.where(id: ids).includes(:from_entity, :to_entity).order(:id).to_a
    facts = MemoryObservation.where(id: relations.map { |relation| relation.properties.to_h["observation_id"] }).index_by(&:id)
    relations.map do |relation|
      Link.new(relation: relation, verb: relation.properties.to_h["verb"], fact: facts[relation.properties.to_h["observation_id"]])
    end
  end
end
