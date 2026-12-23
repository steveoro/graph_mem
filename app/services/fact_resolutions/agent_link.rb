# frozen_string_literal: true

module FactResolutions
  # The `fixes` of `graph_write`'s create_observation (Dream State R4-3b, docs/plans/done/knowledge-consolidation-plan.md
  # item 5, "Labels on write"; approval item A10): the ids of the facts a new fact resolves, one `fact_resolutions` row
  # each, `source: agent`, in the write's transaction and change set. Nothing else is stored: the new fact reads as a
  # `fix` from the link (KnowledgeConsolidation::Kinds). A fact in a project may fix active facts of that project (its
  # root's included) or global ones, a global fact global ones only. Any other id refuses the whole call, since a wrong
  # id points at another fact. With knowledge consolidation off nothing is checked or written, and the ids are listed.
  #
  #   links = FactResolutions::AgentLink.prepare(operations)   # => nil when no fact has `fixes`
  #   links.link!(fact, [ 1747 ])                              # => { fixes_linked: [ 1747 ] }
  class AgentLink
    # Distinct ids one fact takes.
    MAX_FIXES = 5
    OFF = "links are off on this server"
    NEXT_MOVE = "Some `fixes` were dropped (see `fixes_dropped`); the facts are saved."
    REFUSED_NEXT_MOVE = "Nothing was written. Find the ids of active facts of this project, or global ones, with `search` or " \
                        "`get_entities`, or leave `fixes` out."

    # @param operations [Array<Hash>] normalized operations (GraphMutationBatch.normalize_operations)
    # @return [AgentLink, nil] nil when no create_observation gives `fixes`: nothing is read then
    # @raise [GraphMem::InvalidArgumentsError] for `fixes` that isn't a list of integers
    def self.prepare(operations)
      ids = operations.select { |operation| operation[:type] == "create_observation" }.flat_map do |operation|
        fixes = operation[:attributes][:fixes]
        next fixes.to_a if fixes.nil? || (fixes.is_a?(Array) && fixes.all?(Integer))

        raise GraphMem::InvalidArgumentsError, "create_observation[#{operation[:index]}]: fixes must be a list of integers (fact ids)."
      end
      new if ids.any?
    end

    def initialize
      @enabled = KnowledgeConsolidation.enabled?
      @dropped = false
    end
    private_class_method :new

    # Inside the write's transaction, once every operation of the call has run.
    #
    # @param fact [MemoryObservation] a fact the call created
    # @param ids [Array<Integer>, nil] its `fixes`
    # @return [Hash] `fixes_linked`, or `fixes_dropped` with knowledge consolidation off; empty for a fact with no `fixes`
    # @raise [McpGraphMemErrors::OperationFailed] (validation) naming the ids it can't fix, or more than MAX_FIXES
    def link!(fact, ids)
      return {} if ids.blank?

      ids = ids.uniq
      unless @enabled
        @dropped = true
        return { fixes_dropped: ids.map { |id| { id: id, reason: OFF } } }
      end

      refuse!("fixes takes at most #{MAX_FIXES} facts; received #{ids.size}: #{ids.join(', ')}.") if ids.size > MAX_FIXES
      problems = problems(fact, ids)
      refuse!("fixes names facts this one can't resolve: #{problems.join(', ')}.") if problems.any?
      ids.each { |id| FactResolution.create!(issue_observation_id: id, fix_observation: fact, source: "agent") }
      { fixes_linked: ids }
    end

    # @return [String, nil] the result's `next_move` once an id was dropped
    def next_move = (NEXT_MOVE if @dropped)

    private

    # @return [Array<String>] each id the fact can't fix, with why
    def problems(fact, ids)
      found = MemoryObservation.where(id: ids - [ fact.id ]).includes(:memory_entity).index_by(&:id)
      project_id = fact.fact_project_id
      ids.filter_map do |id|
        issue = found[id]
        why =
          if issue.nil? then "no such fact"
          elsif !issue.active? then "no longer active"
          elsif [ nil, project_id ].exclude?(issue.fact_project_id) then project_id ? "in another project" : "in a project, and this fact is global"
          end
        "#{id} (#{why})" if why
      end
    end

    def refuse!(message)
      raise McpGraphMemErrors::OperationFailed.new(message, category: "validation", next_move: REFUSED_NEXT_MOVE)
    end
  end
end
