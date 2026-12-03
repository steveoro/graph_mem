# frozen_string_literal: true

require "rails_helper"

RSpec.describe SummarizerService do
  let!(:entity) do
    MemoryEntity.create!(name: "Steve", entity_type: "User", description: "Developer")
  end

  let!(:active_observation) do
    MemoryObservation.create!(
      memory_entity: entity,
      content: "Steve prefers Ruby for Rails projects.",
      confidence: 0.9,
      source: "profile"
    )
  end

  let!(:obsolete_observation) do
    MemoryObservation.create!(
      memory_entity: entity,
      content: "Steve prefers Perl.",
      confidence: 0.5
    ).tap(&:mark_obsolete!)
  end

  before do
    AppSettings.clear_cache
    AppSettings.enable_llm_summarization = false
  end

  after { AppSettings.clear_cache }

  describe ".call" do
    it "requires a query" do
      expect { described_class.call(query: "") }.to raise_error(ArgumentError, "query is required")
    end

    it "returns deterministic evidence for active observations only" do
      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.9, matched_fields: [ "name" ])
        ])
      )

      result = described_class.call(query: "Steve programming languages")

      expect(result[:generation_mode]).to eq("deterministic")
      expect(result[:generated_by]).to eq("deterministic")
      expect(result[:observation_count]).to eq(1)
      expect(result[:observations].map { |obs| obs[:content] }).to contain_exactly(active_observation.content)
      expect(result[:sources]).to eq([ { entity_id: entity.id, observation_id: active_observation.id } ])
    end

    it "falls back when LLM summarization is disabled" do
      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.9, matched_fields: [ "name" ])
        ])
      )
      expect(SummaryGenerationClient).not_to receive(:generate)

      result = described_class.call(query: "Steve")

      expect(result[:fallback_reason]).to eq("disabled")
      expect(result[:summary]).to include("Steve")
      expect(result[:scope]).to eq("global")
      expect(result[:retrieval]).to include(
        scope: "global",
        selected_observation_count: 1
      )
    end

    it "uses LLM synthesis when enabled and configured" do
      AppSettings.enable_llm_summarization = true
      AppSettings.summary_url = "http://summary.test:11434"
      AppSettings.summary_model = "qwen3:8b"
      AppSettings.summary_provider = "ollama"

      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.9, matched_fields: [ "name" ])
        ])
      )
      allow(SummaryGenerationClient).to receive(:generate).and_return(
        { ok: true, text: "Steve primarily uses Ruby.", error: nil }
      )

      result = described_class.call(query: "Steve")

      expect(result[:generation_mode]).to eq("llm")
      expect(result[:generated_by]).to eq("qwen3:8b")
      expect(result[:summary]).to eq("Steve primarily uses Ruby.")
      expect(result[:sources]).not_to be_empty
    end

    it "reports valid LLM citations with no hallucination flag" do
      AppSettings.enable_llm_summarization = true
      AppSettings.summary_url = "http://summary.test:11434"
      AppSettings.summary_model = "qwen3:8b"
      AppSettings.summary_provider = "ollama"

      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.9, matched_fields: [ "name" ])
        ])
      )
      allow(SummaryGenerationClient).to receive(:generate).and_return(
        { ok: true, text: "Steve uses Ruby. [observation_id=#{active_observation.id}]", error: nil }
      )

      result = described_class.call(query: "Steve")

      expect(result[:citation_check]).to include(
        cited_ids: [ active_observation.id ],
        unknown_ids: [],
        uncited_evidence_ids: [],
        possible_hallucination: false
      )
    end

    it "flags unknown citation ids as possible hallucination" do
      AppSettings.enable_llm_summarization = true
      AppSettings.summary_url = "http://summary.test:11434"
      AppSettings.summary_model = "qwen3:8b"
      AppSettings.summary_provider = "ollama"

      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.9, matched_fields: [ "name" ])
        ])
      )
      allow(SummaryGenerationClient).to receive(:generate).and_return(
        { ok: true, text: "Steve uses Perl. [observation_id=999999]", error: nil }
      )

      result = described_class.call(query: "Steve")

      expect(result[:citation_check][:possible_hallucination]).to be true
      expect(result[:citation_check][:unknown_ids]).to eq([ 999_999 ])
      expect(result[:citation_check][:uncited_evidence_ids]).to eq([ active_observation.id ])
    end

    describe "citation list formats" do
      let!(:second_observation) do
        MemoryObservation.create!(
          memory_entity: entity,
          content: "Steve uses VSCode.",
          confidence: 0.8,
          source: "profile"
        )
      end

      before do
        AppSettings.enable_llm_summarization = true
        AppSettings.summary_url = "http://summary.test:11434"
        AppSettings.summary_model = "qwen3:8b"
        AppSettings.summary_provider = "ollama"
        allow(HybridSearchStrategy).to receive(:new).and_return(
          instance_double(HybridSearchStrategy, search: [
            HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.9, matched_fields: [ "name" ])
          ])
        )
      end

      it "credits every id in a bracketed comma list" do
        allow(SummaryGenerationClient).to receive(:generate).and_return(
          { ok: true, error: nil,
            text: "Steve uses Ruby. [observation_id=#{active_observation.id}, #{second_observation.id}]" }
        )

        check = described_class.call(query: "Steve")[:citation_check]
        expect(check[:cited_ids]).to match_array([ active_observation.id, second_observation.id ])
        expect(check[:uncited_evidence_ids]).to be_empty
      end

      it "credits the plural key form" do
        allow(SummaryGenerationClient).to receive(:generate).and_return(
          { ok: true, error: nil,
            text: "Facts. observation_ids=#{active_observation.id},#{second_observation.id}" }
        )

        check = described_class.call(query: "Steve")[:citation_check]
        expect(check[:cited_ids]).to match_array([ active_observation.id, second_observation.id ])
        expect(check[:uncited_evidence_ids]).to be_empty
      end

      it "still flags unknown ids inside a list" do
        allow(SummaryGenerationClient).to receive(:generate).and_return(
          { ok: true, error: nil,
            text: "Mixed. [observation_id=#{active_observation.id}, 999999]" }
        )

        check = described_class.call(query: "Steve")[:citation_check]
        expect(check[:unknown_ids]).to eq([ 999_999 ])
        expect(check[:possible_hallucination]).to be true
        expect(check[:uncited_evidence_ids]).to eq([ second_observation.id ])
      end

      it "ignores prose numbers after a bare citation" do
        allow(SummaryGenerationClient).to receive(:generate).and_return(
          { ok: true, error: nil,
            text: "See observation_id=#{active_observation.id}, 2026 plan" }
        )

        check = described_class.call(query: "Steve")[:citation_check]
        expect(check[:cited_ids]).to eq([ active_observation.id ])
        expect(check[:unknown_ids]).to be_empty
        expect(check[:possible_hallucination]).to be false
      end

      it "ignores a prose number that ends the sentence or clause" do
        [
          "See observation_id=#{active_observation.id}, 2026.",
          "See observation_id=#{active_observation.id}, 2026, and later"
        ].each do |text|
          allow(SummaryGenerationClient).to receive(:generate).and_return(
            { ok: true, error: nil, text: text }
          )

          check = described_class.call(query: "Steve")[:citation_check]
          expect(check[:cited_ids]).to eq([ active_observation.id ]), "expected only #{active_observation.id} cited in #{text.inspect}"
          expect(check[:unknown_ids]).to be_empty
        end
      end

      it "does not treat a bare period as the end of an unbracketed list" do
        # Deliberate strictness: "observation_ids=12,13." is prose-shaped —
        # bracketed "[observation_id=12, 13]." still credits both via `]`.
        allow(SummaryGenerationClient).to receive(:generate).and_return(
          { ok: true, error: nil,
            text: "Cited as observation_ids=#{active_observation.id},#{second_observation.id}." }
        )

        check = described_class.call(query: "Steve")[:citation_check]
        expect(check[:cited_ids]).to eq([ active_observation.id ])
        expect(check[:uncited_evidence_ids]).to eq([ second_observation.id ])
      end
    end

    it "does not add citation_check for deterministic summaries" do
      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.9, matched_fields: [ "name" ])
        ])
      )

      result = described_class.call(query: "Steve")
      expect(result[:generation_mode]).to eq("deterministic")
      expect(result).not_to have_key(:citation_check)
    end

    it "falls back when the provider fails" do
      AppSettings.enable_llm_summarization = true
      AppSettings.summary_url = "http://summary.test:11434"
      AppSettings.summary_model = "qwen3:8b"
      AppSettings.summary_provider = "ollama"

      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.9, matched_fields: [ "name" ])
        ])
      )
      allow(SummaryGenerationClient).to receive(:generate).and_return(
        { ok: false, text: nil, error: "provider_unavailable" }
      )

      result = described_class.call(query: "Steve")

      expect(result[:generation_mode]).to eq("deterministic")
      expect(result[:fallback_reason]).to eq("provider_unavailable")
      expect(result[:observations]).not_to be_empty
    end

    it "scopes to a single entity when entity_id is provided" do
      other = MemoryEntity.create!(name: "Other", entity_type: "User")
      MemoryObservation.create!(memory_entity: other, content: "Unrelated fact.")

      result = described_class.call(query: "Steve", entity_id: entity.id)

      expect(result[:entity_count]).to eq(1)
      expect(result[:observations].map { |obs| obs[:memory_entity_id] }).to all(eq(entity.id))
    end

    it "caps evidence per entity when observations_per_entity is set" do
      other = MemoryEntity.create!(name: "Other", entity_type: "Project")
      3.times { |i| MemoryObservation.create!(memory_entity: other, content: "Other fact #{i}.") }
      3.times { |i| MemoryObservation.create!(memory_entity: entity, content: "Entity fact #{i}.") }

      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.95, matched_fields: [ "name" ]),
          HybridSearchStrategy::SearchResult.new(entity: other, score: 0.85, matched_fields: [ "name" ])
        ])
      )

      result = described_class.call(query: "facts", max_observations: 10, observations_per_entity: 2)

      counts = result[:sources].group_by { |s| s[:entity_id] }.transform_values(&:count)
      expect(counts.values).to all(be <= 2)
      expect(result[:observation_count]).to eq(4)
      expect(counts.keys).to contain_exactly(entity.id, other.id)
    end

    it "disables the per-entity cap when observations_per_entity is 0" do
      other = MemoryEntity.create!(name: "Other", entity_type: "Project")
      4.times { |i| MemoryObservation.create!(memory_entity: other, content: "Other fact #{i}.") }
      4.times { |i| MemoryObservation.create!(memory_entity: entity, content: "Entity fact #{i}.") }

      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.95, matched_fields: [ "name" ]),
          HybridSearchStrategy::SearchResult.new(entity: other, score: 0.85, matched_fields: [ "name" ])
        ])
      )

      result = described_class.call(query: "facts", max_observations: 4, observations_per_entity: 0)

      counts = result[:sources].group_by { |s| s[:entity_id] }.transform_values(&:count)
      expect(counts[entity.id]).to eq(4)
    end

    it "rejects an invalid scope" do
      expect {
        described_class.call(query: "Steve", scope: "workspace")
      }.to raise_error(ArgumentError, "scope must be context or global")
    end

    it "requires active context when scope is context" do
      expect {
        described_class.call(query: "Steve", scope: "context")
      }.to raise_error(ArgumentError, "scope context requires an active project context")
    end

    it "filters out-of-scope entities when scope is context" do
      project = MemoryEntity.create!(name: "GraphMem", entity_type: "Project")
      child = MemoryEntity.create!(name: "SummarizerService", entity_type: "Service")
      other_project = MemoryEntity.create!(name: "AdminHub", entity_type: "Project")
      fs_member!(project, child)
      MemoryObservation.create!(memory_entity: child, content: "graph_mem summarization uses scoped retrieval.")
      MemoryObservation.create!(memory_entity: other_project, content: "AdminHub is the default BTS app.")

      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: other_project, score: 0.95, matched_fields: [ "semantic" ]),
          HybridSearchStrategy::SearchResult.new(entity: child, score: 0.80, matched_fields: [ "name" ])
        ])
      )

      result = described_class.call(
        query: "graph_mem summarization",
        scope: "context",
        context_entity_ids: [ project.id, child.id ]
      )

      expect(result[:scope]).to eq("context")
      expect(result[:sources]).to all(include(entity_id: satisfy { |id| [ project.id, child.id ].include?(id) }))
      expect(result[:sources].map { |source| source[:entity_id] }).not_to include(other_project.id)
      expect(result[:retrieval][:excluded_out_of_scope_count]).to eq(1)
      expect(result[:summary]).not_to include("AdminHub")
    end

    it "returns empty scoped evidence instead of falling back to global matches" do
      project = MemoryEntity.create!(name: "GraphMem", entity_type: "Project")
      other_project = MemoryEntity.create!(name: "AdminHub", entity_type: "Project")
      MemoryObservation.create!(memory_entity: other_project, content: "AdminHub is unrelated.")

      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: other_project, score: 0.95, matched_fields: [ "semantic" ])
        ])
      )

      result = described_class.call(
        query: "AdminHub",
        scope: "context",
        context_entity_ids: [ project.id ]
      )

      expect(result[:observation_count]).to eq(0)
      expect(result[:summary]).to include("active project scope")
      expect(result[:retrieval][:selected_entity_count]).to eq(0)
    end

    it "prefers query-matching observations over higher-trust unrelated observations" do
      other = MemoryEntity.create!(name: "GraphMem Docs", entity_type: "Component")
      matching = MemoryObservation.create!(
        memory_entity: entity,
        content: "Steve uses Ruby for graph_mem summarization.",
        confidence: 0.5
      )
      MemoryObservation.create!(
        memory_entity: other,
        content: "Unrelated housekeeping note.",
        confidence: 0.99,
        source: "profile"
      ).tap { |obs| obs.update_column(:trust_score, 0.99) }

      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.95, matched_fields: [ "name" ]),
          HybridSearchStrategy::SearchResult.new(entity: other, score: 0.90, matched_fields: [ "name" ])
        ])
      )

      result = described_class.call(query: "graph_mem summarization", max_observations: 1)

      expect(result[:observations].first[:id]).to eq(matching.id)
      expect(result[:observations].first[:query_relevance]).to be > 0
    end

    it "groups deterministic output by entity with observation citations" do
      allow(HybridSearchStrategy).to receive(:new).and_return(
        instance_double(HybridSearchStrategy, search: [
          HybridSearchStrategy::SearchResult.new(entity: entity, score: 0.9, matched_fields: [ "name" ])
        ])
      )

      result = described_class.call(query: "Steve")

      expect(result[:summary]).to include("Steve:")
      expect(result[:summary]).to include("observation_id=#{active_observation.id}")
    end
  end
  describe "token budget ordering" do
    let!(:entity) { MemoryEntity.create!(name: "Budgeted", entity_type: "Project") }

    before do
      6.times { |i| MemoryObservation.create!(memory_entity: entity, content: "budget fact #{i} " + "x" * 400) }
    end

    it "builds the summary only from evidence that survived the budget" do
      result = described_class.call(query: "Budgeted", max_tokens: 40)
      expect(result[:retrieval][:token_budget][:items_after]).to be < result[:retrieval][:token_budget][:items_before]
      result[:summary].scan(/observation_id=(\d+)/).flatten.each do |id|
        expect(result[:observations].map { |o| o[:id] }).to include(id.to_i)
      end
    end
  end

  describe "post-generation token budget" do
    let!(:entity) { MemoryEntity.create!(name: "Budget Entity", entity_type: "Service") }

    before do
      entity.memory_observations.create!(content: "fact #{('x' * 60)} one")
      entity.memory_observations.create!(content: "fact #{('y' * 60)} two")
    end

    it "drops observations when the generated summary pushes the response over budget" do
      unbounded = described_class.new(query: "budget", max_results: 5).call
      response = described_class.new(query: "budget", max_results: 5, max_tokens: 120).call

      expect(response[:observations].size).to be < unbounded[:observations].size
      expect(TokenBudget.estimate(response)).to be < TokenBudget.estimate(unbounded)
      budget = response[:retrieval][:token_budget]
      expect(budget[:envelope_tokens]).to be > 0
      expect(budget[:truncated]).to be(true)
    end

    it "keeps the largest prefix whose rebuilt response fits the budget" do
      # A shrink-only pass under-packs: after a drop the deterministic
      # summary shrinks too, freeing budget that could re-fit evidence.
      unbounded = described_class.new(query: "budget", max_results: 5, max_tokens: 100_000).call

      # Find the smallest budget that keeps anything — one step below it the
      # rebuilt 1-observation response still overflowed.
      budget = (100..1_000).step(10).find do |b|
        described_class.new(query: "budget", max_results: 5, max_tokens: b)
                     .call[:observations].any?
      end
      expect(budget).not_to be_nil

      response = described_class.new(query: "budget", max_results: 5, max_tokens: budget).call
      expect(response[:observations].size).to eq(1)
      expect(TokenBudget.estimate(response)).to be <= budget

      # The dropped observation genuinely could not fit alongside the first.
      candidate = response.merge(observations: unbounded[:observations].first(2))
      expect(TokenBudget.estimate(candidate)).to be > budget
    end
  end

  describe "temporal fallback with an active context" do
    let!(:project_a) { MemoryEntity.create!(name: "Project Alpha", entity_type: "Project") }
    let!(:alpha) { MemoryEntity.create!(name: "Aurora Component", entity_type: "Component") }
    let!(:borealis) { MemoryEntity.create!(name: "Borealis Widget", entity_type: "Component") }

    before do
      alpha.memory_observations.create!(content: "alpha august fact", valid_from: Time.utc(2026, 8, 10))
      borealis.memory_observations.create!(content: "borealis august fact", valid_from: Time.utc(2026, 8, 12))
    end

    it "scope global returns other projects' in-window facts (context is boost-only)" do
      result = described_class.new(
        query: "nonexistentthing in august 2026",
        scope: "global",
        context_entity_ids: [ project_a.id ]
      ).call

      contents = result[:observations].map { |o| o[:content] }
      expect(contents).to include("alpha august fact", "borealis august fact")
    end

    it "scope context stays limited to the scoped subtree" do
      fs_member!(project_a, alpha)
      # The tool layer resolves the active context to its subtree ids; the
      # service treats the list itself as the allowlist.
      result = described_class.new(
        query: "nonexistentthing in august 2026",
        scope: "context",
        context_entity_ids: [ project_a.id, alpha.id ]
      ).call

      contents = result[:observations].map { |o| o[:content] }
      expect(contents).to include("alpha august fact")
      expect(contents).not_to include("borealis august fact")
    end
  end

  # An unembedded row holds the zero vector, whose distance is NaN and reads as 0.0
  # (spec/db/zero_vector_distance_spec.rb).
  describe "unembedded observations", :with_test_embeddings do
    include_context "zero-vector placeholders"

    let(:service) { MemoryEntity.create!(name: "Alpha Service", entity_type: "Service") }

    before { record_embedding_calls! }

    it "doesn't compare an unembedded observation for contradiction marks" do
      embedded = MemoryObservation.create!(memory_entity: service, content: "Alpha Service caching is enabled").reload
      pending_fact = unembedded { MemoryObservation.create!(memory_entity: service, content: "Alpha Service caching is not enabled") }

      result = nil
      sql = vector_distance_sql do
        expect { result = described_class.call(query: "Alpha Service caching", entity_id: service.id) }.not_to raise_error
      end

      # Since 1.98.0 the anchor's stored vector is a binary literal, not a subquery on its id.
      anchored = sql.select { |statement| statement.include?(VectorQuery.literal(MemoryObservation.stored_vector(embedded.id))) }
      expect(result[:observations].pluck(:id)).to contain_exactly(embedded.id, pending_fact.id)
      expect(result[:observations].pluck(:has_contradiction)).to all(be(false))
      expect(anchored).not_to be_empty
      expect(anchored).to all(match(/embedded_at`? IS NOT NULL/)) # partners: embedded rows only
      expect(sql.join).not_to include(VectorQuery.literal(Array.new(768, 0.0)))
    end

    it "doesn't give an unembedded observation the top vector score" do
      # The embedded fact holds all four query tokens and a test vector unlike the query's: 0.6.
      # The pending one holds two tokens: 0.5, where the placeholder's false 1.0 made it 0.7.
      embedded = MemoryObservation.create!(memory_entity: service, content: "Alpha Service latency budget is 200 ms").reload
      pending_fact = unembedded { MemoryObservation.create!(memory_entity: service, content: "Alpha Service restarts nightly") }

      result = described_class.call(query: "alpha service latency budget", entity_id: service.id)

      expect(result[:observations].pluck(:id)).to eq([ embedded.id, pending_fact.id ])
      expect(result[:observations].pluck(:query_relevance)).to eq([ 0.6, 0.5 ])
    end
  end
end
