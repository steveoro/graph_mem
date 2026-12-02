# frozen_string_literal: true

require "rails_helper"
require "rake"

# `graph_mem:vector_recall` (GraphMem::VectorRecall): the read-only recall check of the HNSW index on
# the configured database, run here on the clustered fixture (spec/support/vector_index_fixture.rb).
RSpec.describe GraphMem::VectorRecall, :with_test_embeddings do
  include_context "vector index fixture"

  let(:options) { described_class::Options.from_env("PROBES" => "6", "SEED" => "3", "K" => "10,100") }

  def writes_during(&block)
    statements = []
    callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE|REPLACE|ALTER|CREATE|DROP|TRUNCATE|RENAME)/i) }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
    statements
  end

  it "prints the rows, the index M and per channel and K the recall counts, read-only" do
    allow(ActiveRecord::Base).to receive(:while_preventing_writes).and_call_original
    counts = VectorIndexFixture.row_counts
    report = nil

    expect(writes_during { report = described_class.new(options).call }).to be_empty

    expect(ActiveRecord::Base).to have_received(:while_preventing_writes)
    expect(VectorIndexFixture.row_counts).to eq(counts)
    expect(report).to start_with("## Vector index recall (`graph_mem:vector_recall`)")
    expect(report).to include("Read-only: ran inside `ActiveRecord::Base.while_preventing_writes`",
                              "| memory_entities | 1000 | #{MemoryEntity.with_embedding.count} |",
                              "| memory_observations | 1000 | #{MemoryObservation.with_embedding.count} |",
                              "(the server's default) on both tables", "seed 3")
    rows = report.scan(/^\| (memory_entities|memory_observations|entities by their closest fact \(observations\)) \| (10|100) \| (\d+) \| ([\d.]+) \| ([\d.]+) \| (\d+) \| (\d+) \|$/)
    expect(rows.map { |row| row.first(3) }).to eq(
      [ [ "memory_entities", "10", "6" ], [ "memory_entities", "100", "6" ], [ "memory_observations", "10", "6" ], [ "memory_observations", "100", "6" ],
        [ "entities by their closest fact (observations)", "10", "6" ], [ "entities by their closest fact (observations)", "100", "6" ] ]
    )
    rows.each { |row| expect(row[3].to_f).to be_between(0.0, 1.0) }
  end

  it "never prints a name, a type or a text" do
    report = described_class.new(options).call

    expect(report).not_to match(/Synth(Entity|Fact|Type)/)
    expect(report).not_to include(*MemoryEntity.limit(20).pluck(:name), *MemoryObservation.limit(20).pluck(:content))
  end

  it "refuses to write while it runs" do
    allow(GraphMem::VectorAnn).to receive(:nearest_sql).and_wrap_original do |original, *args, **kwargs|
      MemoryEntity.where(id: @fixture.entity_ids.first).update_all(name: "SynthRenamed")
      original.call(*args, **kwargs)
    end

    expect { described_class.new(options).call }.to raise_error(ActiveRecord::ReadOnlyError)
    expect(MemoryEntity.where(name: "SynthRenamed")).to be_empty
  end

  it "picks the same probes for the same seed, and compares the probe's neighbours, not the probe" do
    first = described_class.new(options).call
    expect(described_class.new(options).call).to eq(first)
    expect(described_class.new(options).send(:probe_ids, "memory_entities")).to all(satisfy { |id| MemoryEntity.find(id).embedded_at })
  end

  it "refuses without the VECTOR KEYs" do
    allow(EmbeddingIndexStatus).to receive(:index_exists?).and_return(false)

    expect { described_class.new(options).call }.to raise_error(described_class::Refused, /VECTOR KEYs are missing .*embeddings:add_indexes/)
  end

  it "reads its knobs from ENV and refuses a value that isn't a positive integer" do
    expect(described_class::Options.from_env({})).to have_attributes(probes: 50, seed: 1, ks: [ 100 ])
    expect(described_class::Options.from_env("K" => "40, 100,160,100").ks).to eq([ 40, 100, 160 ])
    expect { described_class::Options.from_env("K" => "0") }.to raise_error(ArgumentError, /K must be positive/)
    expect { described_class::Options.from_env("PROBES" => "many") }.to raise_error(ArgumentError)
  end

  describe "the rake task" do
    before do
      Rake::Task.define_task(:environment)
      Rake::Task["graph_mem:vector_recall"].clear if Rake::Task.task_defined?("graph_mem:vector_recall")
      load Rails.root.join("lib/tasks/vector_recall.rake")
      Rake::Task["graph_mem:vector_recall"].reenable
    end

    it "prints the report" do
      stub_const("ENV", ENV.to_h.merge("PROBES" => "2", "K" => "100"))
      expect { Rake::Task["graph_mem:vector_recall"].invoke }.to output(/\| memory_entities \| 100 \| 2 \|/).to_stdout
    end

    it "aborts with the refusal" do
      allow(EmbeddingIndexStatus).to receive(:index_exists?).and_return(false)
      expect { Rake::Task["graph_mem:vector_recall"].invoke }
        .to raise_error(SystemExit).and output(/graph_mem:vector_recall: the VECTOR KEYs are missing/).to_stderr
    end
  end

  it "reads the M of a VECTOR KEY in either spelling the 11.8 minors print, and nil for the default" do
    expect(described_class.index_m_in("  VECTOR KEY `idx_e` (`embedding`) `M`='16' `DISTANCE`='cosine',")).to eq("16")
    expect(described_class.index_m_in("  VECTOR KEY `idx_e` (`embedding`) M=8 DISTANCE=cosine,")).to eq("8")
    expect(described_class.index_m_in("  VECTOR KEY `idx_e` (`embedding`) `DISTANCE`='cosine',")).to be_nil
  end
end
