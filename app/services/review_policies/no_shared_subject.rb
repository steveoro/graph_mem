# frozen_string_literal: true

module ReviewPolicies
  # Dismisses pending pair rows by their keyword paths (1.78.0, SubjectCheck): contradiction rows
  # the detector would no longer pair, "Outdated by a fact" rows for unrelated facts (judged ones too,
  # since 1.80.0; since 1.96.1 also two facts on one entity whose LLM words share nothing), and
  # unjudged ones that aren't the same fact with a different detail (1.82.0).
  # Then, with knowledge consolidation on (Dream State R4-2), the rows whose facts share no theme (ThemeCheck).
  # Cleans the backlog the generators seeded before they read the paths, or before the facts had labels. The path
  # checks are off with fact keywords off. No suppression: a fact whose text changes is judged again.
  # Reverse: Undo the run, or Restore the row.
  class NoSharedSubject < Base
    private

    def verb = "dismissed"

    def enabled?
      super && (keywords? || !pairing.nil?)
    end

    def candidates
      MaintenanceReportRow.pending.where(kind: SubjectCheck::KINDS).find_each.lazy
                          .select { |row| (keywords? && SubjectCheck.status(row) == :dismiss) || ThemeCheck.status(row, pairing: pairing) == :dismiss }
                          .first(PER_RUN)
    end

    def act(row)
      return false unless %w[active ignored].include?(row.status)

      reason = (SubjectCheck.reason(row) if keywords?) || ThemeCheck.reason(row, pairing: pairing)
      return false unless reason

      change!(row, { status: "dismissed", dismissed_at: Time.current, resolution_reason: reason, expires_at: nil })
    end

    # Both read once per run.
    def keywords?
      return @keywords if defined?(@keywords)

      @keywords = AppSettings.fact_keywords_enabled?
    end

    # @return [TopicLabels::Pairing, nil] one instance for every row; nil with knowledge consolidation off
    def pairing
      return @pairing if defined?(@pairing)

      @pairing = TopicLabels::Pairing.build
    end
  end
end
