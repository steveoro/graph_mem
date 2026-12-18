# frozen_string_literal: true

require "rails_helper"
require "tmpdir"
require Rails.root.join("script/knowledge_consolidation/cli").to_s
require_relative "knowledge_consolidation_synth"

# R4-0's measuring run for labels end to end on synthetic projects (SynthApp, SynthShop) in the test
# database, through the real Llm::Router judge client with fake providers in place of Ollama and the
# bridge, and synthetic label vectors: the counts it prints, the pass bars (no verdict on a missing
# input), the files it writes to MEASURE_DIR, the cache that spares a rerun (and never reads an answer
# to another prompt version, whatever the --timeout), the follow-up round for what an answer leaves
# out, the near bypass and the fix-and-issue pairs, a long aspect row broken down by theme, the cap,
# the dry run, the stop per project, the providers, the local probe, no write, and no text on stdout.
# The database guard is stubbed to see the test database as a copy: the guard spec covers the guard
# itself.
RSpec.describe "script/knowledge_consolidation/measure.rb" do
  # The fake model's answer per fact, by a word of the statement: aspects and themes; a statement
  # with none of the words is left out of the answer, and so is the last of a full batch (as a model
  # cut at its output limit would), which the follow-up round asks again.
  let(:fact_rules) do
    { "factory" => [ %w[testing], [ "factories" ] ], "fixture" => [ %w[testing], [ "test fixtures" ] ], "release" => [ %w[release], [] ],
      "retry" => [ %w[implementation], [ "retry policy" ] ], "backup" => [ %w[deployment], %w[backup container] ],
      "allowlist" => [ %w[configuration security], [ "host allowlist" ] ],
      "billing" => [ %w[implementation frobnication], [ "synth billing", "invoice" ] ], "queue" => [ %w[implementation], [ "queue depth" ] ],
      "search" => [ [ "user interface" ], %w[search] ], "checkout" => [ %w[implementation], [ "cart total" ] ],
      "crash" => [ %w[implementation], %w[validation] ], "patch" => [ %w[implementation], %w[controller scheduling] ], "flaky" => [ %w[testing], [] ] }
  end
  # The kind per fact, by a word of the statement; "rule" for any other.
  let(:kind_rules) { { "release" => "decision", "crash" => "issue", "patch" => "fix" } }
  # Per entity, by a word of its description.
  let(:entity_rules) do
    { "rules" => [ %w[convention], [] ], "payments" => [ %w[implementation], %w[billing] ], "jobs" => [ %w[implementation], [ "background job" ] ],
      "pending" => [ [], [] ], "lookup" => [ [ "user interface" ], %w[search] ], "tables" => [ [ "data model" ], %w[schema] ],
      "shop" => [ %w[implementation], %w[checkout] ] }
  end

  let(:dir) { Dir.mktmpdir("kc-measure") }
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }
  let(:vectors) { KnowledgeConsolidationSynth::Vectors.new("test fixtures" => [ "fixture", 0.04 ]) }
  let(:provider) { FakeProvider.new(name: "ollama") { |prompt, **| { ok: true, text: answer(prompt), error: nil, latency_ms: 1.0 } } }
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
      with_llm_provider(provider) { KnowledgeConsolidationMeasure::CLI.run(args.map(&:to_s), out: out, err: err, embed: vectors) }
    end
    expect([ status, err.string ]).to eq([ 0, "" ])
    out.string
  end

  # The answer a model would give: labels per statement or entity it knows a word of, a kind per statement.
  def answer(prompt)
    entries = if prompt.include?("You label the entities")
      prompt.scan(/^\[(\d+)\] (\{.*\})$/).filter_map do |id, json|
        rule = entity_rules.find { |word, _| JSON.parse(json)["description"].include?(word) }&.last
        rule && { id: id.to_i, aspects: rule[0], themes: rule[1] }
      end
    else
      lines = prompt.scan(/^\[(\d+)\] (.*)$/)
      lines = lines.first(lines.size - 1) if lines.size == KnowledgeConsolidationMeasure::Config::BATCH_SIZE
      lines.filter_map do |id, text|
        rule = fact_rules.find { |word, _| text.include?(word) }&.last
        rule && { id: id.to_i, aspects: rule[0], themes: rule[1], kind: kind_rules.find { |word, _| text.include?(word) }&.last || "rule" }
      end
    end
    JSON.generate(answers: entries)
  end

  def facts!(entity, word, count, **attributes)
    Array.new(count) { |index| fs_observe!(entity, "#{word} note #{index} of the synth app", **attributes) }
  end

  def build_synth_app
    @root = fs_project!("SynthApp")
    @hub = fs_member!(@root, "SynthApp Conventions", "BestPractice", description: "holds the team rules")
    { "factory" => 6, "fixture" => 6, "release" => 5 }.each { |word, count| facts!(@hub, word, count) }
    facts!(@hub, "release", 1, perspective: "experience")
    { "retry" => 3, "misc" => 2 }.each { |word, count| facts!(@hub, word, count) }
    @export = facts!(@root, "backup", 3).first
    facts!(@root, "allowlist", 2)
    @source = fs_fact!(@root, "the allowlist must name the reverse proxy")
    @outdated = facts!(@root, "allowlist", 1, status: "obsolete", obsoleted_at: Time.current, obsolescence_reason: "synth").first
    billing = fs_member!(@root, "SynthBilling", description: "payments and invoices")
    facts!(billing, "billing", 3)
    worker = fs_member!(@root, "SynthApp Worker", description: "runs jobs")
    MemoryRelation.create!(from_entity: worker, to_entity: billing, relation_type: "depends_on")
    facts!(fs_member!(worker, "SynthApp Worker Queue", description: "holds pending items"), "queue", 1)
    @search = fs_member!(@root, "SynthApp Search", "Feature", description: "lookup of records")
    facts!(@search, "search", 1)
    models = fs_member!(@root, "SynthApp Models", description: "the tables")
    fs_observe!(models, "models scanned", source: "project_scan:synth:reconcile")
    review_rows
  end

  def build_synth_shop
    @shop = fs_project!("SynthShop")
    core = fs_member!(@shop, "SynthShop Core", description: "the shop core")
    facts!(core, "checkout", 4)
    facts!(core, "factory", 2)
  end

  def review_rows
    row("fact_supersede", "approved", { "fact_observation_id" => @source.id, "observation_id" => @outdated.id, "signals" => { "distance" => 0.1 } })
    @example = row("fact_supersede", "active", { "fact_observation_id" => @source.id, "observation_id" => @export.id, "signals" => { "distance" => 0.41 } })
    release = @hub.memory_observations.find_by!("content LIKE ?", "release note 0%")
    row("contradiction", "dismissed", { "observation_id_1" => release.id, "observation_id_2" => @search.memory_observations.first.id, "distance" => 0.2 })
    row("fact_supersede", "approved", { "fact_observation_id" => @source.id, "observation_id" => @export.id }, created_at: 40.days.ago)
  end

  def row(kind, status, payload, created_at: 2.days.ago)
    MaintenanceReportRow.create!(report_type: "compaction_review", row_uuid: SecureRandom.uuid, kind: kind, status: status,
                                 signature: "#{kind}|#{SecureRandom.hex(4)}", payload: payload.merge("kind" => kind), created_at: created_at)
  end

  # The lines of item `number`, without its title.
  def section(text, number)
    text.split(/^(?=\d+\. )/).find { |part| part.start_with?("#{number}. ") }.lines.drop(1).map(&:strip).reject(&:empty?)
  end

  # The rows, as hashes by column, of item `number`'s table whose header holds `column` (cells are two spaces apart).
  def table(text, number, column)
    lines = section(text, number)
    start = lines.index { |line| line.split(/\s{2,}/).include?(column) }
    header = lines[start].split(/\s{2,}/)
    lines.drop(start + 1).map { |line| line.split(/\s{2,}/) }.take_while { |cells| cells.size == header.size }.map { |cells| header.zip(cells).to_h }
  end

  # The row whose first cells are `firsts`.
  def row_of(text, number, column, *firsts) = table(text, number, column).find { |row| row.values.first(firsts.size) == firsts }

  def snapshot
    tables.to_h { |table| [ table, ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM #{table}") ] }
          .merge(touched: [ MemoryEntity.maximum(:updated_at), MemoryObservation.maximum(:updated_at), MemoryRelation.maximum(:updated_at) ])
  end

  it "prints items 1-5 as counts for the own project, and writes nothing" do
    before = snapshot
    text = measure("--project", "SynthApp", "--example-row", @example.id)

    expect(snapshot).to eq(before)
    expect(text).to include("sent 4 of at most 300", "projects: 1 (own first)", " NEAR_BYPASS_DISTANCE=0.1 ", " LABEL_SHARE_DISTANCE=0.05 ")
    # The first batch's last fact and the two facts the model never answers go to one follow-up batch: one comes back.
    expect(row_of(text, 1, "prod_cloud", "own")).to include("prod_cloud" => "no", "facts" => "34", "measure_only" => "1", "entities" => "6",
                                                           "fact_batches" => "3", "entity_batches" => "1", "sent" => "4", "not_asked" => "0",
                                                           "facts_answered" => "32", "entities_answered" => "6", "reasked" => "3",
                                                           "still_unanswered" => "2", "status" => "complete")
    expect(row_of(text, 1, "failed", "own")).to include("failed" => "0", "by_cloud" => "0", "by_local" => "4")
    expect(section(text, 1).last).to eq("local probe: not run (the judge chain has no cloud entry: every batch above is the local model's)")
    expect(row_of(text, 2, "answered", "own", "facts")).to include("answered" => "32", "none" => "0.0", "one" => "21.9", "two" => "59.4",
                                                                   "three_plus" => "18.8", "with_aspect" => "100.0", "with_theme" => "78.1",
                                                                   "two_themes" => "9.4", "aspect_and_theme" => "78.1")
    expect(row_of(text, 2, "answered", "own", "entities")).to include("answered" => "6", "none" => "16.7", "two" => "66.7")
    expect(row_of(text, 3, "seed_key", "own", "facts")).to include("themes" => "28", "distinct" => "8", "seed_key" => "13", "aspect_key" => "0",
                                                                   "learned_key" => "2", "embedding" => "6", "new" => "7", "single_use" => "1",
                                                                   "name_rule" => "3", "capped" => "1", "new_kept" => "3", "new_dropped" => "1",
                                                                   "new_mean_per_batch" => "1.0", "new_max_per_batch" => "2", "aspects_outside" => "3")
    expect(row_of(text, 3, "seed_key", "own", "entities")).to include("themes" => "4", "seed_key" => "3", "new" => "1", "new_kept" => "1")
    expect(row_of(text, 3, "no_key", "own", "facts")).to include("no_key" => "13", "emb_le_0.05" => "6", "emb_le_0.05_margin" => "6",
                                                                 "emb_le_0.15" => "6", "no_vector" => "0")
    expect(section(text, 3)).to include("learned themes the bars would adopt (uses/holders/projects): start (10/3/2) 0; half (5/2/1) 0; double (20/6/4) 0")
    expect(row_of(text, 4, "own_label", "own")).to include("entities" => "6", "own_label" => "5", "any_label" => "6", "root_children" => "5",
                                                           "root_children_labelled" => "5", "facts_answered" => "32", "theme_by_inheritance_only" => "1",
                                                           "scan_facts" => "1", "scan_facts_with_theme" => "1", "entity_labels" => "9",
                                                           "repeat_hinted" => "0")
    expect(table(text, 5, "judged")).to eq([ { "project" => "own", "list" => "L1", "facts" => "23", "labels" => "6", "rows" => "6",
                                               "largest_aspect" => "12", "aspects_over_bar" => "0", "largest_theme" => "6",
                                               "largest_sub_row" => "-", "judged" => "12" } ])
    # The two facts never answered are unanswered, not facts with no own label.
    expect(table(text, 5, "unanswered")).to eq([ { "project" => "own", "list" => "L1", "facts" => "23", "answered" => "21", "unanswered" => "2",
                                                   "no_own_label" => "0", "no_own_pct_of_answered" => "0.0", "load_median_pct" => "26.1",
                                                   "load_max_pct" => "52.2" } ])
  end

  it "prints items 6-10 and the pass bars' inputs" do
    text = measure("--project", "SynthApp", "--example-row", @example.id)

    expect(section(text, 6).first).to eq("rows 2; a fact gone 0; not in the measured projects 0; both facts answered 2; found by a term 0")
    expect(row_of(text, 6, "band", "approved", "near", "0.20")).to include("rows" => "1", "today" => "1", "own" => "1", "own+bypass" => "1",
                                                                           "inherited" => "1", "any" => "1", "any+bypass" => "1")
    expect(row_of(text, 6, "band", "pending", "far", "0.20")).to include("today" => "0")
    expect(row_of(text, 6, "band", "pending", "far", "0.45")).to include("today" => "1", "own" => "0", "own+bypass" => "0", "inherited" => "0",
                                                                         "inherited+bypass" => "0", "any" => "0", "any+bypass" => "0")
    expect(table(text, 6, "fix_newer")).to eq([ { "status" => "approved", "rows" => "1", "fix_and_issue" => "0", "fix_newer" => "0" },
                                                { "status" => "pending", "rows" => "1", "fix_and_issue" => "0", "fix_newer" => "0" } ])
    expect(section(text, 6)).to include("the example (pending, far), a candidate at 0.2/0.45: today no/yes; own no/no; own+bypass no/no; " \
                                        "inherited no/no; inherited+bypass no/no; any no/no; any+bypass no/no")
    expect(row_of(text, 7, "share_own", "dismissed")).to include("rows" => "1", "share_own" => "0", "share_any" => "0", "kept_own" => "1",
                                                                 "kept_inherited" => "1", "kept_any" => "0", "kept_any+bypass" => "0")
    expect(row_of(text, 8, "entities", "factory", "all")).to include("projects" => "1", "facts" => "6", "entities" => "0")
    expect(row_of(text, 8, "entities", "backup", "own")).to include("facts" => "3", "entities" => "0")
    expect(row_of(text, 8, "entities", "migration", "all")).to include("projects" => "0", "facts" => "0")
    expect(section(text, 9).first).to eq("rule 26, how_it_works 0, decision 5, location 0, fix 0, issue 0, work_log 1, none 0 (work_log includes 1 experience facts)")
    expect(row_of(text, 10, "summaries", "own")).to include("fact_batches" => "2", "entity_batches" => "1", "summaries" => "4", "total" => "7",
                                                            "complete" => "yes")
    expect(section(text, 10).last).to start_with("passes at CALLS_PER_RUN (60): all projects 1; the projects allowed to the cloud in production 0 (")
    expect(section(text, 11)).to include(
      a_string_starting_with("facts: score facts_sample.tsv, 29 facts"), a_string_starting_with("entities: score entities_sample.tsv, 6 answered"),
      a_string_starting_with("mappings: score labels_sample.tsv, 1 of 1 themes"),
      "fragmentation: theme assignments on facts on a seed or on a theme 3+ facts share 28 of 28 (100.0%; bar 70%): passed",
      "fragmentation: new themes per 10 facts labelled 0.94 (3 new over 32 facts; bar 1.0): passed",
      "long lists: L1 of own (23 facts, 21 answered, 2 unanswered): largest aspect row 12 (none over the bar), largest theme row 6, " \
      "largest sub-row none; largest row judged 12 (bar 40, on theme rows, sub-rows and aspect rows not over it), " \
      "no own label 0.0% of the answered (bar 10%): passed",
      "pairing, own: approved near pairs a candidate at 0.2, 1 of 1; the example a candidate at 0.45, no: passed",
      "pairing, any+bypass: approved near pairs a candidate at 0.2, 1 of 1; the example a candidate at 0.45, no: passed",
      "pairing: the narrowest way that passes (the variant R4-2 takes; narrowest first: own, own+bypass, inherited, inherited+bypass, any, " \
      "any+bypass): own",
      "calls: no measured project is allowed to the cloud in production: no verdict"
    )
  end

  it "keeps a bug report and its fix, labelled apart, by the near bypass only, takes own+bypass before any, and counts fixes newer than their issue" do
    booking = fs_member!(@root, "SynthApp Booking", description: "books slots")
    issue = fs_observe!(booking, "the booking form crash on a full slot", created_at: 3.days.ago)
    fix = fs_observe!(booking, "patch the scheduler to check the slot first", created_at: 1.day.ago)
    old_fix = fs_observe!(booking, "patch the form to check the slot", created_at: 5.days.ago)
    near = row("fact_supersede", "approved", { "fact_observation_id" => fix.id, "observation_id" => issue.id, "signals" => { "distance" => 0.06 } })
    row("fact_supersede", "dismissed", { "fact_observation_id" => issue.id, "observation_id" => old_fix.id, "signals" => { "distance" => 0.3 } })
    text = measure("--project", "SynthApp", "--example-row", @example.id)

    expect(row_of(text, 6, "band", "approved", "near", "0.20")).to include("rows" => "2", "today" => "2", "own" => "1", "own+bypass" => "2",
                                                                           "inherited" => "1", "inherited+bypass" => "2", "any" => "2", "any+bypass" => "2")
    expect(row_of(text, 6, "band", "dismissed", "far", "0.45")).to include("rows" => "1", "today" => "1", "own" => "0", "own+bypass" => "0")
    expect(table(text, 6, "fix_newer")).to eq([ { "status" => "approved", "rows" => "2", "fix_and_issue" => "1", "fix_newer" => "1" },
                                                { "status" => "dismissed", "rows" => "1", "fix_and_issue" => "1", "fix_newer" => "0" },
                                                { "status" => "pending", "rows" => "1", "fix_and_issue" => "0", "fix_newer" => "0" } ])
    expect(section(text, 9).first).to start_with("rule 26, how_it_works 0, decision 5, location 0, fix 2, issue 1, work_log 1, none 0")
    expect(section(text, 11)).to include(
      "pairing, own: approved near pairs a candidate at 0.2, 1 of 2; the example a candidate at 0.45, no: missed",
      "pairing, own+bypass: approved near pairs a candidate at 0.2, 2 of 2; the example a candidate at 0.45, no: passed",
      "pairing, inherited: approved near pairs a candidate at 0.2, 1 of 2; the example a candidate at 0.45, no: missed",
      "pairing, any: approved near pairs a candidate at 0.2, 2 of 2; the example a candidate at 0.45, no: passed",
      a_string_ending_with("any+bypass): own+bypass")
    )

    pairs = File.readlines(text.lines.map(&:strip).find { |line| line.end_with?("pairs.tsv") }).map { |line| line.chomp.split("\t", -1) }
    found = pairs.drop(1).map { |cells| pairs.first.zip(cells).to_h }.find { |cells| cells["row_id"] == near.id.to_s }
    expect(found).to include("first_kind" => "fix", "second_kind" => "issue", "fix_newer" => "yes", "own_le_0.20" => "", "own+bypass_le_0.20" => "yes")

    tight = measure("--project", "SynthApp", "--example-row", @example.id, "--set", "NEAR_BYPASS_DISTANCE=0.05")
    expect(tight).to include(" NEAR_BYPASS_DISTANCE=0.05 ")
    expect(section(tight, 11)).to include("pairing, own+bypass: approved near pairs a candidate at 0.2, 1 of 2; the example a candidate at 0.45, no: missed",
                                          a_string_ending_with("any+bypass): any"))
  end

  it "breaks an aspect row over the bar down by its facts' themes, and judges the bar on theme rows and sub-rows" do
    kit = fs_project!("SynthKit")
    specs = fs_member!(kit, "SynthKit Specs", description: "the spec rules")
    { "factory" => 24, "fixture" => 18, "flaky" => 5 }.each { |word, count| facts!(specs, word, count) }
    text = measure("--project", "SynthKit")

    # 47 testing facts: over the bar, broken down into factory 24, fixture 18 and 5 with no theme.
    expect(row_of(text, 1, "prod_cloud", "own")).to include("facts_answered" => "47", "reasked" => "2", "still_unanswered" => "0")
    expect(table(text, 5, "judged")).to eq([ { "project" => "own", "list" => "L1", "facts" => "47", "labels" => "3", "rows" => "3",
                                               "largest_aspect" => "47", "aspects_over_bar" => "1", "largest_theme" => "24",
                                               "largest_sub_row" => "24", "judged" => "24" } ])
    expect(section(text, 11)).to include(
      "long lists: L1 of own (47 facts, 47 answered, 0 unanswered): largest aspect row 47 (1 over the bar, broken down by theme), " \
      "largest theme row 24, largest sub-row 24; largest row judged 24 (bar 40, on theme rows, sub-rows and aspect rows not over it), " \
      "no own label 0.0% of the answered (bar 10%): passed"
    )
  end

  it "prints no verdict, never passed, on a bar whose input is missing" do
    MaintenanceReportRow.where(kind: "fact_supersede", status: "approved").update_all(status: "dismissed")
    text = measure("--project", "SynthApp", "--example-row", @example.id)

    expect(section(text, 11)).to include(
      "pairing, own: approved near pairs a candidate at 0.2, 0 of 0; the example a candidate at 0.45, no: no verdict",
      "pairing, own+bypass: approved near pairs a candidate at 0.2, 0 of 0; the example a candidate at 0.45, no: no verdict",
      a_string_ending_with("any+bypass): no verdict")
    )

    shop = measure("--project", "SynthShop", "--dry-llm")
    expect(section(shop, 11)).to include(
      "fragmentation: theme assignments on facts on a seed or on a theme 3+ facts share 0 of 0 (0.0%; bar 70%): no verdict",
      "fragmentation: new themes per 10 facts labelled 0 (0 new over 0 facts; bar 1.0): no verdict",
      "long lists: no list over OUTLINE_MIN_FACTS in the first project: no verdict",
      "calls: no measured project is allowed to the cloud in production: no verdict"
    )
  end

  it "prints no fact text, learned label, entity or project name" do
    text = measure
    words = %w[testing fixture release deployment container security implementation invoice retry allowlist checkout billing schema convention note cart]

    expect(text).not_to match(/synth|graph.?mem/i)
    expect(text).not_to match(/\b(#{words.join('|')})\b/)
    expect(text).to include("projects: 2 (own Project not found: none is labelled own)")
    expect(table(text, 1, "prod_cloud").map { |row| row["project"] }).to eq([ "project 1", "project 2" ])
    expect(row_of(text, 8, "entities", "factory", "all")).to include("projects" => "2", "facts" => "8")
    expect(table(text, 10, "summaries").map { |row| row["project"] }).to eq([ "project 1", "project 2", "all", "prod_cloud" ])
  end

  it "writes the samples and the labels to MEASURE_DIR only, readable by the owner alone" do
    text = measure("--project", "SynthApp")
    files = text.lines.map(&:strip).select { |line| line.start_with?(dir) }

    expect(files.map { |path| File.basename(path) }).to eq(%w[facts_sample.tsv entities_sample.tsv labels_sample.tsv labels.tsv pairs.tsv])
    expect(files.map { |path| File.stat(path).mode & 0o777 }.uniq).to eq([ 0o600 ])
    expect(File.stat(File.dirname(files.first)).mode & 0o777).to eq(0o700)
    facts = File.readlines(files.first)
    expect(facts.size).to eq(30)
    expect(facts.first.split("\t")).to start_with("list", "fact_id", "entity", "kind", "aspects", "themes")
    expect(File.read(files.first)).to include("SynthApp Conventions", "testing\tfixture\ttest fixtures")
    expect(File.readlines(files[1]).size).to eq(7)
    expect(File.read(files[2]).lines.last.split("\t").first(2)).to eq([ "test fixtures", "fixture" ])
    expect(File.readlines(files[3]).size).to eq(21)
    expect(File.readlines(files.last).size).to eq(4)
  end

  it "answers a rerun from the cache, never from an answer to another prompt version, and stops at --max-calls" do
    measure("--project", "SynthApp")
    expect(provider.calls.size).to eq(4)
    key = KnowledgeConsolidationMeasure::ScratchStore.key("answer", "labels-2", "ollama", "chain", provider.calls.first.prompt)
    expect(KnowledgeConsolidationMeasure::ScratchStore.new(dir).cached(:answers)[key]).to include("p" => "ollama")

    # The follow-up batch too: the cached answers leave out the same facts, so the follow-up prompt is the same.
    again = measure("--project", "SynthApp")
    expect(provider.calls.size).to eq(4)
    expect(again).to include("sent 0 of at most 300")
    expect(row_of(again, 1, "prod_cloud", "own")).to include("cached" => "4", "sent" => "0", "reasked" => "3", "status" => "complete")
    expect(row_of(again, 1, "failed", "own")).to include("by_local" => "4")

    old = FakeProvider.new(name: "ollama") { |prompt, **| { ok: true, text: answer(prompt), error: nil, latency_ms: 1.0 } }
    FileUtils.rm_rf(File.join(dir, "cache"))
    store = KnowledgeConsolidationMeasure::ScratchStore.new(dir)
    # The tree's key, and labels-1's (the six kinds): neither is read.
    provider.calls.each do |call|
      store.remember(:answers, KnowledgeConsolidationMeasure::ScratchStore.key("answer", "ollama", call.prompt), answer(call.prompt))
      store.remember(:answers, KnowledgeConsolidationMeasure::ScratchStore.key("answer", "labels-1", "ollama", "chain", call.prompt), { "t" => answer(call.prompt) })
    end
    # The follow-up of the first batch's last fact is capped too.
    capped = measure("--project", "SynthApp", "--max-calls", "1", provider: old)
    expect(old.calls.size).to eq(1)
    expect(capped).to include("stopped: cap")
    expect(row_of(capped, 1, "prod_cloud", "own")).to include("sent" => "1", "cached" => "0", "not_asked" => "3", "reasked" => "1",
                                                             "still_unanswered" => "1", "status" => "cap")
    expect(row_of(capped, 10, "summaries", "own")).to include("complete" => "no")
  end

  it "sends --timeout as each request's timeout (300 s by default), and a rerun with another timeout reads the cache" do
    text = measure("--project", "SynthApp", "--timeout", "450")
    expect(provider.calls.map(&:options)).to all(include(timeout: 450, num_predict: 2_048, format: "json"))
    expect(provider.calls.size).to eq(4)
    expect(text).to include("timeout 450s)")

    again = measure("--project", "SynthApp")
    expect(provider.calls.size).to eq(4)
    expect(again).to include("timeout 300s)", "sent 0 of at most 300")

    FileUtils.rm_rf(File.join(dir, "cache"))
    measure("--project", "SynthApp")
    expect(provider.calls.drop(4).map { |call| call.options[:timeout] }).to eq([ 300 ] * 4)
  end

  it "sends nothing with --dry-llm and still counts the batches of a full first pass" do
    text = measure("--project", "SynthApp", "--dry-llm")

    expect(provider.calls).to be_empty
    expect(text).to include("dry run, nothing sent")
    # No fact answered: none counts as a fact with no own label, and the bar has no verdict.
    expect(text).to include("long lists: L1 of own (23 facts, 0 answered, 23 unanswered): largest aspect row 0 (none over the bar), " \
                            "largest theme row 0, largest sub-row none; largest row judged 0 (bar 40, on theme rows, sub-rows and aspect rows " \
                            "not over it), no own label 0.0% of the answered (bar 10%): no verdict")
    expect(row_of(text, 5, "unanswered", "own")).to include("answered" => "0", "unanswered" => "23", "no_own_label" => "0")
    expect(row_of(text, 1, "prod_cloud", "own")).to include("fact_batches" => "2", "entity_batches" => "1", "not_asked" => "3",
                                                           "facts_answered" => "0", "reasked" => "0", "status" => "dry")
    expect(row_of(text, 10, "summaries", "own")).to include("fact_batches" => "2", "entity_batches" => "1", "summaries" => "0", "total" => "3")
  end

  it "stops a project after three failures in a row, counts them by class, never the message, and goes on with the next project" do
    log = fs_project!("SynthLog")
    facts!(fs_member!(log, "SynthLog Store", description: "stores lines"), "log line", 45)
    sent = 0
    failing = FakeProvider.new(name: "ollama") do |prompt, **|
      next { ok: true, text: answer(prompt), error: nil, latency_ms: 1.0 } unless prompt.include?("log line")

      sent += 1
      raise Timeout::Error, "SynthLog secret statement" if sent == 3

      { ok: true, text: sent == 1 ? "  " : "synth, not JSON", error: nil, latency_ms: 1.0 }
    end
    text = measure(provider: failing)

    expect(sent).to eq(3)
    expect(text).to include("projects stopped after 3 failures in a row: 1", "llm errors: Timeout::Error 1")
    expect(text).not_to include("secret")
    expect(row_of(text, 1, "prod_cloud", "project 1")).to include("fact_batches" => "3", "entity_batches" => "1", "sent" => "3",
                                                                 "not_asked" => "1", "status" => "stopped")
    expect(row_of(text, 1, "failed", "project 1")).to include("failed" => "3", "empty" => "1", "parse" => "1", "timeout" => "1", "refused" => "0")
    expect(table(text, 1, "prod_cloud").map { |row| row["status"] }).to eq(%w[stopped complete complete])
  end

  context "with a cloud entry before the local model" do
    let(:cloud) { FakeProvider.new(name: "agent_cli", cloud: true) { |prompt, **| { ok: true, text: answer(prompt), error: nil, latency_ms: 1.0 } } }

    before do
      AppSettings.llm_chain_judge = "agent_cli,ollama"
      Llm::Registry.override(:agent_cli, cloud)
    end

    it "counts the answers by provider, and sends the local probe of a project production keeps off the cloud to the local model only" do
      [ @root, @shop ].each { |root| root.update!(cloud_allowed: true) }
      text = measure("--production-cloud-off", @shop.id)

      expect(table(text, 1, "prod_cloud").map { |row| row.values_at("project", "prod_cloud", "copy_cloud") }).to eq([ [ "project 1", "yes", "yes" ],
                                                                                                                       [ "project 2", "no", "yes" ] ])
      expect(table(text, 1, "failed").map { |row| row.values_at("project", "by_cloud", "by_local") }).to eq([ [ "project 1", "4", "0" ], [ "project 2", "2", "0" ] ])
      expect(section(text, 1).last).to start_with("local probe on project 2 (production keeps it off the cloud; the cloud refused for these calls): " \
                                                  "batches 1, sent 1, cached 0, usable answers 1 (by_local 1, by_cloud 0)")
      expect([ cloud.calls.size, provider.calls.size ]).to eq([ 6, 1 ])
      expect(row_of(text, 10, "summaries", "prod_cloud")).to include("total" => "7")
      expect(section(text, 11)).to include("calls: a full first pass of the projects allowed to the cloud in production 7 calls, 1 passes at " \
                                           "CALLS_PER_RUN (bar 10): passed")
    end

    it "counts a cloud refusal as its own class when the chain has no local entry" do
      AppSettings.llm_chain_judge = "agent_cli"
      @root.update!(cloud_allowed: true)
      text = measure

      expect(row_of(text, 1, "failed", "project 1")).to include("failed" => "0", "by_cloud" => "4")
      expect(row_of(text, 1, "failed", "project 2")).to include("failed" => "2", "refused" => "2", "by_cloud" => "0")
      expect(text).to include("failure codes: cloud_not_allowed 2")
      expect(provider.calls).to be_empty
    end
  end

  it "takes this repository's own Project first when no --project is given" do
    own = fs_project!(Rails.application.class.module_parent_name.underscore)
    fs_observe!(own, "synth own note")
    store = KnowledgeConsolidationMeasure::ScratchStore.new(dir)
    runner = KnowledgeConsolidationMeasure::Runner.new(
      config: KnowledgeConsolidationMeasure::Config.from(env: {}), options: { max_calls: 0, dry_llm: true }, client: nil,
      embedder: KnowledgeConsolidationMeasure::Embedder.new(embed: nil, store: store, model: "m"), store: store, chain: "ollama", request_options: {}
    )

    runs = KnowledgeConsolidationMeasure::Guard.read_only { runner.call }.runs
    expect(runs.map { |run| [ run.label, run.data.root.id ] }.first).to eq([ "own", own.id ])
    expect(runs.map(&:label)).to eq([ "own", "project 1", "project 2" ])
  end
end
