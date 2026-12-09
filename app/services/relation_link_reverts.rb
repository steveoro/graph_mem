# frozen_string_literal: true

# The mention rule's self-correction (Dream State R3-3a, plan item 5), read by every run before it writes:
# what happened to the edges its runs wrote in the last AuditLog::MAX_AGE_DAYS, found through the audit
# rows of their `dream.relation_links` change sets. Ends are never read: an ended edge still exists, and an
# end (anyone's) means it stopped being true, not that it was wrong (answer 19).
#
# A gone edge is a **revert** when the audit row of its latest delete says so (#revert?):
# - an Undo of the edge's own run: an `undo` set whose `undo_of` is the run's set;
# - a delete by a person or an agent: a set of REVERT_KINDS (Explore's or the Relation vocabulary page's
#   Remove, `graph_delete` delete_relation, REST DELETE, a delete_relation row applied on Review or with
#   apply_maintenance_review), unless that set also deleted one of the edge's ends (an entity delete or a
#   merge) or created an edge between the same pair (a retype through review), or, for a review set, the
#   delete's reason is one of graph_mem's own (KEPT_REASONS: a relation_integrity duplicate, a retype).
# Any other set (a review policy, the sweep, a compaction, the scan's or the repairer's deletes) or none is
# never a revert. A delete an undo or redo repeats is read as the delete it repeats (#original).
#
# For each revert the pair gets a permanent suppression (source `reverted`, the pair key MentionLinks and
# the exception rows read), so it is never proposed again. Each verb's `applied_count` and `reverted_count`
# are its edges of the window applied after its `resumed_at`; a confirmed verb is suspended when reverted ÷
# applied reaches `relation_verb_max_revert_rate`, with at least MIN_APPLIED applied (both inclusive).
#
#   RelationLinkReverts.call # => { "applied" => 30, "reverted" => 6, "suppressed" => 2, "suspended" => ["add|knowledge_code"] }
module RelationLinkReverts
  KIND = "dream.relation_links"
  MIN_APPLIED = 10
  REVERT_KINDS = %w[explore.relation_remove graph.delete api.write review.apply review.bulk_apply review.group_apply].freeze
  UNDO_KINDS = %w[undo redo].freeze
  KEPT_REASONS = [ "duplicate", CompactionReviewApplier::RelationRetype::DELETION_REASON,
                   CompactionReviewApplier::RelationRetypeDependency::DELETION_REASON,
                   CompactionReviewApplier::RelationRetypeChoice::MOVE_REASON ].freeze
  SUPPRESSION_REASON = "reverted: a person or an agent removed the relation link"
  # The most undo/redo steps followed back to the delete they repeat.
  MAX_CHAIN = 10

  Edge = Data.define(:id, :set_id, :verb, :shape, :from_id, :to_id, :created_at) do
    def pair_key = RelationshipDiscoveryStrategy::MentionLinks.pair_key(from_id, to_id)
  end

  module_function

  # @param now [Time]
  # @return [Hash] the window's applied and reverted edges, the pairs newly suppressed, the verbs suspended
  def call(now: Time.current)
    edges = applied_edges(now - AuditLog::MAX_AGE_DAYS.days)
    reverted = reverted_edges(edges)
    { "applied" => edges.size, "reverted" => reverted.size, "suppressed" => suppress!(reverted), "suspended" => count!(edges, reverted) }
  end

  # @param since [Time]
  # @return [Array<Edge>] every edge the rule's runs created since then
  def applied_edges(since)
    sets = ChangeSet.where(kind: KIND, created_at: since..).select(:id)
    AuditLog.where(change_set_id: sets, auditable_type: "MemoryRelation", action: "create").map do |row|
      fields = row.changed_fields.to_h
      properties = fields["properties"].is_a?(Hash) ? fields["properties"] : {}
      Edge.new(id: row.auditable_id, set_id: row.change_set_id, verb: properties["verb"], shape: properties["shape"],
               from_id: fields["from_entity_id"], to_id: fields["to_entity_id"], created_at: row.created_at)
    end
  end

  # @param edges [Array<Edge>]
  # @return [Array<Edge>] those gone by a revert
  def reverted_edges(edges)
    gone = edges.map(&:id) - MemoryRelation.where(id: edges.map(&:id)).pluck(:id)
    return [] if gone.empty?

    deletes = AuditLog.where(auditable_type: "MemoryRelation", auditable_id: gone, action: "delete").order(:id).index_by(&:auditable_id)
    edges.select do |edge|
      row = deletes[edge.id]
      row && row.created_at >= edge.created_at && revert?(edge, row)
    end
  end

  # @param edge [Edge]
  # @param row [AuditLog] the edge's latest delete
  # @return [Boolean]
  def revert?(edge, row)
    set, row = original(edge, ChangeSet.find_by(id: row.change_set_id), row)
    return set == :run unless set.is_a?(ChangeSet)
    return false unless REVERT_KINDS.include?(set.kind)
    return false if set.kind.start_with?("review.") && KEPT_REASONS.include?(row&.reason)

    ends = [ edge.from_id, edge.to_id ]
    AuditLog.where(change_set_id: set.id, auditable_type: %w[MemoryEntity MemoryRelation], action: %w[create delete]).none? do |other|
      if other.auditable_type == "MemoryEntity"
        other.action == "delete" && ends.include?(other.auditable_id)
      else
        fields = other.changed_fields.to_h
        other.action == "create" && [ fields["from_entity_id"], fields["to_entity_id"] ].sort == ends.sort
      end
    end
  end

  # An undo or redo that deletes the edge repeats an earlier delete: the set whose create it inverted
  # restored the edge, by inverting a delete in the set that one undid. Followed back to an original set.
  #
  # @return [Array(ChangeSet, AuditLog)], [:run, nil] for an Undo of the edge's own run, or [nil, nil]
  def original(edge, set, row)
    MAX_CHAIN.times do
      return [ set, row ] unless set && UNDO_KINDS.include?(set.kind)
      return [ :run, nil ] if set.undo_of_id == edge.set_id

      set = ChangeSet.find_by(id: ChangeSet.where(id: set.undo_of_id).select(:undo_of_id))
      row = set && AuditLog.find_by(change_set_id: set.id, auditable_type: "MemoryRelation", auditable_id: edge.id, action: "delete")
    end
    [ nil, nil ]
  end

  # @param reverted [Array<Edge>]
  # @return [Integer] the pairs suppressed now (a pair already permanently suppressed is left as it is)
  def suppress!(reverted)
    keys = reverted.map(&:pair_key).uniq
    report_type = RelationshipDiscoveryStrategy::MentionLinks::SUPPRESSION_REPORT_TYPE
    held = MaintenanceReportSuppression.where(report_type: report_type, signature: keys, expires_at: nil).pluck(:signature)
    (keys - held).each do |key|
      MaintenanceReportSuppression.replace!(report_type: report_type, signature: key, kind: "relationship_proposal",
                                            reason: SUPPRESSION_REASON, source: "reverted")
    end
    (keys - held).size
  end

  # @param edges [Array<Edge>]
  # @param reverted [Array<Edge>]
  # @return [Array<String>] the "verb|shape" keys suspended now
  def count!(edges, reverted)
    reverted_ids = reverted.to_set(&:id)
    by_verb = edges.group_by { |edge| [ edge.verb, edge.shape ] }
    rate = AppSettings.review_number(:relation_verb_max_revert_rate)
    RelationVerb.find_each.filter_map do |row|
      mine = by_verb.fetch([ row.verb, row.shape ], []).select { |edge| row.resumed_at.nil? || edge.created_at > row.resumed_at }
      applied = mine.size
      removed = mine.count { |edge| reverted_ids.include?(edge.id) }
      row.update!(applied_count: applied, reverted_count: removed) unless [ row.applied_count, row.reverted_count ] == [ applied, removed ]
      next unless row.status == "confirmed" && applied >= MIN_APPLIED && removed * 100 >= rate * applied

      "#{row.verb}|#{row.shape}" if RelationVerbDecision.suspend(row).ok
    end
  end
end
