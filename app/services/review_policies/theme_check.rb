# frozen_string_literal: true

module ReviewPolicies
  # Whether a pending pair row is about two facts the theme rule no longer lets pair (Dream State R4-2,
  # docs/plans/knowledge-consolidation-plan.md item 7; TopicLabels::Pairing, with the generators' own exceptions): both
  # have themes, none shared that counts, and the row's distance is past the near bypass. A pair row is often older
  # than its facts' labels, which the idle pass writes later. Beside SubjectCheck, whose subjects are keyword paths.
  #
  # Not applicable: another kind of row, a row a search term found, a fact gone or inactive (the Dangling policy's),
  # and every row with knowledge consolidation off. A key-value contradiction is kept whatever its themes.
  #
  #   ReviewPolicies::ThemeCheck.status(row) # => :dismiss, :keep or :not_applicable
  #   ReviewPolicies::ThemeCheck.reason(row) # => "the facts share no theme", or nil
  module ThemeCheck
    REASON = TopicLabels::Pairing::REASON

    module_function

    # @param row [MaintenanceReportRow]
    # @param pairing [TopicLabels::Pairing, nil] pass one instance around in a loop (the row's facts are read anew)
    # @return [Symbol]
    def status(row, pairing: TopicLabels::Pairing.build)
      return :not_applicable if pairing.nil? || SubjectCheck::KINDS.exclude?(row.kind)

      payload = row.effective_payload.to_h.deep_stringify_keys
      return :not_applicable if payload.dig("signals", "term").present?

      row.kind == "contradiction" ? contradiction_status(payload, pairing) : fact_supersede_status(payload, pairing)
    end

    # @param row [MaintenanceReportRow]
    # @param pairing [TopicLabels::Pairing, nil]
    # @return [String, nil] the dismissal reason, nil when the row isn't to be dismissed
    def reason(row, pairing: TopicLabels::Pairing.build)
      REASON if status(row, pairing: pairing) == :dismiss
    end

    def contradiction_status(payload, pairing)
      first, second = active_pair(payload["observation_id_1"], payload["observation_id_2"])
      return :not_applicable unless first && second

      pairing.load([ first, second ])
      ContradictionDetector.themes_allow?(first, second, distance: payload["distance"]&.to_f, pairing: pairing) ? :keep : :dismiss
    end

    def fact_supersede_status(payload, pairing)
      fact, observation = active_pair(payload["fact_observation_id"], payload["observation_id"])
      return :not_applicable unless fact && observation

      pairing.load([ fact, observation ]).pairs?(fact, observation, distance: payload.dig("signals", "distance")&.to_f) ? :keep : :dismiss
    end

    # @return [Array(MemoryObservation, MemoryObservation), Array(nil, nil)] the active ones, in order
    def active_pair(first_id, second_id)
      MemoryObservation.active.where(id: [ first_id, second_id ].map(&:to_i)).includes(:memory_entity).index_by(&:id)
                       .values_at(first_id.to_i, second_id.to_i)
    end
    private_class_method :contradiction_status, :fact_supersede_status, :active_pair
  end
end
