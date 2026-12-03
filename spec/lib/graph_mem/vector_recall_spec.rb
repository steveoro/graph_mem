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
    allow(VectorQuery).to receive(:nearest_sql).and_wrap_original do |original, *args, **kwargs|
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

  # The numbers the ANN decision rests on, against a brute-force cosine ranking in Ruby over the same rows.
  # Near-ties (the fixture's top 10 sit within a few hundredths) are allowed a 1e-5 slack at the 10th place.
  describe "what it measures" do
    let(:recall) { described_class.new(options) }

    def cosine_distance(a, b)
      1.0 - (a.zip(b).sum { |x, y| x * y } / Math.sqrt(a.sum { _1**2 } * b.sum { _1**2 }))
    end

    def literal_for(table, id) = VectorQuery.literal(ActiveRecord::Base.connection.select_value("SELECT embedding FROM #{table} WHERE id = #{id}").to_s.unpack("e*"))

    # @return [Array(Hash{Integer => Float}, Float)] each candidate's distance, and the 10th smallest one
    def ranked(candidates, vector)
      distances = candidates.to_h { |id, blob| [ id, cosine_distance(vector, blob.to_s.unpack("e*")) ] }
      [ distances, distances.values.min(10).last ]
    end

    it "ranks the exact top 10 by cosine distance over embedded rows, leaving the probe out" do
      recall.send(:probe_ids, "memory_entities").first(3).each do |probe|
        vector = MemoryEntity.where(id: probe).pick(:embedding).to_s.unpack("e*")
        distances, tenth = ranked(MemoryEntity.with_embedding.where.not(id: probe).pluck(:id, :embedding), vector)

        exact = recall.send(:exact_rows, "memory_entities", literal_for("memory_entities", probe), probe)

        expect(exact.size).to eq(10)
        expect(exact).not_to include(probe)
        expect(exact).to all(satisfy { |id| distances.key?(id) && distances[id] <= tenth + 1e-5 })
      end
    end

    it "ranks the entity channel by each entity's closest active fact" do
      probe = recall.send(:probe_ids, "memory_observations").first
      vector = MemoryObservation.where(id: probe).pick(:embedding).to_s.unpack("e*")
      active = -> { MemoryObservation.where(status: "active").where.not(embedded_at: nil).where.not(id: probe) }
      nearest_fact = active.call.pluck(:id, :embedding).min_by { |_, blob| cosine_distance(vector, blob.to_s.unpack("e*")) }.first
      MemoryObservation.where(id: nearest_fact).update_all(status: "obsolete")
      owners = active.call.pluck(:memory_entity_id, :embedding).group_by(&:first)
                     .transform_values { |rows| rows.map { |_, blob| cosine_distance(vector, blob.to_s.unpack("e*")) }.min }
      tenth = owners.values.min(10).last

      exact = recall.send(:exact_owners, literal_for("memory_observations", probe), probe)

      expect(exact.size).to eq(10)
      expect(exact).to all(satisfy { |owner| owners.key?(owner) && owners[owner] <= tenth + 1e-5 })
    end

    it "keeps the probe and unembedded rows out of the index's rows" do
      probe = recall.send(:probe_ids, "memory_entities").first
      unembedded = MemoryEntity.where(embedded_at: nil).ids

      [ 100, 1_000 ].each do |k| # 1,000 reaches the whole fixture, placeholders included
        nearest = recall.send(:nearest_rows, "memory_entities", literal_for("memory_entities", probe), probe, k)

        expect(nearest).not_to include(probe)
        expect(nearest & unembedded).to be_empty, "K=#{k}"
      end
    end

    it "runs with the SQL log off, and counts a probe below 0.5 only when it is below" do
      allow(recall).to receive(:measure).and_wrap_original do |original|
        expect(ActiveRecord::Base.logger).to be_nil
        original.call
      end
      recall.call

      row = recall.send(:rows, { "memory_entities" => { 10 => [ 0.5, 0.4, 1.0 ] } }).first
      expect(row).to start_with("| memory_entities | 10 | 3 | 0.633 | 0.4 | 1 | 1 |")
    end
  end
  # MERGE=1 (1.98.0, "Decisions (Dec 3, 2026)"): suggest_merges' ann path against its exact path, the
  # reading an operator takes before setting suggest_merges_mode to ann.
  describe "the merge-shape mode (MERGE=1)" do
    let(:merge_options) { described_class::Options.from_env("MERGE" => "1", "PROBES" => "8", "SEED" => "3") }
    let(:recall) { described_class.new(merge_options) }

    it "prints the rows, the index M and per K the recall counts of suggest_merges' candidates, read-only" do
      counts = VectorIndexFixture.row_counts
      report = nil

      expect(writes_during { report = recall.call }).to be_empty

      expect(VectorIndexFixture.row_counts).to eq(counts)
      expect(report).to start_with("## suggest_merges' ann path against exact (`graph_mem:vector_recall MERGE=1`)")
      expect(report).to include("Read-only: ran inside `ActiveRecord::Base.while_preventing_writes`",
                                "| memory_entities | 1000 | #{MemoryEntity.with_embedding.count} |", "cosine distance below 0.3",
                                "(the server's default) on both tables", "seed 3", "average >= 0.8 and no probe below 0.5")
      row = report[/^\| #{SuggestMergesScan.ann_k} \(the app's\) \| (\d+) \| ([\d.]+) \| ([\d.]+) \| (\d+) \| (\d+) \|$/]
      expect(row).to be_present
      expect(Regexp.last_match(1)).to eq("8")
      expect(Regexp.last_match(2).to_f).to be_between(0.0, 1.0)
      expect(report).to match(/(\d+) tried, 8 had one/)
      expect(report).not_to match(/Synth(Entity|Fact|Type)/)
    end

    it "reads MERGE, THRESHOLD and K from ENV: the app's K unless K is given" do
      expect(merge_options).to have_attributes(merge: true, threshold: 0.3, ks: nil, probes: 8)
      expect(described_class::Options.from_env("MERGE" => "1", "K" => "50,200", "THRESHOLD" => "0.2"))
        .to have_attributes(ks: [ 50, 200 ], threshold: 0.2)
      expect(described_class::Options.from_env({})).to have_attributes(merge: false, ks: [ 100 ])
      expect { described_class::Options.from_env("MERGE" => "1", "THRESHOLD" => "0") }.to raise_error(ArgumentError, /THRESHOLD/)
      expect { described_class::Options.from_env("MERGE" => "1", "THRESHOLD" => "near") }.to raise_error(ArgumentError)

      report = described_class.new(described_class::Options.from_env("MERGE" => "1", "PROBES" => "3", "K" => "50,1000")).call
      expect(report).to match(/^\| 50 \| 3 \|/).and match(/^\| 1000 \| 3 \|/)
    end

    it "refuses without the VECTOR KEYs" do
      allow(EmbeddingIndexStatus).to receive(:index_exists?).and_return(false)

      expect { recall.call }.to raise_error(described_class::Refused, /VECTOR KEYs are missing/)
    end

    # Against a brute-force cosine ranking in Ruby over the same rows (1e-6 slack for near-ties at the 3rd place).
    describe "what it measures" do
      def cosine_distance(a, b)
        1.0 - (a.zip(b).sum { |x, y| x * y } / Math.sqrt(a.sum { _1**2 } * b.sum { _1**2 }))
      end

      let(:vectors) { MemoryEntity.with_embedding.pluck(:id, :entity_type, :embedding).map { |id, type, blob| [ id, type, blob.to_s.unpack("e*") ] } }

      it "takes as the exact side each probe's 3 nearest same-type, higher-id, embedded entities within the threshold" do
        probes = recall.send(:merge_probe_order).first(40)
        compared = probes.sum do |probe|
          _, type, vector = vectors.find { |id, _, _| id == probe }
          ranked = vectors.select { |id, other_type, _| other_type == type && id > probe }
                          .map { |id, _, other| [ id, cosine_distance(vector, other) ] }.select { |_, distance| distance < 0.3 }.sort_by(&:last)

          _, _, exact = recall.send(:merge_exact, probe)

          expect(exact.size).to eq([ ranked.size, 3 ].min), "probe #{probe}"
          third = ranked.first(3).last&.last
          expect(exact).to all(satisfy { |id| (distance = ranked.to_h[id]) && distance <= third + 1e-6 })
          exact.size
        end
        expect(compared).to be > 10
      end

      it "takes as the ann side only same-type, higher-id, embedded entities within the threshold, from the index's K rows" do
        statements = []
        callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?("VEC_DISTANCE") }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          recall.send(:merge_probe_order).first(40).each do |probe|
            anchor, vector, = recall.send(:merge_exact, probe)
            _, type, own = vectors.find { |id, _, _| id == probe }
            recall.send(:merge_ann, anchor, vector, 120).each do |id|
              _, other_type, other = vectors.find { |row_id, _, _| row_id == id }
              expect([ other_type, id > probe, cosine_distance(own, other) < 0.3 + 1e-6 ]).to eq([ type, true, true ])
            end
          end
        end

        ann = statements.grep(/INNER JOIN \(SELECT id, VEC_DISTANCE_COSINE/)
        expect(ann.size).to eq(40)
        expect(ann).to all(include("ORDER BY vec_distance LIMIT 120) nearest", "`memory_entities`.`embedded_at` IS NOT NULL"))
      end

      it "keeps only probes with an exact candidate, and stops after PROBES × MERGE_TRIES tries" do
        recall_values, tried, = recall.send(:measure_merge)
        expect(recall_values.values.first.size).to eq(8)
        expect(tried).to be >= 8

        options = described_class::Options.from_env("MERGE" => "1", "PROBES" => "2", "THRESHOLD" => "0.0001")
        values, tried, = described_class.new(options).send(:measure_merge)
        expect(values).to be_empty
        expect(tried).to eq(2 * described_class::MERGE_TRIES)
      end
    end
  end
end
