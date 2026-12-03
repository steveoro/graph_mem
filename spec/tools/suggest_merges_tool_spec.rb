# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SuggestMergesTool, type: :model do
  let(:tool) { described_class.new }

  describe 'class methods' do
    describe '.tool_name' do
      it 'returns the correct tool name' do
        expect(described_class.tool_name).to eq('suggest_merges')
      end
    end

    describe '.description' do
      it 'returns a non-empty description' do
        expect(tool.description).to be_a(String)
        expect(tool.description).not_to be_empty
      end
    end
  end

  describe '#input_schema_to_json' do
    it 'returns the correct schema with all optional parameters' do
      schema = described_class.input_schema_to_json
      expect(schema[:type]).to eq("object")
      expect(schema[:required]).to eq([])
      expect(schema[:properties]).to have_key(:threshold)
      expect(schema[:properties]).to have_key(:limit)
      expect(schema[:properties]).to have_key(:entity_type)
    end
  end

  describe '#call' do
    context 'with no embeddings (default test environment)' do
      before do
        MemoryEntity.create!(name: 'Entity A', entity_type: 'Project')
        MemoryEntity.create!(name: 'Entity B', entity_type: 'Project')
      end

      it 'returns empty suggestions when no entities have embeddings' do
        result = tool.call

        expect(result[:suggestions]).to eq([])
        expect(result[:total]).to eq(0)
        expect(result[:threshold_used]).to eq(SuggestMergesTool::DEFAULT_THRESHOLD)
      end
    end

    context 'parameter defaults' do
      it 'uses default threshold when not specified' do
        result = tool.call
        expect(result[:threshold_used]).to eq(SuggestMergesTool::DEFAULT_THRESHOLD)
      end

      it 'uses custom threshold when specified' do
        result = tool.call(threshold: 0.5)
        expect(result[:threshold_used]).to eq(0.5)
      end

      it 'accepts custom limit parameter' do
        result = tool.call(limit: 5)
        expect(result).to have_key(:suggestions)
      end

      it 'accepts entity_type filter' do
        result = tool.call(entity_type: 'Project')
        expect(result).to have_key(:suggestions)
      end
    end

    # An unembedded entity holds the zero vector (spec/support/zero_vector_helpers.rb).
    context 'with an unembedded entity' do
      include_context 'zero-vector placeholders'

      it 'never compares it, as an anchor or as a candidate' do
        left = assign_test_embedding!(MemoryEntity.create!(name: 'SynthEntity1', entity_type: 'Task'), 1.0, 0.0)
        right = assign_test_embedding!(MemoryEntity.create!(name: 'SynthEntity2', entity_type: 'Task'), 0.99, Math.sqrt(1 - (0.99**2)))
        pending_entity = unembedded { MemoryEntity.create!(name: 'SynthEntity3', entity_type: 'Task') }

        result = nil
        sql = vector_distance_sql { result = tool.call(threshold: 0.3) }

        pairs = result[:suggestions].map { |suggestion| [ suggestion[:entity_a][:entity_id], suggestion[:entity_b][:entity_id] ] }
        expect(pairs).to eq([ [ left.id, right.id ] ])
        expect(sql.size).to eq(2)
        expect(sql).to all(match(/embedded_at`? IS NOT NULL/))
        expect(sql.join).not_to include(VectorQuery.literal(Array.new(768, 0.0))) # never an anchor (a binary literal since 1.98.0)
      end
    end

    # 1.98.0 (step 3 of the vector search plan, Decision 6): a scan the time budget stopped says so in
    # the existing next_move text, with no new field.
    context 'when the time budget stops the scan' do
      let!(:entities) do
        [ 1.0, 0.99, 0.98 ].map.with_index do |x, index|
          assign_test_embedding!(MemoryEntity.create!(name: "SynthEntity#{index}", entity_type: 'Task'), x, Math.sqrt(1 - (x**2)))
        end
      end

      def run_with_ticking_clock(&block)
        now = 0
        allow(SuggestMergesScan).to receive(:new).and_wrap_original { |original, **kwargs| original.call(**kwargs, clock: -> { now += 1 }) }
        block.call
      end

      after { AppSettings.where(var: 'suggest_merges_time_budget_seconds').delete_all }

      it 'puts the line first in next_move, and keeps the output fields' do
        AppSettings.suggest_merges_time_budget_seconds = 2

        result, = run_with_ticking_clock { tool.call_with_schema_validation!(threshold: 0.3) }

        expect(result.keys).to match_array(%i[suggestions total threshold_used version next_move context])
        expect(result[:next_move]).to eq("Scan stopped after the time budget: 1 of 3 entities checked. " \
                                         "Pass entity_type to scan one type at a time. " \
                                         "Inspect candidates, then use `graph_delete` with a merge_entities operation.")
        expect(result[:suggestions].map { |pair| pair[:entity_a][:entity_id] }.uniq).to eq([ entities.first.id ])
      end

      it 'leaves the entity_type hint out when the call already passed one' do
        AppSettings.suggest_merges_time_budget_seconds = 2

        result, = run_with_ticking_clock { tool.call_with_schema_validation!(threshold: 0.3, entity_type: entities.first.entity_type) }

        expect(result[:next_move]).to start_with("Scan stopped after the time budget: ")
        expect(result[:next_move]).not_to include("Pass entity_type")
      end

      it 'keeps the default next_move when the scan ends in time' do
        result, = run_with_ticking_clock { tool.call_with_schema_validation!(threshold: 0.3) }

        expect(result[:next_move]).to eq("Inspect candidates, then use `graph_delete` with a merge_entities operation.")
        expect(result[:total]).to eq(3)
      end
    end

    context 'return format' do
      it 'returns the expected structure' do
        result = tool.call

        expect(result).to have_key(:suggestions)
        expect(result).to have_key(:total)
        expect(result).to have_key(:threshold_used)
        expect(result[:suggestions]).to be_an(Array)
        expect(result[:total]).to be_a(Integer)
      end
    end

    context 'error handling' do
      it 'raises InternalServerError on unexpected errors without leaking the original message' do
        allow(MemoryEntity).to receive(:with_embedding).and_raise(StandardError.new("DB error"))

        expect {
          tool.call
        }.to raise_error(McpGraphMemErrors::InternalServerError, "An unexpected error occurred.") do |error|
          expect(error.message).not_to include("DB error")
        end
      end

      it 're-raises Timeout::Error so the envelope can map category timeout' do
        allow(MemoryEntity).to receive(:with_embedding).and_raise(Timeout::Error.new("execution expired"))

        expect {
          tool.call
        }.to raise_error(Timeout::Error, "execution expired")
      end
    end
  end
end
