# frozen_string_literal: true

module KnowledgeConsolidation
  # The kind each fact reads as (Dream State R4-2, docs/plans/done/knowledge-consolidation-plan.md item 2): a fact with
  # `perspective: "experience"` is a work log; the fix side of an `agent` or `operator` "fixed by" link is a fix; else
  # the kind the pass stored, while the fact still has the text it was given for. Two queries, whatever the count.
  # It doesn't look at knowledge_consolidation_enabled: its callers do.
  #
  #   KnowledgeConsolidation::Kinds.read(facts)                         # => { 12 => "fix", 15 => "issue" }
  #   KnowledgeConsolidation::Kinds.scope(%w[issue fix]).active.count   # the same rules, as SQL (search's `kinds`)
  module Kinds
    WORK_LOG = "work_log"
    FIX = "fix"
    ISSUE = "issue"
    # #read's rules as one SQL expression over memory_observations: the perspective, a stated link through the index on
    # fix_observation_id, then the stored kind while its digest is the text's.
    KIND_SQL = <<~SQL.squish.freeze
      CASE WHEN memory_observations.perspective = 'experience' THEN 'work_log'
      WHEN EXISTS (SELECT 1 FROM fact_resolutions WHERE fact_resolutions.fix_observation_id = memory_observations.id
        AND fact_resolutions.source IN ('agent', 'operator')) THEN 'fix'
      ELSE (SELECT consolidation_facts.kind FROM consolidation_facts WHERE consolidation_facts.memory_observation_id = memory_observations.id
        AND consolidation_facts.content_sha = SHA2(memory_observations.content, 256)) END
    SQL

    module_function

    # The read tools' `kinds` parameter.
    #
    # @param values [Array<String>, nil] kinds as given
    # @return [Array<String>, nil] them, each once; nil when none is given
    # @raise [GraphMem::InvalidArgumentsError] for a value that isn't one of KINDS
    def validate!(values)
      return nil if values.nil? || (values.respond_to?(:empty?) && values.empty?)

      kinds = Array(values).map { |value| value.to_s.strip.downcase }.uniq
      unknown = kinds - KINDS
      return kinds if unknown.empty?

      raise GraphMem::InvalidArgumentsError, "kinds must be among #{KINDS.join(', ')}; received #{unknown.join(', ')}."
    end

    # @param kinds [Array<String>] some of KINDS
    # @return [ActiveRecord::Relation<MemoryObservation>] the facts, of any status, that #read gives one of them
    def scope(kinds) = MemoryObservation.where("#{KIND_SQL} IN (?)", kinds)

    # @param facts [Array<MemoryObservation>]
    # @param fixes [Set<Integer>, nil] the facts on the fix side of a stated link, when the caller has read them
    #   (FactResolutions::Reader); nil reads them here
    # @param known_only [Boolean] true leaves out a work log that no pass has seen and no stated link names: the read
    #   tools show no `kind` on a fact nothing was written about, so data with no labels reads as before R4
    # @return [Hash{Integer => String}] one of KINDS by fact id; a fact with no known kind is absent
    def read(facts, fixes: nil, known_only: false)
      ids = facts.map(&:id)
      return {} if ids.empty?

      stored = ConsolidationFact.where(memory_observation_id: ids).pluck(:memory_observation_id, :kind, :content_sha).to_h { |id, *rest| [ id, rest ] }
      fixes ||= FactResolution.stated.where(fix_observation_id: ids).distinct.pluck(:fix_observation_id).to_set
      facts = facts.select { |fact| stored.key?(fact.id) || fixes.include?(fact.id) } if known_only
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
