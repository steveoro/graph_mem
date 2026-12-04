# frozen_string_literal: true

# The before/after gate of docs/plans/done/mariadb-vector-search-plan.md, Step 6 ("The gate"): recall@10, MRR and
# the latency of one search, in summary and subgraph mode, with the FULLTEXT switches off and on, on the fixed
# synthetic query set of spec/fixtures/search/eval_query_set.yml. PR H measures its entity channel with it
# (`fulltext:`), PR I the facts' channel (`facts:`, and the facts in the fixture).
#
# Lexical channels only: the specs have no embedding service, so the vector channels add nothing here.
#
#   SearchEval.seed!                                  # committed rows (InnoDB FULLTEXT sees no others)
#   SearchEval.measure(mode: :subgraph, fulltext: true, facts: true)
#   # => { recall: 0.83, mrr: 0.71, kinds: { "helps" => [recall, mrr], ... }, ranks: { "ord serv" => 1, ... },
#   #      median_ms: 4.2, p95_ms: 6.0 }
#   puts SearchEval.report                            # the markdown tables for the PR body
#   SearchEval.cleanup!
module SearchEval
  FIXTURE = Rails.root.join("spec/fixtures/search/eval_query_set.yml")
  K = 10
  # Ranks fetched per search: a relevant entity below them counts 0 in MRR.
  DEPTH = 50
  # The report's runs: mode, then each FULLTEXT channel's switch and weight (nil: its default,
  # AppSettings::SEARCH_WEIGHT_DEFAULTS), the entities' (PR H) then the facts' (PR I). The weights only apply to
  # summary mode (subgraph mode doesn't fuse with RRF), so the others are measured there only: PR H's 1.0 and
  # 0.5, and the facts' 0.1, 0.25 and 1.0, with the entities' channel off and on.
  Run = Data.define(:mode, :fulltext, :weight, :facts, :fact_weight)
  RUNS = [
    [ :summary, false, nil, false, nil ], [ :summary, true, nil, false, nil ], [ :summary, true, 1.0, false, nil ],
    [ :summary, true, 0.5, false, nil ],
    [ :summary, false, nil, true, nil ], [ :summary, false, nil, true, 0.1 ], [ :summary, false, nil, true, 0.25 ],
    [ :summary, false, nil, true, 1.0 ],
    [ :summary, true, nil, true, nil ], [ :summary, true, nil, true, 0.1 ], [ :summary, true, nil, true, 0.25 ],
    [ :summary, true, nil, true, 1.0 ],
    [ :subgraph, false, nil, false, nil ], [ :subgraph, true, nil, false, nil ], [ :subgraph, false, nil, true, nil ],
    [ :subgraph, true, nil, true, nil ]
  ].map { |values| Run.new(*values) }.freeze
  KINDS = %w[helps cant_help neutral fact_helps fact_cant_help].freeze
  SWITCH_VARS = %w[search_fulltext_enabled search_weight_fulltext search_fulltext_observations_enabled search_weight_observation_fulltext].freeze
  Query = Data.define(:query, :relevant, :kind, :note)

  module_function

  # @return [Hash] the fixture as loaded
  def set
    @set ||= YAML.safe_load_file(FIXTURE)
  end

  # @return [Array<Query>]
  def queries
    set.fetch("queries").map { |entry| Query.new(entry["query"], entry["relevant"], entry["kind"], entry["note"]) }
  end

  # The curated entities and the fillers, in one seeded shuffled order.
  #
  # @return [Array<Hash>] `{ name:, type:, aliases:, facts: }`
  def entity_specs
    @entity_specs ||= begin
      curated = set.fetch("entities").map do |entry|
        { name: entry["name"], type: entry["type"], aliases: entry["aliases"], facts: Array(entry["facts"]) }
      end
      fillers = set.fetch("fillers")
      random = Random.new(fillers["seed"])
      specs = (curated + filler_specs(fillers, curated, random)).shuffle(random: random)
      add_filler_facts(specs, fillers, curated)
    end
  end

  def filler_specs(fillers, curated, random)
    words = fillers["words"]
    taken = curated.map { |entry| entry[:name].downcase.split(/[^[:alnum:]]+/).to_set }
    pairs = words.combination(2).reject { |pair| taken.any? { |name_words| pair.all? { |word| name_words.include?(word) } } }
    Array.new(fillers["count"]) do |index|
      first, second = pairs[random.rand(pairs.size)].shuffle(random: random)
      aliases = ("#{words.sample(random: random)} #{words.sample(random: random)}" if (index % fillers["alias_every"]).zero?)
      { name: "Synth #{first.capitalize} #{second.capitalize} #{format('%03d', index)}", type: fillers["types"].sample(random: random),
        aliases: aliases, facts: [] }
    end
  end
  private_class_method :filler_specs

  # PR I: one fact per filler (a verb, three fact words, then another name word and the filler's own), from a
  # random of its own so PR H's entities come out as before. Never two words of one curated name or alias.
  def add_filler_facts(specs, fillers, curated)
    random = Random.new(fillers["seed"] + 1)
    taken = curated.flat_map { |entry| [ entry[:name], *entry[:aliases].to_s.split(",") ] }
                   .map { |text| text.downcase.split(/[^[:alnum:]]+/).to_set }
    specs.map do |spec|
      next spec unless spec[:facts].empty?

      own = spec[:name].downcase.split[1, 2].sample(random: random)
      other = (fillers["words"] - [ own ]).reject { |word| taken.any? { |set| set.include?(word) && set.include?(own) } }.sample(random: random)
      fact = "#{fillers['verbs'].sample(random: random)} the #{fillers['fact_words'].sample(3, random: random).join(' ')} of the #{other} #{own}."
      spec.merge(facts: [ fact ])
    end
  end
  private_class_method :add_filler_facts

  # Creates the set, committed, with no embedding. The facts go in with one insert per batch (no callbacks, no
  # audit rows: active, unembedded). Call cleanup! afterwards.
  #
  # @return [Integer] entities created
  def seed!
    now = Time.current
    EmbeddingService.suppress_inline_embeddings do
      entity_specs.each_slice(100) do |slice|
        facts = slice.flat_map do |spec|
          entity = MemoryEntity.create!(name: spec[:name], entity_type: spec[:type], aliases: spec[:aliases])
          spec[:facts].map { |content| { memory_entity_id: entity.id, content: content, created_at: now, updated_at: now } }
        end
        MemoryObservation.insert_all!(facts) if facts.any?
      end
    end
    entity_specs.size
  end

  # Removes the set (facts first) and the audit rows its creates left.
  def cleanup!
    ids = MemoryEntity.where(name: entity_specs.map { |spec| spec[:name] }).pluck(:id)
    MemoryObservation.where(memory_entity_id: ids).delete_all
    MemoryEntity.where(id: ids).delete_all
    CommittedRows.delete_audit_rows!(entity_ids: ids)
  end

  # @param mode [Symbol] :summary (ranked, RRF) or :subgraph (`include`)
  # @return [Array<String>] entity names, best first, at most DEPTH
  def ranked_names(query, mode:)
    if mode == :summary
      GraphSearch.call(query: query, context_scope: nil, per_page: DEPTH)[:results].pluck(:name)
    else
      GraphSearch.call(query: query, context_scope: nil, per_page: DEPTH, include: %w[relations])[:entities].pluck(:name)
    end
  end

  # Ranks every query, then times every query `passes` times, with the switches and weights set as given.
  #
  # @param mode [Symbol] :summary or :subgraph
  # @param fulltext [Boolean] search_fulltext_enabled during the run (removed afterwards)
  # @param weight [Float, nil] search_weight_fulltext during the run (nil: the default; removed afterwards)
  # @param facts [Boolean] search_fulltext_observations_enabled during the run (removed afterwards)
  # @param fact_weight [Float, nil] search_weight_observation_fulltext during the run (nil: the default)
  # @return [Hash] `recall`, `mrr` (means over the queries), `kinds` (`kind => [recall, mrr]`), `ranks`
  #   (`query => rank of the first relevant entity`, nil when not in DEPTH), `median_ms`, `p95_ms`
  def measure(mode:, fulltext:, weight: nil, facts: false, fact_weight: nil, passes: 5)
    AppSettings.search_fulltext_enabled = fulltext
    AppSettings.search_weight_fulltext = weight if weight
    AppSettings.search_fulltext_observations_enabled = facts
    AppSettings.search_weight_observation_fulltext = fact_weight if fact_weight
    rows = queries.map do |query|
      names = ranked_names(query.query, mode: mode)
      first = names.index { |name| query.relevant.include?(name) }
      { query: query, recall: (names.first(K) & query.relevant).size.fdiv(query.relevant.size), rr: first ? 1.0 / (first + 1) : 0.0,
        rank: first&.succ }
    end
    timings = Array.new(passes) do
      queries.map { |query| elapsed_ms { ranked_names(query.query, mode: mode) } }
    end.flatten.sort
    { recall: mean(rows.pluck(:recall)), mrr: mean(rows.pluck(:rr)),
      kinds: rows.group_by { |row| row[:query].kind }.transform_values { |list| [ mean(list.pluck(:recall)), mean(list.pluck(:rr)) ] },
      ranks: rows.to_h { |row| [ row[:query].query, row[:rank] ] },
      median_ms: timings[timings.size / 2], p95_ms: timings[(timings.size * 0.95).ceil - 1] }
  ensure
    AppSettings.where(var: SWITCH_VARS).delete_all
  end

  # @return [String] the summary table and the per-query ranks, markdown
  def report
    results = RUNS.to_h { |run| [ run, measure(**run.to_h) ] }
    lines = [ "Synthetic set: #{entity_specs.size} entities, #{entity_specs.sum { |spec| spec[:facts].size }} facts, #{queries.size} queries " \
              "(#{KINDS.map { |kind| "#{queries.count { |q| q.kind == kind }} #{kind}" }.join(', ')}); lexical channels only (no embedding service).", "",
              "| Mode | Names FULLTEXT | Facts FULLTEXT | recall@10 | MRR | #{KINDS.map { |kind| "#{kind} R@10 / MRR" }.join(' | ')} | median ms | p95 ms |",
              "|---|---|---|---|---|#{'---|' * KINDS.size}---|---|" ]
    results.each do |run, result|
      lines << "| #{run.mode} | #{switch_label(run.mode, run.fulltext, run.weight, 'fulltext')} | " \
               "#{switch_label(run.mode, run.facts, run.fact_weight, 'observation_fulltext')} | " \
               "#{format('%.3f', result[:recall])} | #{format('%.3f', result[:mrr])} | " \
               "#{KINDS.map { |kind| result[:kinds].fetch(kind, [ 0, 0 ]).map { |value| format('%.3f', value) }.join(' / ') }.join(' | ')} | " \
               "#{format('%.1f', result[:median_ms])} | #{format('%.1f', result[:p95_ms])} |"
    end
    columns = { "Summary off" => RUNS[0], "Summary names on" => RUNS[1], "Summary facts on" => RUNS[4],
                "Summary both on" => RUNS[8], "Summary both on (facts 0.1)" => RUNS[9], "Summary both on (facts 0.25)" => RUNS[10],
                "Summary both on (facts 1.0)" => RUNS[11],
                "Subgraph off" => RUNS[12], "Subgraph names on" => RUNS[13], "Subgraph facts on" => RUNS[14], "Subgraph both on" => RUNS[15] }
    lines += [ "", "Rank of the first relevant entity (- : not in the first #{DEPTH}):", "",
               "| Query | Kind | #{columns.keys.join(' | ')} |", "|---|---|#{'---|' * columns.size}" ]
    queries.each do |query|
      ranks = columns.values.map { |run| results[run][:ranks][query.query] || "-" }
      lines << "| `#{query.query}` (#{query.note}) | #{query.kind} | #{ranks.join(' | ')} |"
    end
    lines.join("\n")
  end

  # "off", "on" (subgraph mode, no weight), "on (default 0.25)" or "on (weight 1.0)"
  def switch_label(mode, enabled, weight, channel)
    return "off" unless enabled
    return "on" if mode == :subgraph

    "on (#{weight ? "weight #{weight}" : "default #{AppSettings::SEARCH_WEIGHT_DEFAULTS[channel]}"})"
  end

  def mean(values) = values.sum.fdiv(values.size)

  def elapsed_ms
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000
  end
end
