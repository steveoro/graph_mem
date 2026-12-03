# frozen_string_literal: true

# The before/after gate of docs/plans/mariadb-vector-search-plan.md, Step 6 ("The gate"): recall@10, MRR and
# the latency of one search, in summary and subgraph mode, with the FULLTEXT switch off and on, on the fixed
# synthetic query set of spec/fixtures/search/eval_query_set.yml. PR H measures its entity channel with it;
# PR I reuses it for the observation channel (one more `fulltext:` switch to flip, more fixture rows).
#
# Lexical channels only: the specs have no embedding service, so the vector channels add nothing here.
#
#   SearchEval.seed!                                  # committed rows (InnoDB FULLTEXT sees no others)
#   SearchEval.measure(mode: :subgraph, fulltext: true)
#   # => { recall: 0.83, mrr: 0.71, kinds: { "helps" => [recall, mrr], ... }, ranks: { "ord serv" => 1, ... },
#   #      median_ms: 4.2, p95_ms: 6.0 }
#   puts SearchEval.report                            # the markdown tables for the PR body
#   SearchEval.cleanup!
module SearchEval
  FIXTURE = Rails.root.join("spec/fixtures/search/eval_query_set.yml")
  K = 10
  # Ranks fetched per search: a relevant entity below them counts 0 in MRR.
  DEPTH = 50
  # The report's runs: mode, switch, FULLTEXT weight (nil: the default, AppSettings::SEARCH_WEIGHT_DEFAULTS'
  # 0.25). The weight only applies to summary mode (subgraph mode doesn't fuse with RRF), so the others (1.0,
  # what the default was measured against, and 0.5) are measured there only.
  RUNS = [ [ :summary, false, nil ], [ :summary, true, nil ], [ :summary, true, 1.0 ], [ :summary, true, 0.5 ],
           [ :subgraph, false, nil ], [ :subgraph, true, nil ] ].freeze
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
  # @return [Array<Hash>] `{ name:, type:, aliases: }`
  def entity_specs
    @entity_specs ||= begin
      curated = set.fetch("entities").map { |entry| { name: entry["name"], type: entry["type"], aliases: entry["aliases"] } }
      fillers = set.fetch("fillers")
      random = Random.new(fillers["seed"])
      (curated + filler_specs(fillers, curated, random)).shuffle(random: random)
    end
  end

  def filler_specs(fillers, curated, random)
    words = fillers["words"]
    taken = curated.map { |entry| entry[:name].downcase.split(/[^[:alnum:]]+/).to_set }
    pairs = words.combination(2).reject { |pair| taken.any? { |name_words| pair.all? { |word| name_words.include?(word) } } }
    Array.new(fillers["count"]) do |index|
      first, second = pairs[random.rand(pairs.size)].shuffle(random: random)
      aliases = ("#{words.sample(random: random)} #{words.sample(random: random)}" if (index % fillers["alias_every"]).zero?)
      { name: "Synth #{first.capitalize} #{second.capitalize} #{format('%03d', index)}", type: fillers["types"].sample(random: random), aliases: aliases }
    end
  end
  private_class_method :filler_specs

  # Creates the set, committed, with no embedding. Call cleanup! afterwards.
  #
  # @return [Integer] entities created
  def seed!
    EmbeddingService.suppress_inline_embeddings do
      entity_specs.each { |spec| MemoryEntity.create!(name: spec[:name], entity_type: spec[:type], aliases: spec[:aliases]) }
    end
    entity_specs.size
  end

  # Removes the set and the audit rows its creates left.
  def cleanup!
    ids = MemoryEntity.where(name: entity_specs.map { |spec| spec[:name] }).pluck(:id)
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

  # Ranks every query, then times every query `passes` times, with the switch and weight set as given.
  #
  # @param mode [Symbol] :summary or :subgraph
  # @param fulltext [Boolean] search_fulltext_enabled during the run (removed afterwards)
  # @param weight [Float, nil] search_weight_fulltext during the run (nil: the default; removed afterwards)
  # @return [Hash] `recall`, `mrr` (means over the queries), `kinds` (`kind => [recall, mrr]`), `ranks`
  #   (`query => rank of the first relevant entity`, nil when not in DEPTH), `median_ms`, `p95_ms`
  def measure(mode:, fulltext:, weight: nil, passes: 5)
    AppSettings.search_fulltext_enabled = fulltext
    AppSettings.search_weight_fulltext = weight if weight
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
    AppSettings.where(var: %w[search_fulltext_enabled search_weight_fulltext]).delete_all
  end

  # @return [String] the summary table and the per-query ranks, markdown
  def report
    results = RUNS.to_h { |mode, fulltext, weight| [ [ mode, fulltext, weight ], measure(mode: mode, fulltext: fulltext, weight: weight) ] }
    kinds = %w[helps cant_help neutral]
    lines = [ "Synthetic set: #{entity_specs.size} entities, #{queries.size} queries (#{kinds.map { |kind| "#{queries.count { |q| q.kind == kind }} #{kind}" }.join(', ')}); " \
              "lexical channels only (no embedding service).", "",
              "| Mode | FULLTEXT | recall@10 | MRR | #{kinds.map { |kind| "#{kind} R@10 / MRR" }.join(' | ')} | median ms | p95 ms |",
              "|---|---|---|---|#{'---|' * kinds.size}---|---|" ]
    results.each do |(mode, fulltext, weight), result|
      lines << "| #{mode} | #{switch_label(mode, fulltext, weight)} | #{format('%.3f', result[:recall])} | #{format('%.3f', result[:mrr])} | " \
               "#{kinds.map { |kind| result[:kinds].fetch(kind, [ 0, 0 ]).map { |value| format('%.3f', value) }.join(' / ') }.join(' | ')} | " \
               "#{format('%.1f', result[:median_ms])} | #{format('%.1f', result[:p95_ms])} |"
    end
    lines += [ "", "Rank of the first relevant entity (- : not in the first #{DEPTH}):", "",
               "| Query | Kind | Summary off | Summary on (default) | Summary on (1.0) | Subgraph off | Subgraph on |", "|---|---|---|---|---|---|---|" ]
    columns = [ [ :summary, false, nil ], [ :summary, true, nil ], [ :summary, true, 1.0 ], [ :subgraph, false, nil ], [ :subgraph, true, nil ] ]
    queries.each do |query|
      ranks = columns.map { |key| results[key][:ranks][query.query] || "-" }
      lines << "| `#{query.query}` (#{query.note}) | #{query.kind} | #{ranks.join(' | ')} |"
    end
    lines.join("\n")
  end

  # "off", "on" (subgraph mode, no weight), "on (default 0.25)" or "on (weight 1.0)"
  def switch_label(mode, fulltext, weight)
    return "off" unless fulltext
    return "on" if mode == :subgraph

    "on (#{weight ? "weight #{weight}" : "default #{AppSettings::SEARCH_WEIGHT_DEFAULTS['fulltext']}"})"
  end

  def mean(values) = values.sum.fdiv(values.size)

  def elapsed_ms
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000
  end
end
