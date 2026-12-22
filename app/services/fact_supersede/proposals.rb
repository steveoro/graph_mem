# frozen_string_literal: true

module FactSupersede
  # Candidates → LegacyGuard → Judge → review rows: the one pipeline behind FactSupersedeJob and
  # detect_contradictions' `outdated_by_fact` mode. It never writes an observation: "keep"
  # candidates are dropped, `still_valid`, `unrelated` and `resolves` verdicts are dropped (a fix doesn't
  # outdate its issue; the "fixed by" link comes from the idle pass, KnowledgeConsolidation::Resolutions), and
  # the `superseded` and `unjudged` ones become `fact_supersede` rows ("Outdated by a fact"). A pair the
  # keyword paths call unrelated and no search term found (Candidate#unrelated?) is neither judged
  # nor proposed (1.80.0; 1.78.0 skipped only its unjudged row): the paths already say the two facts
  # are about different things, so a `superseded` verdict on it would be the judge's mistake. Since
  # 1.96.1 the same goes for two facts on one entity whose LLM words share nothing.
  #
  # Pairs that already have a row aren't judged again, except a pending `unjudged` row while the
  # LLM is usable (seeded with the LLM off, or past the tool's cap): a `superseded` verdict
  # refreshes it, `still_valid` / `unrelated` / `resolves` dismisses it without suppression.
  #
  #   result = FactSupersede::Proposals.call(fact)
  #   result.items.first # => { "kind" => "fact_supersede", "fact_observation_id" => 12, "observation_id" => 15, "verdict" => "superseded", ... }
  #   result.rows        # => the MaintenanceReportRows seeded (none already pending or dismissed)
  class Proposals
    REPORT_TYPE = "compaction_review"
    SOURCE = "fact_supersede"
    KIND = "fact_supersede"
    PROPOSAL_VERDICTS = [ "superseded", Judge::UNJUDGED ].freeze
    # How much of each text a row carries (apply re-reads the live rows).
    CONTENT_LIMIT = 300

    # @!attribute items [Array<Hash>] the proposals (review item payloads)
    # @!attribute rows [Array<MaintenanceReportRow>] seeded rows (empty when seed is false or all were known)
    # @!attribute searched [Boolean] false when there was nothing to search (no vectors and no terms)
    # @!attribute candidates [Integer] candidates found
    # @!attribute kept [Integer] candidates the guard kept ("keep")
    # @!attribute known [Integer] candidates skipped before the judge: their pair already has a
    #   pending row or a suppression (a dismissal), so judging them again would change nothing
    # @!attribute judged [Boolean] whether any verdict came from the LLM
    # @!attribute capped [Integer] candidates left unjudged by max_batches (a later uncapped run judges them)
    # @!attribute rejudged [Integer] pending unjudged rows judged now (refreshed or dismissed)
    Result = Data.define(:items, :rows, :searched, :candidates, :kept, :known, :judged, :capped, :rejudged)

    # @param fact [MemoryObservation] an active source fact
    # @param terms [Array<String>] extra search terms (≤ SourceFact::MAX_TERMS in all)
    # @param limit [Integer] most proposals (the review run cap)
    # @param seed [Boolean] seed review rows
    # @param max_batches [Integer, nil] judge at most this many batches (Judge), nil for all
    # @param inline [Boolean] true when the judge runs inside an MCP request (detect_contradictions);
    #   passed to the Router with each judge call
    # @return [Result]
    def self.call(fact, terms: [], limit: ReviewRowClassifier::RUN_CAPS.fetch(KIND), seed: true, max_batches: nil, inline: false)
      new(fact, terms: terms, limit: limit, seed: seed, max_batches: max_batches, inline: inline).call
    end

    def initialize(fact, terms:, limit:, seed:, max_batches:, inline: false)
      @fact = fact
      @terms = terms
      @limit = limit
      @seed = seed
      @max_batches = max_batches
      @inline = inline
    end

    # The review item for one verdict: the `fact_supersede` payload ("Outdated by a fact"). Shared
    # with ContradictionFallback, which adds its `origin`.
    #
    # @param fact [MemoryObservation] the fact (its entity loaded)
    # @param verdict [Judge::Verdict]
    # @return [Hash] string keys
    def self.item(fact, verdict)
      candidate = verdict.candidate
      observation = candidate.observation
      entity = observation.memory_entity
      project_id = candidate.scoped ? fact.fact_project_id : nil
      {
        "kind" => KIND, "fact_observation_id" => fact.id, "observation_id" => observation.id,
        "fact_content" => fact.content.to_s.truncate(CONTENT_LIMIT), "fact_entity_name" => fact.memory_entity.name,
        "content" => observation.content.to_s.truncate(CONTENT_LIMIT), "entity_id" => entity.id, "entity_name" => entity.name,
        "project_id" => project_id, "project_name" => project_id && MemoryEntity.where(id: project_id).pick(:name),
        "verdict" => verdict.verdict, "confidence" => verdict.confidence, "reason" => verdict.reason, "replacement" => verdict.replacement,
        "guard" => candidate.guard, "guard_reason" => candidate.guard_reason, "signals" => candidate.signals,
        "detected_at" => Time.current.iso8601
      }
    end

    # @see .call
    def call
      found = Candidates.call(@fact, terms: @terms, limit: @limit)
      if !found.vector && found.terms.empty?
        return Result.new(items: [], rows: [], searched: false, candidates: 0, kept: 0, known: 0, judged: false, capped: 0, rejudged: 0)
      end

      guarded = LegacyGuard.new(@fact).apply(found.candidates)
      kept, rest = guarded.partition { |candidate| candidate.guard == LegacyGuard::KEEP }
      rest = rest.reject(&:unrelated?)
      known_ids, rejudge_rows = known_pairs(rest)
      to_judge = rest.reject { |candidate| known_ids.include?(candidate.observation.id) }
      # Judge's default client is the Router's non-inline :judge client; an inline call passes its own.
      judge_options = @inline ? { client: Llm::Router.client(:judge, inline: true) } : {}
      verdicts = Judge.call(@fact, to_judge, **judge_options, max_batches: @max_batches)
      rejudged, verdicts = verdicts.partition { |verdict| rejudge_rows.key?(verdict.candidate.observation.id) }
      refreshed = rejudged.count { |verdict| refresh(rejudge_rows.fetch(verdict.candidate.observation.id), verdict) }
      items = verdicts.select { |verdict| proposal?(verdict) }.first(@limit).map { |verdict| item(verdict) }
      rows = @seed && items.any? ? CompactionReviewService.seed_report(report_type: REPORT_TYPE, source: SOURCE, source_ref: "fact:#{@fact.id}", items: items) : []
      Result.new(items: items, rows: rows, searched: true, candidates: found.candidates.size, kept: kept.size, known: known_ids.size,
                 judged: (verdicts + rejudged).any?(&:judged), capped: (verdicts + rejudged).count(&:capped), rejudged: refreshed)
    end

    private

    # A superseded or unjudged verdict on a pair the keyword paths don't call unrelated; an unjudged
    # one only for the same fact with a different detail, or a term match (1.82.0).
    def proposal?(verdict)
      return false unless PROPOSAL_VERDICTS.include?(verdict.verdict) && !verdict.candidate.unrelated?

      verdict.verdict != Judge::UNJUDGED || verdict.candidate.seed_unjudged?
    end

    # The candidates whose pair (signature fact:<id>|obs:<id>) already has a pending row or an
    # in-force suppression (seed_report would skip them), except pending `unjudged` rows while the
    # LLM is usable: those are judged again.
    #
    # @return [Array(Set<Integer>, Hash{Integer => MaintenanceReportRow})] the known observation
    #   ids, and the rows to judge again by observation id
    def known_pairs(candidates)
      signatures = candidates.to_h { |candidate| [ "fact:#{@fact.id}|obs:#{candidate.observation.id}", candidate.observation.id ] }
      return [ Set.new, {} ] if signatures.empty?

      pending = MaintenanceReportRow.by_report_type(REPORT_TYPE).pending.where(kind: KIND, signature: signatures.keys).to_a
      # Only a seeding run can refresh a row, so only it spends LLM calls on them.
      rejudge = @seed && Llm::Router.usable?(:judge) ? pending.select { |row| row.payload["verdict"] == Judge::UNJUDGED } : []
      suppressed = MaintenanceReportSuppression.in_force.where(report_type: REPORT_TYPE, signature: signatures.keys).pluck(:signature)
      known = ((pending - rejudge).map(&:signature) + suppressed).to_set { |signature| signatures[signature] }
      [ known, rejudge.index_by { |row| signatures[row.signature] } ]
    end

    # @return [Boolean] whether the row changed (an unjudged verdict leaves it as it is)
    def refresh(row, verdict)
      return false unless verdict.judged

      if verdict.verdict == "superseded"
        payload = item(verdict).merge("detected_at" => row.payload["detected_at"])
        row.update!(payload: payload, **ReviewRowClassifier.call(kind: KIND, payload: payload, created_at: row.created_at).slice(:confidence, :priority))
      else
        found = verdict.verdict == Judge::RESOLVES ? "a resolution" : verdict.verdict.tr("_", " ")
        row.update!(status: "dismissed", dismissed_at: Time.current, resolved_by: "generator", expires_at: nil,
                    resolution_reason: "the judge found it #{found}")
      end
      true
    end

    def item(verdict) = self.class.item(@fact, verdict)
  end
end
