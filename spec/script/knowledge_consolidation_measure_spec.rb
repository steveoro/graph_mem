# frozen_string_literal: true

require "rails_helper"
require "tmpdir"
require Rails.root.join("script/knowledge_consolidation/cli").to_s
require_relative "knowledge_consolidation_synth"

# R4-0's measuring run end to end on synthetic projects (SynthApp, SynthShop) in the test database,
# through the real Llm::Router judge client with a fake provider in place of Ollama, and synthetic
# label vectors: the counts it prints, the files it writes to MEASURE_DIR, the cache that spares a
# rerun, the cap, the dry run, no write, and no text on stdout. The database guard is stubbed to see
# the test database as a copy: the guard spec covers the guard itself.
RSpec.describe "script/knowledge_consolidation/measure.rb" do
  let(:dir) { Dir.mktmpdir("kc-measure") }
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }
  let(:vectors) { KnowledgeConsolidationSynth::Vectors.new }
  # The fake model's paths, by a word of the statement; a statement with none is left out of the answer.
  let(:paths) do
    { "factory" => %w[testing factory], "fixture" => %w[testing fixture], "release" => [ "release" ], "docs" => [ "documentation" ],
      "backup" => %w[deployment backup], "container" => %w[deployment container], "allowlist" => [ "security" ],
      "convention" => [ "conventions" ], "alpha" => [ "synth alpha" ], "beta" => [ "synth beta" ], "gamma" => [ "synth gamma" ],
      "checkout" => [ "synth checkout" ], "spec" => [ "testing" ] }
  end
  let(:placements) do
    { "Search" => %w[deployment backup], "Worker" => [ "background job" ], "Mailer" => [ "background job" ],
      "Notifier" => [ "background job" ], "Cli" => [], "Core" => [ "testing" ] }
  end
  let(:provider) { FakeProvider.new { |prompt, **| { ok: true, text: answer(prompt), error: nil, latency_ms: 1.0 } } }
  let(:tables) do
    %w[memory_entities memory_observations memory_relations maintenance_reports maintenance_report_rows maintenance_report_suppressions
       audit_logs change_sets settings]
  end

  before do
    allow(KnowledgeConsolidationMeasure::Guard).to receive(:database_name).and_return("graph_mem_test_r4copy")
    build_synth_app
    build_synth_shop
  end

  after { FileUtils.remove_entry(dir) }

  def with_env(values)
    saved = values.keys.to_h { |name| [ name, ENV.fetch(name, nil) ] }
    values.each { |name, value| ENV[name] = value }
    yield
  ensure
    saved.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
  end

  def measure(*args, provider: self.provider)
    out.truncate(0)
    out.rewind
    status = with_env("MEASURE_DIR" => dir) do
      with_llm_provider(provider) { KnowledgeConsolidationMeasure::CLI.run(args, out: out, err: err, embed: vectors) }
    end
    expect([ status, err.string ]).to eq([ 0, "" ])
    out.string
  end

  # The answer a model would give: a path per statement it can place, a kind per statement.
  def answer(prompt)
    if prompt.include?("You file the entities")
      entries = prompt.scan(/^\[(\d+)\] (\{.*\})$/).map { |id, json| [ id.to_i, JSON.parse(json)["name"] ] }
      return JSON.generate(entries.map { |id, name| { id: id, path: placements.find { |word, _| name.include?(word) }&.last || [] } })
    end

    entries = prompt.scan(/^\[(\d+)\] (.*)$/).filter_map do |id, text|
      path = paths.find { |word, _| text.include?(word) }&.last
      kind = text.include?("release") ? "decision" : "rule"
      next { id: id.to_i, kind: kind } if prompt.start_with?("For each fact give its kind")

      path && { id: id.to_i, path: path, kind: kind }
    end
    JSON.generate(facts: entries)
  end

  def facts!(entity, word, count, **attributes)
    Array.new(count) { |index| fs_observe!(entity, "SynthApp #{word} note #{index} for #{entity.name}", **attributes) }
  end

  def build_synth_app
    @root = fs_project!("SynthApp")
    @hub = fs_member!(@root, "SynthApp Conventions", "BestPractice")
    facts!(@hub, "factory", 6)
    facts!(@hub, "fixture", 6)
    facts!(@hub, "release", 9)
    facts!(@hub, "release", 1, perspective: "experience")
    facts!(@hub, "docs", 4)
    facts!(@hub, "misc", 4)
    @export = facts!(@root, "backup", 5).first
    facts!(@root, "container", 5)
    facts!(@root, "allowlist", 7)
    facts!(@root, "convention", 4)
    %w[alpha beta gamma].each { |word| facts!(@root, word, 1) }
    @source = fs_fact!(@root, "SynthApp allowlist must name the reverse proxy")
    @outdated = facts!(@root, "allowlist", 1, status: "obsolete", obsoleted_at: Time.current, obsolescence_reason: "synth").first
    @search = fs_member!(@root, "SynthApp Search", "Feature")
    facts!(@search, "search", 2)
    worker = fs_member!(@root, "SynthApp Worker")
    facts!(fs_member!(worker, "SynthApp Worker Queue"), "queue", 1)
    %w[Mailer Notifier Cli].each { |name| fs_member!(@root, "SynthApp #{name}") }
    fs_member!(@root, "SynthLib", "Gem")
    models = fs_member!(@root, "SynthApp Models")
    fs_observe!(models, "SynthApp models scanned", source: "project_scan:synth:reconcile")
    fs_member!(@root, MemoryEntity.create!(name: "SynthSub", entity_type: "Project"))
    review_rows
  end

  def build_synth_shop
    shop = fs_project!("SynthShop")
    core = fs_member!(shop, "SynthShop Core")
    facts!(core, "checkout", 12)
    facts!(core, "spec", 10)
  end

  def review_rows
    row("fact_supersede", "approved", { "fact_observation_id" => @source.id, "observation_id" => @outdated.id, "signals" => { "distance" => 0.1 } })
    row("fact_supersede", "active", { "fact_observation_id" => @source.id, "observation_id" => @export.id, "signals" => { "distance" => 0.41 } })
    release = @hub.memory_observations.find_by!("content LIKE ?", "%release note 0%")
    row("contradiction", "dismissed", { "observation_id_1" => release.id, "observation_id_2" => @search.memory_observations.first.id, "distance" => 0.2 })
    row("fact_supersede", "approved", { "fact_observation_id" => @source.id, "observation_id" => @export.id }, created_at: 40.days.ago)
  end

  def row(kind, status, payload, created_at: 2.days.ago)
    MaintenanceReportRow.create!(report_type: "compaction_review", row_uuid: SecureRandom.uuid, kind: kind, status: status,
                                 signature: "#{kind}|#{SecureRandom.hex(4)}", payload: payload.merge("kind" => kind), created_at: created_at)
  end

  # The lines of item `number`, without its title.
  def section(text, number)
    text.split(/^(?=\d+\. )/).find { |part| part.start_with?("#{number}. ") }.lines.drop(1).map(&:strip)
  end

  # A table's rows as hashes by column (a first cell may hold a space: "project 1").
  def rows(text, number)
    header, *rows = section(text, number).take_while { |line| !line.empty? }.select { |line| line.include?("  ") }.map(&:split)
    rows.map { |cells| header.zip([ cells.first(cells.size - header.size + 1).join(" "), *cells.last(header.size - 1) ]).to_h }
  end

  # A table's rows by their first cell.
  def table(text, number) = rows(text, number).to_h { |row| [ row.values.first, row ] }

  # Item 1's row for a project and a batch type.
  def batches(text, project, batch) = rows(text, 1).find { |row| row["project"] == project && row["batch"] == batch }

  def snapshot
    tables.to_h { |table| [ table, ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM #{table}") ] }
          .merge(touched: [ MemoryEntity.maximum(:updated_at), MemoryObservation.maximum(:updated_at), MemoryRelation.maximum(:updated_at) ])
  end

  it "prints items 1-11 as counts, own project first, and writes nothing" do
    before = snapshot
    text = measure("--project", "SynthApp")

    expect(snapshot).to eq(before)
    expect(text).to include("sent 5 of at most 300", "projects: 1 (own first)")
    expect(batches(text, "own", "path")).to include("nodes_over_bar" => "2", "facts_over_bar" => "55", "batches" => "4", "sent" => "4",
                                                   "failed" => "0", "answered" => "52")
    expect(batches(text, "own", "place")).to include("batches" => "1", "answered" => "5")
    expect(table(text, 2)["list 1"]).to include("facts" => "30", "topics_l1" => "3", "topics_l2" => "0", "depth" => "1", "leaf_min" => "4",
                                                "leaf_median" => "10", "leaf_max" => "12", "in_place" => "4", "in_place_pct" => "13.3")
    expect(table(text, 2)["list 2"]).to include("facts" => "25", "topics_l1" => "2", "in_place" => "3", "to_knowledge_child" => "4")
    expect(table(text, 3)["own"]).to include("root_facts" => "25", "new_topic" => "18", "name_match" => "4", "of_which_knowledge_child" => "4",
                                             "embedding_match" => "0", "in_place" => "3")
    expect(table(text, 5)["area"]).to include("labels" => "9", "seed_by_key" => "6", "own" => "3", "own_no_vector" => "0", "seeds_unused" => "10")
    expect(table(text, 5)["subtopic"]).to include("labels" => "4", "seed_by_key" => "4")
    expect(section(text, 6).first).to match(/\Atopics 6; .* over MAX_TOPIC_NAME \(160\) 0\z/)
    expect(table(text, 7)["own"]).to include("children" => "9", "excl_scan" => "1", "excl_dependency" => "1", "excl_project" => "1",
                                             "excl_conventions" => "1", "eligible" => "5", "to_existing_topic" => "1", "to_new_topic" => "3",
                                             "stay_no_path" => "1", "new_root_topics" => "1", "entity_only_topics" => "1", "moved_along" => "1",
                                             "depth_before" => "2", "depth_after" => "3")
    expect(section(text, 8).first).to include("rule 41, how_it_works 0, decision 9,", "work_log 1,", "includes 1 experience")
    expect(section(text, 9).first).to eq("rows 2; a fact gone 0; found by a term 0")
    expect(table(text, 9)["approved"]).to include("band" => "near", "rows" => "1", "today_le_0.20" => "1", "leaf_le_0.20" => "1")
    expect(table(text, 9)["pending"]).to include("band" => "far", "today_le_0.20" => "0", "today_le_0.45" => "1", "leaf_le_0.45" => "0")
    expect(section(text, 10).first).to include("rows 1;", "two holders today (the leaf scope drops them) 1;")
    expect(table(text, 11)["own"]).to include("path_batches" => "4", "kind_batches" => "1", "placement_batches" => "1", "level2_topics" => "6",
                                              "total" => "12", "complete" => "yes")
  end

  it "prints no fact text, label, entity or project name" do
    text = measure("--set", "ADOPT_HOLDERS=1", "--set", "ADOPT_PROJECTS=1")
    words = %w[testing factory fixture release documentation deployment backup container security background]

    expect(text).not_to match(/synth|graph.?mem/i)
    expect(text).not_to match(/\b(#{words.join('|')})\b/)
    expect(text).to include("projects: 3 (own Project not found: none is labelled own)", "start (10/1/1) 1; half (5/1/1) 1; double (20/2/2) 0")
    expect(table(text, 11).keys).to eq([ "project 1", "project 2", "project 3", "all" ])
  end

  it "writes the samples and the labels to MEASURE_DIR only, readable by the owner alone" do
    text = measure("--project", "SynthApp")
    files = text.lines.map(&:strip).select { |line| line.start_with?(dir) }

    expect(files.map { |path| File.basename(path) }).to eq(%w[facts_sample.tsv entities_sample.tsv labels_sample.tsv labels.tsv pairs.tsv])
    expect(files.map { |path| File.stat(path).mode & 0o777 }.uniq).to eq([ 0o600 ])
    expect(File.stat(File.dirname(files.first)).mode & 0o777).to eq(0o700)
    facts = File.readlines(files.first)
    expect(facts.size).to eq(51)
    expect(facts.first.split("\t")).to start_with("list", "fact_id", "kind", "path")
    expect(File.read(files.first)).to include("SynthApp Conventions › testing")
    expect(File.readlines(files[1]).size).to eq(6)
    expect(File.read(files[1])).to include("SynthApp › background job")
    expect(File.readlines(files.last).size).to eq(4)
  end

  it "answers a rerun from the cache, and stops at --max-calls" do
    measure("--project", "SynthApp")
    expect(provider.calls.size).to eq(5)

    again = measure("--project", "SynthApp")
    expect(provider.calls.size).to eq(5)
    expect(again).to include("sent 0 of at most 300")
    expect(batches(again, "own", "path")).to include("cached" => "4", "sent" => "0")

    capped = FakeProvider.new { |prompt, **| { ok: true, text: answer(prompt), error: nil, latency_ms: 1.0 } }
    FileUtils.rm_rf(File.join(dir, "cache"))
    text = measure("--project", "SynthApp", "--max-calls", "1", provider: capped)
    expect(capped.calls.size).to eq(1)
    expect(text).to include("stopped: cap")
    expect(table(text, 11)["own"]).to include("complete" => "no")
  end

  it "sends nothing with --dry-llm and still counts the batches of a full first pass" do
    text = measure("--project", "SynthApp", "--dry-llm", "--kind-batches")

    expect(provider.calls).to be_empty
    expect(text).to include("dry run, nothing sent")
    expect(batches(text, "own", "path")).to include("batches" => "4", "not_asked" => "4", "answered" => "0")
    expect(batches(text, "own", "kind")).to include("batches" => "1", "not_asked" => "1")
    expect(table(text, 11)["own"]).to include("path_batches" => "4", "kind_batches" => "1", "level2_topics" => "0")
  end

  it "asks the kind-only batches last with --kind-batches" do
    text = measure("--project", "SynthApp", "--kind-batches")

    expect(provider.calls.size).to eq(6)
    expect(provider.calls.last.prompt).to start_with("For each fact give its kind")
    expect(section(text, 8).first).to include("rule ")
  end

  it "counts a failing model by error class, never its message, and stops after three failures in a row" do
    failing = FakeProvider.new { |*| raise "SynthApp secret statement" }
    text = measure("--project", "SynthApp", provider: failing)

    expect(failing.calls.size).to eq(3)
    expect(text).to include("stopped: llm_unavailable")
    expect(text).not_to include("secret")
  end

  it "takes this repository's own Project first when no --project is given" do
    own = fs_project!(Rails.application.class.module_parent_name.underscore)
    fs_observe!(own, "synth own note")
    runner = KnowledgeConsolidationMeasure::Runner.new(
      config: KnowledgeConsolidationMeasure::Config.from(env: {}), options: { max_calls: 0, dry_llm: true }, client: nil,
      embedder: KnowledgeConsolidationMeasure::Embedder.new(embed: nil, store: KnowledgeConsolidationMeasure::ScratchStore.new(dir), model: "m"),
      store: KnowledgeConsolidationMeasure::ScratchStore.new(dir), chain: "ollama", request_options: {}
    )

    runs = KnowledgeConsolidationMeasure::Guard.read_only { runner.call }.runs
    expect(runs.map { |run| [ run.label, run.data.root.id ] }.first).to eq([ "own", own.id ])
    expect(runs.map(&:label)).to eq([ "own", "project 1", "project 2", "project 3" ])
  end
end
