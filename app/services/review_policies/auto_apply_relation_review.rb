# frozen_string_literal: true

module ReviewPolicies
  # Applies `relation_review` rows on a Project's `depends_on` (relation lifecycle plan, item 7 and
  # answer 6). Off by default. Applying ends the relation (CompactionReviewApplier::RelationReview):
  # the removal fact as its reason, its replacement linked when the fact names one. The policy ends
  # an edge only when the fact names the entity as what was removed; any doubt leaves the row for the
  # operator:
  #
  # 1. *The allow rule:* RemovalEvidence::ObjectParse says the entity is the removal's object
  #    ("removed SynthLib", "dropped the SynthLib gem"). "migrated away from OldLib to SynthLib",
  #    "SynthLib was removed" or "removed SynthLib's wrapper" are left.
  # 2. *The block list:* the fact also names the entity right after a REPLACEMENT_MARKERS entry
  #    ("removed the SynthLib gem and switched to SynthLib 3").
  # 3. *A newer use fact wins:* a fact of the project newer than the removal fact (valid_from when
  #    both have one, else created_at) names the entity with a use phrase (DependencyEvidence::
  #    USE_PATTERN) and no removal phrase; a read capped at DependencyEvidence::SCAN_LIMIT counts as one.
  # 4. *A revert sticks:* the relation's audit rows of the last AuditLog::MAX_AGE_DAYS hold a
  #    reactivation (status from ended to active), by any actor: an Undo of a run, the entity panel's
  #    Reactivate, a graph_write re-add.
  #
  # Never a `part_of` row (its apply swaps the library out of the project's scope): it isn't a
  # candidate, and one that reached the apply would be refused. The AutoApply hard rule is lifted for
  # this kind only. CompactionReviewService.apply takes the membership lock before the row lock; a busy
  # lock counts as busy and ends the step for this run. At most 100 per run.
  #
  #   ReviewPolicies::AutoApplyRelationReview.new.call
  #   # => { "acted" => 2, "skipped" => 1, "busy" => 0, "refused" => 0, "change_sets" => ["…"] }
  class AutoApplyRelationReview < AutoApply
    PER_RUN = 100
    KIND = CompactionReviewApplier::RelationReview::KIND
    DEPENDS_ON = RemovalEvidence::DEPENDS_ON
    # Rule 2: the entity named right after one of these (fillers allowed) is a replacement too. "…"
    # stands for up to three words, as in RemovalEvidence::PHRASES. Shown in the policy's help text.
    REPLACEMENT_MARKERS = [ "replaced … with", "replaced … by", "switched to", "migrated to", "moved to", "upgraded to",
                            "in favour of", "in favor of" ].freeze
    MARKERS_SOURCE = REPLACEMENT_MARKERS.map { |marker| RemovalEvidence.phrase_source(marker) }.join("|")

    # Rule 2.
    # @param text [String] the removal fact
    # @param entity [MemoryEntity] the entity the row's relation reaches
    # @return [Boolean] the text names the entity right after a replacement marker
    def self.named_as_replacement?(text, entity)
      parse = RemovalEvidence::ObjectParse
      EntityTerms.for(entity).any? do |term|
        text.to_s.match?(/\b(?:#{MARKERS_SOURCE})\s+#{parse::FILLERS}#{parse.term_source(term)}(?=\W|\z)/i)
      end
    end

    # Rule 3. The candidates are DependencyEvidence's (the project's facts naming the entity, capped);
    # a fact names it as RemovalEvidence reads it, since a global library is in no project's keyword path.
    # @param entity [MemoryEntity]
    # @param project [MemoryEntity] the Project root
    # @param removal [MemoryObservation] the row's fact
    # @return [Boolean] a newer use fact exists, or the read was capped
    def self.newer_use_fact?(entity, project, removal)
      candidates = DependencyEvidence.candidates(entity, project)
      return true if candidates.size >= DependencyEvidence::SCAN_LIMIT

      candidates.any? do |fact|
        text = fact.content.to_s
        fact.id != removal.id && newer?(fact, removal) && DependencyEvidence::USE_PATTERN.match?(text) &&
          !RemovalEvidence::REMOVAL_PATTERN.match?(text) && RemovalEvidence.names?(fact, entity)
      end
    end

    # @return [Boolean] `fact` is newer than `other`: by valid_from when both have one and they differ,
    #   else by created_at, else by id
    def self.newer?(fact, other)
      [ ([ fact.valid_from, other.valid_from ] if fact.valid_from && other.valid_from),
        [ fact.created_at, other.created_at ], [ fact.id, other.id ] ].each do |mine, theirs|
        return mine > theirs if mine && theirs && mine != theirs
      end
      false
    end

    # Rule 4: the relations reactivated (an `update` taking `status` from ended to active) in the
    # last AuditLog::MAX_AGE_DAYS, by any actor.
    # @param relation_ids [Array<Integer>]
    # @return [Set<Integer>]
    def self.reactivated_ids(relation_ids)
      return Set.new if relation_ids.empty?

      AuditLog.where(auditable_type: MemoryRelation.name, auditable_id: relation_ids, action: "update")
              .where(created_at: AuditLog::MAX_AGE_DAYS.days.ago..)
              .where("JSON_VALUE(changed_fields, '$.status.from') = ? AND JSON_VALUE(changed_fields, '$.status.to') = ?",
                     MemoryRelation::ENDED_STATUS, MemoryRelation::ACTIVE_STATUS)
              .distinct.pluck(:auditable_id).to_set
    end

    private

    # The AutoApply hard rule, lifted for this kind only.
    def applicable_kind?(kind)
      kind == KIND || super
    end

    def eligible
      MaintenanceReportRow.active.where(kind: KIND).where("JSON_VALUE(payload, '$.relation_type') = ?", DEPENDS_ON)
    end

    # The rows the rules leave count as skipped and aren't taken, so a backlog of left rows never
    # hides the ones behind it from the PER_RUN cap.
    def candidates
      rows = eligible.order(priority: :desc, id: :asc).to_a
      reactivated = self.class.reactivated_ids(rows.map { |row| row.effective_payload["relation_id"].to_i })
      rows.each_with_object([]) do |row, picked|
        break picked if picked.size >= self.class::PER_RUN

        left_for_operator?(row, reactivated) ? @stats["skipped"] += 1 : picked << row
      end
    end

    # The rules are read again on the live rows first: an operator action in between wins.
    def with_locked_row(row)
      return if @stopped
      return @stats["refused"] += 1 unless applicable_kind?(row.kind) && depends_on?(row)
      return @stats["skipped"] += 1 if left_for_operator?(row)

      result = CompactionReviewService.apply(row.row_uuid, {}, report_type: row.report_type)
      @stats[result[:success] ? "acted" : "skipped"] += 1
    rescue ActiveRecord::StatementInvalid => e
      raise unless TransientDbError.busy?(e)

      @stats["busy"] += 1
    end

    def depends_on?(row)
      row.effective_payload["relation_type"].to_s == DEPENDS_ON
    end

    # A row whose relation or fact is gone, ended or changed is left to the apply, which answers it
    # as a stale row (the Dangling policy, earlier in the run, dismisses most of them).
    def left_for_operator?(row, reactivated = nil)
      payload = row.effective_payload
      relation = MemoryRelation.active.find_by(id: payload["relation_id"].to_i, relation_type: DEPENDS_ON)
      fact = MemoryObservation.active.find_by(id: payload.dig("evidence", "observation_id").to_i)
      project = relation&.from_entity
      entity = relation&.to_entity
      return false unless fact && project && entity

      !RemovalEvidence::ObjectParse.call(fact.content, entity: entity, project: project).object ||
        self.class.named_as_replacement?(fact.content, entity) ||
        self.class.newer_use_fact?(entity, project, fact) ||
        (reactivated || self.class.reactivated_ids([ relation.id ])).include?(relation.id)
    end
  end
end
