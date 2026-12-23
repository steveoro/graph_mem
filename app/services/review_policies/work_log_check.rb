# frozen_string_literal: true

module ReviewPolicies
  # Whether a pending pair row is about a work log, which nothing outdates or contradicts (Dream State R4-3b,
  # docs/plans/done/knowledge-consolidation-plan.md item 7), by the generators' own rule: FactSupersede::LegacyGuard#work_log?
  # for the older fact of a `fact_supersede` row (one a search term found too), ContradictionDetector.work_logs for
  # either fact of a `contradiction` row. The generators make no such row since R4-2; one queued before its facts had
  # a kind stays pending until this check. Beside ThemeCheck.
  #
  # Not applicable: another kind of row, a fact gone or inactive (the Dangling policy's), and every row with
  # knowledge consolidation off.
  #
  #   ReviewPolicies::WorkLogCheck.status(row) # => :dismiss, :keep or :not_applicable
  #   ReviewPolicies::WorkLogCheck.reason(row) # => "a work log is never outdated or contradicted", or nil
  module WorkLogCheck
    REASON = "a work log is never outdated or contradicted"

    module_function

    # @param row [MaintenanceReportRow]
    # @param enabled [Boolean] knowledge consolidation is on; read once by a caller that loops
    # @return [Symbol]
    def status(row, enabled: KnowledgeConsolidation.enabled?)
      return :not_applicable if !enabled || SubjectCheck::KINDS.exclude?(row.kind)

      payload = row.effective_payload.to_h.deep_stringify_keys
      contradiction = row.kind == "contradiction"
      first, second = SubjectCheck.active_pair(*payload.values_at(*(contradiction ? %w[observation_id_1 observation_id_2] : %w[fact_observation_id observation_id])))
      return :not_applicable unless first && second

      work_log = contradiction ? ContradictionDetector.work_logs([ first, second ]).any? : FactSupersede::LegacyGuard.new(first).work_log?(second)
      work_log ? :dismiss : :keep
    end

    # @param row [MaintenanceReportRow]
    # @param enabled [Boolean]
    # @return [String, nil] the dismissal reason, nil when the row isn't to be dismissed
    def reason(row, enabled: KnowledgeConsolidation.enabled?)
      REASON if status(row, enabled: enabled) == :dismiss
    end
  end
end
