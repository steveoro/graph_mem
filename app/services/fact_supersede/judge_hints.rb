# frozen_string_literal: true

module FactSupersede
  # What the judge is told about a fact and its candidates besides their texts (Dream State R4-2,
  # docs/plans/done/knowledge-consolidation-plan.md item 7): each one's kind (KnowledgeConsolidation::Kinds) and the topic
  # labels each candidate shares with the fact, aspects and too common themes included. Own labels only. It is all
  # prompt data: a label is an LLM's, an agent's or the operator's word.
  #
  # The cloud rule for labels holds here too: while the judge's chain names a cloud provider, a label is read and
  # listed as a cloud-capable project's prompt may list it (TopicLabelMatch#read, #listable?), so another project's
  # words never reach it.
  #
  #   hints = FactSupersede::JudgeHints.build(fact, candidates) # => nil with knowledge consolidation off
  #   hints.data(batch)          # => '{"fact_kind":"fix","statements":[{"id":15,"kind":"issue","shared_labels":["billing"]}]}'
  #   hints.resolvable_ids(batch) # => [15]
  class JudgeHints
    # @param fact [MemoryObservation]
    # @param candidates [Array<Candidate>]
    # @return [JudgeHints, nil] nil with knowledge consolidation off, or with nothing to judge
    def self.build(fact, candidates)
      new(fact, candidates.map(&:observation)) if candidates.any? && KnowledgeConsolidation.enabled?
    end

    def initialize(fact, observations)
      @fact = fact
      @kinds = KnowledgeConsolidation::Kinds.read([ fact, *observations ])
      @shared = shared_labels(observations)
    end

    # @param batch [Array<Candidate>]
    # @return [String, nil] JSON; nil when no kind and no shared label of the batch is known
    def data(batch)
      statements = batch.filter_map do |candidate|
        id = candidate.observation.id
        entry = { kind: @kinds[id], shared_labels: @shared[id].presence }.compact
        { id: id, **entry } if entry.any?
      end
      hints = { fact_kind: @kinds[@fact.id], statements: statements.presence }.compact
      JSON.generate(hints) if hints.any?
    end

    # @param batch [Array<Candidate>]
    # @return [Array<Integer>] the statements the judge may answer "resolves" for: older issues, when the fact is a fix
    def resolvable_ids(batch)
      return [] unless @kinds[@fact.id] == KnowledgeConsolidation::Kinds::FIX

      batch.map(&:observation).select { |row| @kinds[row.id] == KnowledgeConsolidation::Kinds::ISSUE && row.older_than?(@fact) }.map(&:id)
    end

    private

    # @return [Hash{Integer => Array<String>}] by observation id, aspects first
    def shared_labels(observations)
      held = TopicAssignment.where(memory_observation_id: [ @fact.id, *observations.map(&:id) ])
                            .pluck(:memory_observation_id, :topic_label_id).group_by(&:first)
      return {} unless held.key?(@fact.id) && held.size > 1

      match = TopicLabelMatch.new(project_id: @fact.fact_project_id, cloud_capable: Llm::Router.cloud_chain?(:judge))
      read = held.transform_values { |rows| rows.filter_map { |_id, label_id| (label = match.label(label_id)) && match.read(label) }.uniq }
      mine = read.delete(@fact.id)
      read.transform_values do |labels|
        (labels & mine).select { |label| match.listable?(label, own: true) }
                       .sort_by { |label| [ label.aspect? ? 0 : 1, label.label ] }.map(&:label)
      end
    end
  end
end
