# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The inputs of R4-0's pass bars (plan, "Pass bars"), each with the bar and, where the counts decide
  # it, "passed" or "missed"; the samples' bars are scored by hand in MEASURE_DIR. Mixed into Report.
  module ReportBars
    # A theme on a non-seed label counts towards the fragmentation bar once this many facts share it.
    SHARED_FACTS = 3
    # The plan's bars.
    FRAGMENTATION_PCT = 70
    NEW_PER_TEN_FACTS = 1.0
    LARGEST_ROW = 40
    NO_OWN_PCT = 10
    PASSES = 10

    private

    def bars(number)
      title(number, "Pass bars: their inputs (the samples are scored by hand, in the files below)")
      @out.puts "  facts: score facts_sample.tsv, #{@samples.fact_candidates.first(Samples::FACTS).size} facts of the two longest lists " \
                "(bar: right labels for 45 of 50, the right kind for 40 of 50)"
      @out.puts "  entities: score entities_sample.tsv, #{@samples.entity_candidates.first(Samples::ENTITIES).size} answered entities of the first project " \
                "(bar: right labels, or rightly none, for 18 of 20)"
      @out.puts "  mappings: score labels_sample.tsv, #{@samples.mapping_candidates.first(Samples::LABELS).size} of " \
                "#{@samples.mapping_candidates.size} themes mapped by embedding (bar: 18 of 20 onto the right label)"
      [ fragmentation_bar, new_themes_bar, *long_list_bars, *pairing_bars, calls_bar ].each { |line| @out.puts "  #{line}" }
    end

    def verdict(passed) = passed ? "passed" : "missed"

    def fragmentation_bar
      themes = @runs.flat_map { |run| answers(run, :fact) }.flat_map { |answer| answer.labels.select(&:theme?) }
      held = themes.count { |label| label.seed? || @labels[label.key]&.facts.to_i >= SHARED_FACTS }
      share = percent(held, themes.size)
      "fragmentation: theme assignments on facts on a seed or on a theme #{SHARED_FACTS}+ facts share #{held} of #{themes.size} " \
        "(#{share}%; bar #{FRAGMENTATION_PCT}%): #{verdict(themes.any? && share >= FRAGMENTATION_PCT)}"
    end

    def new_themes_bar
      created = @result.labeller.batches.select { |batch| batch.target == :fact }.sum(&:new_kept)
      facts = @runs.sum { |run| answers(run, :fact).size }
      rate = facts.zero? ? 0 : (10.0 * created / facts).round(2)
      "fragmentation: new themes per 10 facts labelled #{rate} (#{created} new over #{facts} facts; bar #{NEW_PER_TEN_FACTS}): " \
        "#{verdict(facts.positive? && rate <= NEW_PER_TEN_FACTS)}"
    end

    def long_list_bars
      run = @runs.first
      found = run ? lists(run).first(2) : []
      return [ "long lists: no list over OUTLINE_MIN_FACTS in the first project" ] if found.empty?

      found.each_with_index.map do |(_id, ids), index|
        row = outline(ids)
        none = percent(row[:none], ids.size)
        "long lists: L#{index + 1} of #{run.label} (#{ids.size} facts): largest row #{row[:largest]} (bar #{LARGEST_ROW}), no own label #{none}% " \
          "(bar #{NO_OWN_PCT}%): #{verdict(row[:largest] <= LARGEST_ROW && none <= NO_OWN_PCT)}"
      end
    end

    # One line per way (bar: every approved near pair a candidate at 0.20, the example none at 0.45), then the narrowest that passes.
    def pairing_bars
      near = pair_rows("fact_supersede").select { |row| row[:measured] && row[:pair].status == "approved" && row[:pair].band == "near" }
      example = example_row
      example = nil unless example&.dig(:measured) && example[:pair].kind == "fact_supersede"
      passing = []
      lines = LabelReader::WAYS.map do |way|
        kept = near.count { |row| row[Pairs::BARS.first][way] }
        dropped = example && !example[Pairs::BARS.last][way]
        passing << way if example && kept == near.size && dropped
        "pairing, #{way}: approved near pairs a candidate at #{Pairs::BARS.first}, #{kept} of #{near.size}; the example a candidate at " \
          "#{Pairs::BARS.last}, #{example ? yes(!dropped) : 'not measured'}: #{example ? verdict(passing.include?(way)) : 'no verdict'}"
      end
      lines << "pairing: the narrowest way that passes (the variant R4-2 takes): #{passing.first || 'none'}"
    end

    def calls_bar
      rows = @runs.select(&:prod_cloud).map { |run| call_row(run) }
      count = passes(rows)
      "calls: a full first pass of the projects allowed to the cloud in production #{rows.sum { |row| row[5] }} calls, #{count} passes at " \
        "CALLS_PER_RUN (bar #{PASSES}): #{verdict(count <= PASSES)}#{rows.all? { |row| row.last == 'yes' } ? '' : ' (summaries from partial answers)'}"
    end
  end
end
