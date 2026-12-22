# frozen_string_literal: true

module KnowledgeConsolidation
  # The kind each fact reads as (Dream State R4-2, docs/plans/knowledge-consolidation-plan.md item 2): a fact with
  # `perspective: "experience"` is a work log; the fix side of an `agent` or `operator` "fixed by" link is a fix; else
  # the kind the pass stored, while the fact still has the text it was given for. Two queries, whatever the count.
  # It doesn't look at knowledge_consolidation_enabled: its callers do.
  #
  #   KnowledgeConsolidation::Kinds.read(facts) # => { 12 => "fix", 15 => "issue" }
  module Kinds
    WORK_LOG = "work_log"
    FIX = "fix"
    ISSUE = "issue"

    module_function

    # @param facts [Array<MemoryObservation>]
    # @return [Hash{Integer => String}] one of KINDS by fact id; a fact with no known kind is absent
    def read(facts)
      ids = facts.map(&:id)
      return {} if ids.empty?

      stored = ConsolidationFact.where(memory_observation_id: ids).where.not(kind: nil)
                                .pluck(:memory_observation_id, :kind, :content_sha).to_h { |id, *rest| [ id, rest ] }
      fixes = FactResolution.stated.where(fix_observation_id: ids).distinct.pluck(:fix_observation_id).to_set
      facts.each_with_object({}) do |fact, kinds|
        kind = derived(fact, fixes) || stored_kind(fact, stored[fact.id])
        kinds[fact.id] = kind if kind
      end
    end

    def derived(fact, fixes)
      return WORK_LOG if fact.perspective == "experience"

      FIX if fixes.include?(fact.id)
    end

    def stored_kind(fact, state)
      kind, sha = state
      kind if kind && sha == KnowledgeConsolidation.sha(fact.content)
    end
    private_class_method :derived, :stored_kind
  end
end
