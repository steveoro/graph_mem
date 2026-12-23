# frozen_string_literal: true

module KnowledgeConsolidation
  # The "fixed by" links of one project (Dream State R4-2, docs/plans/done/knowledge-consolidation-plan.md items 7 and 8,
  # step 3): each `fix` fact not checked yet against the older `issue` facts it may pair with
  # (FactSupersede::Candidates' `resolutions` mode), through the judge. "resolves" writes one `pass` row
  # (FactResolution) in the pass's change set; any other verdict writes nothing, and there is never a review row.
  #
  # A fix is checked once (ConsolidationFact#resolutions_checked_at), and only after a real search: it waits while it
  # has no embedding, an older issue has none, or vector search is off, and while a candidate is unjudged. Its issues
  # need their kinds, so the project waits while a fact of it is pending. The pass holds the budget and the loop.
  #
  #   step = KnowledgeConsolidation::Resolutions.new(labeller, pairing: TopicLabels::Pairing.build)
  #   fix = step.fixes.first
  #   candidates = step.candidates(fix)               # => [#<struct Candidate …>], nil when it can't be searched yet
  #   verdicts = step.judge(fix, candidates.first(8)) # one LLM call, never inside a transaction
  #   step.write!(fix, verdicts, complete: true)      # => true: linked where it resolves, and stamped
  class Resolutions
    # Keeps the answer, so that a call the cloud gate refused (nothing was sent) reads apart from one that failed.
    JudgeClient = Struct.new(:client, :result) do
      def generate(...) = self.result = client.generate(...)
    end

    # @return [Hash{String => Integer}] so far: "links" written, "fixes_linked" with at least one, "fixes_checked"
    attr_reader :counts

    # @param labeller [Labeller] the project's, made after its labels were written
    # @param pairing [TopicLabels::Pairing, nil] one instance for the whole pass
    def initialize(labeller, pairing:)
      @labeller = labeller
      @entity_ids = labeller.entities.map(&:id)
      @pairing = pairing
      @counts = Hash.new(0)
    end

    # @return [Boolean] a fact of the project still waits for its labels
    def waiting? = @labeller.fact_batches.any?

    # @return [Array<MemoryObservation>] the active facts that read as a fix (Kinds) and aren't checked yet, by id
    def fixes
      states = ConsolidationFact.where(resolutions_checked_at: nil).where.not(classified_at: nil)
      states = states.where(kind: Kinds::FIX).or(states.where(memory_observation_id: FactResolution.stated.select(:fix_observation_id)))
      rows = facts.where(id: states.select(:memory_observation_id)).includes(:memory_entity).order(:id).to_a
      kinds = Kinds.read(rows)
      rows.select { |row| kinds[row.id] == Kinds::FIX }
    end

    # @param fix [MemoryObservation]
    # @return [Array<FactSupersede::Candidate>, nil] the issues to ask the judge about, without the pairs already
    #   linked and those LegacyGuard keeps (an issue that names another project); nil when no real search is possible yet
    def candidates(fix)
      return unless EmbeddingService.vector_enabled? && fix.embedded_at && unembedded_issues.none? { |issue| issue.older_than?(fix) }

      found = FactSupersede::Candidates.call(fix, limit: FactSupersede::Candidates::MAX_LIMIT, pairing: @pairing, resolutions: true)
      return unless found.vector

      linked = FactResolution.where(fix_observation_id: fix.id).pluck(:issue_observation_id)
      rows = found.candidates.reject { |candidate| candidate.unrelated? || linked.include?(candidate.observation.id) }
      FactSupersede::LegacyGuard.new(fix).apply(rows)
      rows.reject { |candidate| candidate.guard == FactSupersede::LegacyGuard::KEEP }
    end

    # @param fix [MemoryObservation]
    # @param batch [Array<FactSupersede::Candidate>] at most FactSupersede::Judge::BATCH_SIZE
    # @return [Array<FactSupersede::Judge::Verdict>, Symbol] :refused when nothing was sent (the cloud gate)
    def judge(fix, batch)
      client = JudgeClient.new(Llm::Router.client(:judge, cloud_only: KnowledgeConsolidation.cloud_only?))
      verdicts = FactSupersede::Judge.call(fix, batch, client: client)
      client.result.is_a?(Hash) && Llm::CloudCall.refusal?(client.result) ? :refused : verdicts
    end

    # One short transaction, both facts re-read under a shared lock: a link needs both active and unchanged, and the
    # stamp needs every candidate judged on the text it still has.
    #
    # @param fix [MemoryObservation]
    # @param verdicts [Array<FactSupersede::Judge::Verdict>]
    # @param complete [Boolean] every candidate of the fix was sent
    # @return [Boolean] whether the fix is checked now
    def write!(fix, verdicts, complete:)
      issues = verdicts.map { |verdict| verdict.candidate.observation }
      checked = false
      ActiveRecord::Base.transaction do
        texts = MemoryObservation.active.where(id: [ fix.id, *issues.map(&:id) ]).order(:id).lock(Writer::SHARED).pluck(:id, :content).to_h
        next unless texts[fix.id] == fix.content

        resolved = verdicts.select { |verdict| verdict.verdict == FactSupersede::Judge::RESOLVES }.map { |verdict| verdict.candidate.observation }
        link!(fix, resolved.select { |issue| texts[issue.id] == issue.content })
        edited = issues.any? { |issue| texts.key?(issue.id) && texts[issue.id] != issue.content }
        checked = stamp!(fix) if complete && !edited && verdicts.all?(&:judged)
      end
      checked
    end

    private

    def facts = MemoryObservation.active.where(memory_entity_id: @entity_ids)

    # Read once: the search can't find them, so no newer fix can be called checked.
    def unembedded_issues
      @unembedded_issues ||= facts.where(embedded_at: nil, id: ConsolidationFact.where(kind: Kinds::ISSUE).select(:memory_observation_id)).to_a
    end

    # A pair that has a row since (an import's) keeps it.
    def link!(fix, issues)
      held = FactResolution.where(fix_observation_id: fix.id).pluck(:issue_observation_id)
      written = issues.reject { |issue| held.include?(issue.id) }.count do |issue|
        pair = { issue_observation_id: issue.id, fix_observation_id: fix.id }
        FactResolution.create_or_find_by!(pair) { |row| row.source = "pass" }.previously_new_record?
      end
      @counts["links"] += written
      @counts["fixes_linked"] += 1 if written.positive?
    end

    def stamp!(fix)
      rows = ConsolidationFact.where(memory_observation_id: fix.id, content_sha: KnowledgeConsolidation.sha(fix.content))
      return false unless rows.update_all(resolutions_checked_at: Time.current).positive?

      @counts["fixes_checked"] += 1
      true
    end
  end
end
