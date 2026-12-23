# frozen_string_literal: true

require "rails_helper"
require "open3"
require "tmpdir"
require Rails.root.join("script/knowledge_consolidation/cli").to_s

# R4-0's guards (docs/plans/done/knowledge-consolidation-plan.md, "R4-0: the measuring run for labels"): checked before
# anything else. The run aborts in production and on any database whose name doesn't end in _r4copy,
# refuses a MEASURE_DIR inside the repository, or one (or a cache file in it) that isn't the user's own
# and private, and runs with writes refused inside a transaction that is always rolled back.
RSpec.describe "script/knowledge_consolidation guards" do
  let(:guard) { KnowledgeConsolidationMeasure::Guard }
  let(:outside) { Dir.mktmpdir("kc-guard") }

  after { FileUtils.remove_entry(outside) }

  # Sets environment variables for the block, then puts the old values back.
  def with_env(values)
    saved = values.keys.to_h { |name| [ name, ENV.fetch(name, nil) ] }
    values.each { |name, value| ENV[name] = value }
    yield
  ensure
    saved.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
  end

  def check(env: "development", database: "graph_mem_r4copy", dir: outside)
    guard.check!(env: env, database: database, measure_dir: dir, repo_root: Rails.root)
  end

  describe ".check!" do
    it "passes on a database whose name ends in _r4copy, outside production, with MEASURE_DIR outside the repository" do
      expect { check }.not_to raise_error
      expect { check(dir: File.join(outside, "not", "yet", "there")) }.not_to raise_error
    end

    it "refuses production, whatever the database" do
      expect { check(env: "production") }.to raise_error(KnowledgeConsolidationMeasure::Refused, /production/)
    end

    it "refuses a database whose name doesn't end in _r4copy, and never names it" do
      %w[graph_mem graph_mem_test graph_mem_r4copy_b synth_r4copyx].each do |name|
        expect { check(database: name) }.to raise_error(KnowledgeConsolidationMeasure::Refused) { |error| expect(error.message).not_to include(name) }
      end
    end

    it "refuses a MEASURE_DIR inside the repository, existing or not, or reached through a link" do
      link = File.join(outside, "into-repo")
      File.symlink(Rails.root.join("tmp").to_s, link)

      [ Rails.root.to_s, Rails.root.join("tmp").to_s, Rails.root.join("tmp/r4/measure").to_s, File.join(link, "measure") ].each do |dir|
        expect { check(dir: dir) }.to raise_error(KnowledgeConsolidationMeasure::Refused, /MEASURE_DIR/)
      end
    end

    it "refuses a MEASURE_DIR inside any git work tree" do
      FileUtils.mkdir_p(File.join(outside, "synth-repo", ".git"))

      expect { check(dir: File.join(outside, "synth-repo", "out")) }.to raise_error(KnowledgeConsolidationMeasure::Refused, /MEASURE_DIR/)
      expect { check(dir: File.join(outside, "elsewhere")) }.not_to raise_error
    end
  end

  describe KnowledgeConsolidationMeasure::ScratchStore do
    let(:folder_refusal) { "refused: MEASURE_DIR and its folders must be your own and private (0700)" }

    it "takes the user's own private folder, as found or created, and its cache folder" do
      found = File.join(outside, "found")
      Dir.mkdir(found, 0o700)
      created = described_class.new(File.join(outside, "new", "measure")).dir

      expect { described_class.new(found) }.not_to raise_error
      expect([ found, created, File.join(found, "cache"), File.join(created, "cache") ].map { |dir| File.stat(dir).mode & 0o777 }.uniq).to eq([ 0o700 ])
    end

    it "refuses a folder open to the group or others, and a private folder whose cache folder is" do
      open_dir = File.join(outside, "open")
      Dir.mkdir(open_dir)
      File.chmod(0o777, open_dir)
      private_dir = File.join(outside, "private")
      FileUtils.mkdir_p(File.join(private_dir, "cache"))
      File.chmod(0o700, private_dir)
      File.chmod(0o755, File.join(private_dir, "cache"))

      expect { described_class.new(open_dir) }.to raise_error(KnowledgeConsolidationMeasure::Refused, folder_refusal)
      expect { described_class.new(private_dir) }.to raise_error(KnowledgeConsolidationMeasure::Refused, folder_refusal)
      expect(Dir.children(open_dir)).to be_empty
    end

    it "refuses a folder reached through a link" do
      target = File.join(outside, "target")
      Dir.mkdir(target, 0o700)
      link = File.join(outside, "link")
      File.symlink(target, link)

      expect { described_class.new(link) }.to raise_error(KnowledgeConsolidationMeasure::Refused, folder_refusal)
      expect(Dir.children(target)).to be_empty
    end

    it "refuses a cache file open to the group or others, or a link, before reading or appending to it" do
      dir = File.join(outside, "measure")
      store = described_class.new(dir)
      store.remember(:answers, "synth-key", { "t" => "synth answer" })
      answers = File.join(dir, "cache", "answers.jsonl")
      File.chmod(0o666, answers)
      elsewhere = File.join(outside, "elsewhere.jsonl")
      File.write(elsewhere, "")
      File.chmod(0o600, elsewhere)
      File.symlink(elsewhere, File.join(dir, "cache", "vectors.jsonl"))
      refusal = /\Arefused: MEASURE_DIR's cache files must be your own regular files and private/

      expect { described_class.new(dir).cached(:answers) }.to raise_error(KnowledgeConsolidationMeasure::Refused, refusal)
      expect { store.remember(:answers, "synth-other", { "t" => "synth" }) }.to raise_error(KnowledgeConsolidationMeasure::Refused, refusal)
      expect { store.cached(:vectors) }.to raise_error(KnowledgeConsolidationMeasure::Refused, refusal)
      expect(File.readlines(answers).size).to eq(1)
      expect(File.read(elsewhere)).to eq("")
    end
  end

  describe ".read_only" do
    it "refuses a write and rolls the block's transaction back" do
      before = [ MemoryEntity.count, MemoryObservation.count ]

      expect { guard.read_only { MemoryEntity.create!(name: "SynthApp", entity_type: "Project") } }.to raise_error(ActiveRecord::ReadOnlyError)
      expect(guard.read_only { MemoryEntity.count }).to eq(before.first)
      expect([ MemoryEntity.count, MemoryObservation.count ]).to eq(before)
    end
  end

  describe "the command line" do
    let(:out) { StringIO.new }
    let(:err) { StringIO.new }

    around { |example| with_env("MEASURE_DIR" => outside) { example.run } }

    it "refuses the test database before anything else, and prints nothing on stdout" do
      expect(KnowledgeConsolidationMeasure::CLI.run(%w[--dry-llm], out: out, err: err)).to eq(2)
      expect(err.string).to include("_r4copy")
      expect(out.string).to eq("")
      expect(Dir.children(outside)).to be_empty
    end

    it "refuses production and a MEASURE_DIR inside the repository, on the copy too" do
      allow(guard).to receive(:database_name).and_return("graph_mem_r4copy")
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("production"))
      expect(KnowledgeConsolidationMeasure::CLI.run(%w[--dry-llm], out: out, err: err)).to eq(2)
      expect(err.string).to include("production")

      allow(Rails).to receive(:env).and_call_original
      with_env("MEASURE_DIR" => Rails.root.join("tmp/r4-measure").to_s) do
        expect(KnowledgeConsolidationMeasure::CLI.run(%w[--dry-llm], out: out, err: err)).to eq(2)
      end
      expect(err.string).to include("MEASURE_DIR")
      expect(out.string).to eq("")
      expect(Rails.root.join("tmp/r4-measure")).not_to exist
    end

    it "refuses an unknown option or setting" do
      allow(guard).to receive(:database_name).and_return("graph_mem_r4copy")

      expect(KnowledgeConsolidationMeasure::CLI.run(%w[--dry-llm --frobnicate], out: out, err: err)).to eq(2)
      expect(KnowledgeConsolidationMeasure::CLI.run(%w[--dry-llm --kind-batches], out: out, err: err)).to eq(2)
      expect(KnowledgeConsolidationMeasure::CLI.run(%w[--dry-llm --set SPLIT_BAR=20], out: out, err: err)).to eq(2)
      expect(KnowledgeConsolidationMeasure::CLI.run(%w[--dry-llm --set MAX_THEMES=zero], out: out, err: err)).to eq(2)
      expect(KnowledgeConsolidationMeasure::CLI.run(%w[--dry-llm --production-cloud-off 7,synth], out: out, err: err)).to eq(2)
      expect(err.string).to include("SPLIT_BAR").and include("MAX_THEMES must be").and include("--production-cloud-off takes Project root ids")
      expect(out.string).to eq("")
    end

    it "refuses a --timeout outside 30 to 600 seconds" do
      allow(guard).to receive(:database_name).and_return("graph_mem_r4copy")

      %w[29 601 soon].each { |value| expect(KnowledgeConsolidationMeasure::CLI.run([ "--dry-llm", "--timeout", value ], out: out, err: err)).to eq(2) }
      expect(err.string.lines.map(&:strip)).to eq([ "invalid argument: --timeout must be 30 to 600 seconds" ] * 2 + [ "invalid argument: --timeout soon" ])
      expect(out.string).to eq("")
    end

    it "refuses a MEASURE_DIR open to the group or others with exit 2, and writes nothing in it" do
      allow(guard).to receive(:database_name).and_return("graph_mem_r4copy")
      File.chmod(0o777, outside)

      expect(KnowledgeConsolidationMeasure::CLI.run(%w[--dry-llm], out: out, err: err)).to eq(2)
      expect(err.string).to eq("refused: MEASURE_DIR and its folders must be your own and private (0700)\n")
      expect(Dir.children(outside)).to be_empty
    end

    it "aborts through bin/rails runner on the test database" do
      stdout, stderr, status = Open3.capture3({ "RAILS_ENV" => "test", "MEASURE_DIR" => outside }, "bin/rails", "runner",
                                              "script/knowledge_consolidation/measure.rb", "--dry-llm", chdir: Rails.root.to_s)

      expect(status.exitstatus).to eq(2)
      expect(stderr).to include("_r4copy")
      expect(stdout).not_to include("R4-0")
    end
  end
end
