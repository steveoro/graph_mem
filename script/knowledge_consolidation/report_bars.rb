# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The inputs of R4-0's pass bars (plan, "Pass bars"), each with the bar and, where the counts decide
  # it, "passed" or "missed", or "no verdict" when the input is missing (no theme or fact answered, no
  # long list, no approved near pair, no project allowed to the cloud in production): an empty count
  # never reads as passed. The samples' bars are scored by hand in MEASURE_DIR. Mixed into Report.
  module ReportBars
    # A theme on a non-seed label counts towards the fragmentation bar once this many facts share it.
    SHARED_FACTS = 3
    # The plan's bars.
    FRAGMENTATION_PCT = 70
    NEW_PER_TEN_FACTS = 1.0
    # The long lists' bar: on theme rows, sub-rows and aspect rows not over it; a larger aspect row is broken down by theme (Outline).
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

    # @param passed [Boolean, nil] nil when the bar's input is missing
    def verdict(passed)
      return "no verdict" if passed.nil?

      passed ? "passed" : "missed"
    end

    def fragmentation_bar
      themes = @runs.flat_map { |run| answers(run, :fact) }.flat_map { |answer| answer.labels.select(&:theme?) }
      held = themes.count { |label| label.seed? || @labels[label.key]&.facts.to_i >= SHARED_FACTS }
      share = percent(held, themes.size)
      "fragmentation: theme assignments on facts on a seed or on a theme #{SHARED_FACTS}+ facts share #{held} of #{themes.size} " \
        "(#{share}%; bar #{FRAGMENTATION_PCT}%): #{verdict(themes.empty? ? nil : share >= FRAGMENTATION_PCT)}"
    end

    def new_themes_bar
      created = @result.labeller.batches.select { |batch| batch.target == :fact }.sum(&:new_kept)
      facts = @runs.sum { |run| answers(run, :fact).size }
      rate = facts.zero? ? 0 : (10.0 * created / facts).round(2)
      "fragmentation: new themes per 10 facts labelled #{rate} (#{created} new over #{facts} facts; bar #{NEW_PER_TEN_FACTS}): " \
        "#{verdict(facts.zero? ? nil : rate <= NEW_PER_TEN_FACTS)}"
    end

    def long_list_bars
      run = @runs.first
      found = run ? lists(run).first(2) : []
      return [ "long lists: no list over OUTLINE_MIN_FACTS in the first project: no verdict" ] if found.empty?

      found.each_with_index.map do |(_id, ids), index|
        row = outline(ids)
        # Of the answered facts only: an unanswered one is no fact with no label, and with none answered there is no measure.
        none = percent(row.none, row.answered)
        "long lists: L#{index + 1} of #{run.label} (#{row.facts} facts, #{row.answered} answered, #{row.unanswered} unanswered): #{rows_text(row)}, " \
          "no own label #{none}% of the answered (bar #{NO_OWN_PCT}%): #{verdict(row.answered.zero? ? nil : row.judged <= LARGEST_ROW && none <= NO_OWN_PCT)}"
      end
    end

    # @param row [Outline]
    def rows_text(row)
      over = row.over_bar.zero? ? "none over the bar" : "#{row.over_bar} over the bar, broken down by theme"
      "largest aspect row #{row.largest_aspect} (#{over}), largest theme row #{row.largest_theme}, largest sub-row #{row.largest_sub_row || 'none'}; " \
        "largest row judged #{row.judged} (bar #{LARGEST_ROW}, on theme rows, sub-rows and aspect rows not over it)"
    end

    # One line per variant, each way without and with the near bypass (bar: every approved near pair a candidate at 0.20, the
    # example none at 0.45), then the narrowest that passes, in Pairs::VARIANTS' order; no verdict without the example measured or
    # without an approved near pair.
    def pairing_bars
      near = pair_rows("fact_supersede").select { |row| row[:measured] && row[:pair].status == "approved" && row[:pair].band == "near" }
      example = example_row
      example = nil unless example&.dig(:measured) && example[:pair].kind == "fact_supersede"
      given = example && near.any?
      passing = []
      lines = Pairs::VARIANTS.map do |way|
        kept = near.count { |row| row[Pairs::BARS.first][way] }
        dropped = example && !example[Pairs::BARS.last][way]
        passing << way if given && kept == near.size && dropped
        "pairing, #{way}: approved near pairs a candidate at #{Pairs::BARS.first}, #{kept} of #{near.size}; the example a candidate at " \
          "#{Pairs::BARS.last}, #{example ? yes(!dropped) : 'not measured'}: #{verdict(given ? passing.include?(way) : nil)}"
      end
      lines << "pairing: the narrowest way that passes (the variant R4-2 takes; narrowest first: #{Pairs::VARIANTS.join(', ')}): " \
               "#{given ? passing.first || 'none' : 'no verdict'}"
    end

    def calls_bar
      rows = @runs.select(&:prod_cloud).map { |run| call_row(run) }
      return "calls: no measured project is allowed to the cloud in production: no verdict" if rows.empty?

      count = passes(rows)
      "calls: a full first pass of the projects allowed to the cloud in production #{rows.sum { |row| row[5] }} calls, #{count} passes at " \
        "CALLS_PER_RUN (bar #{PASSES}): #{verdict(count <= PASSES)}#{rows.all? { |row| row.last == 'yes' } ? '' : ' (summaries from partial answers)'}"
    end
  end
end
