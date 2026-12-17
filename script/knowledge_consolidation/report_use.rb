# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Report's items 6-10 and the pass bars' inputs (R4-0, "What it prints" and "Pass bars"): the review
  # pairs three ways, the lookup across projects, the kinds and the calls of a full first pass. Mixed
  # into Report, whose helpers it uses.
  module ReportUse
    # Item 8's seed themes.
    LOOKUP_THEMES = %w[factory migration authentication backup cache].freeze
    KIND_NAMES = [ *Vocabulary::KINDS, "none" ].freeze
    WAY_COLUMNS = LabelReader::WAYS.flat_map { |way| Pairs::BARS.map { |bar| "#{way}_le_#{format('%.2f', bar)}" } }.freeze

    private

    def outdated(number)
      rows = pair_rows("fact_supersede")
      title(number, "\"Outdated\" rows of the last #{Pairs::WINDOW_DAYS} days under \"share a theme\": own themes; own and inherited; any label")
      @out.puts "  #{pair_counts(rows)}; found by a term #{rows.count { |row| row[:pair].term }}"
      groups = rows.select { |row| row[:measured] }.group_by { |row| [ row[:pair].status, row[:pair].band ] }.sort
      table([ "status", "band", "rows", *Pairs::BARS.map { |bar| "today_le_#{format('%.2f', bar)}" }, *WAY_COLUMNS ], groups.map do |(status, band), list|
        [ status, band, list.size, *Pairs::BARS.map { |bar| list.count { |row| row[bar][:today] } },
          *LabelReader::WAYS.flat_map { |way| Pairs::BARS.map { |bar| list.count { |row| row[bar][way] } } } ]
      end)
      @out.puts "  #{example_text}"
    end

    def pair_rows(kind) = @result.pairs.select { |row| row[:pair].kind == kind }

    def pair_counts(rows)
      "rows #{rows.size}; a fact gone #{rows.count { |row| row[:gone] }}; not in the measured projects " \
        "#{rows.count { |row| !row[:gone] && !row[:measured] }}; both facts answered #{rows.count { |row| row[:measured] && row[:answered] }}"
    end

    def example_row
      id = @options[:example_row]
      id && @result.pairs.find { |row| row[:pair].id == id }
    end

    def example_text
      return "the example: not given (--example-row ID)" unless @options[:example_row]

      row = example_row
      return "the example: not among the rows (or not \"outdated\")" unless row && row[:pair].kind == "fact_supersede"
      return "the example: not measured (a fact gone, or outside the measured projects)" unless row[:measured]

      flags = [ "today", *LabelReader::WAYS ].map { |way| "#{way} #{Pairs::BARS.map { |bar| yes(row[bar][way.to_sym]) }.join('/')}" }
      "the example (#{row[:pair].status}, #{row[:pair].band}), a candidate at #{Pairs::BARS.join('/')}: #{flags.join('; ')}"
    end

    def contradictions(number)
      rows = pair_rows("contradiction")
      title(number, "Contradiction rows of the same #{Pairs::WINDOW_DAYS} days: the pairs that share a theme")
      @out.puts "  #{pair_counts(rows)}"
      groups = rows.select { |row| row[:measured] }.group_by { |row| row[:pair].status }.sort
      table([ "status", "rows", *LabelReader::WAYS.map { |way| "share_#{way}" }, *LabelReader::WAYS.map { |way| "kept_#{way}" } ], groups.map do |status, list|
        [ status, list.size, *%i[share kept].flat_map { |field| LabelReader::WAYS.map { |way| list.count { |row| row[:ways][way][field] } } } ]
      end)
    end

    def lookup(number)
      title(number, "Lookup across projects: the facts (scan facts included) and entities that carry a seed theme, own or inherited")
      rows = LOOKUP_THEMES.flat_map do |theme|
        key = Vocabulary.key(theme)
        found = @runs.filter_map { |run| (counts = carriers(run, key)).sum.positive? ? [ run.label, *counts ] : nil }
        [ [ theme, "all", found.size, found.sum { |row| row[1] }, found.sum { |row| row[2] } ], *found.map { |label, facts, entities| [ theme, label, "-", facts, entities ] } ]
      end
      table(%w[theme project projects facts entities], rows)
    end

    # @return [Array(Integer, Integer)] the run's facts and entities whose labels, own or inherited, hold the key
    def carriers(run, key)
      reader = @result.reader
      facts = run.data.facts.values.select(&:active) + run.data.scan_facts.values
      [ facts.count { |fact| reader.fact_labels(fact.id).any? { |label| label.key == key } },
        run.data.entities.keys.count { |id| reader.inherited(run, id).any? { |label| label.key == key } } ]
    end

    def kinds(number)
      tally = Hash.new(0)
      experience = 0
      @runs.each do |run|
        answers(run, :fact).each do |answer|
          fact = run.data.facts.fetch(answer.id)
          experience += 1 if fact.experience?
          tally[fact.experience? ? "work_log" : (answer.kind || "none")] += 1
        end
      end
      title(number, "Kinds of the facts answered")
      @out.puts "  #{KIND_NAMES.map { |kind| "#{kind} #{tally[kind]}" }.join(', ')} (work_log includes #{experience} experience facts)"
    end

    def calls(number)
      title(number, "Calls of a full first pass: facts and entities #{Config::BATCH_SIZE} a batch, a summary per own label of " \
                    "SUMMARY_MIN_FACTS (#{@config.summary_min_facts}) facts on an entity over OUTLINE_MIN_FACTS (#{@config.outline_min_facts})")
      rows = @runs.map { |run| call_row(run) }
      cloud = rows.select { |row| row[1] == "yes" }
      table(%w[project prod_cloud fact_batches entity_batches summaries total complete], rows + [ call_total("all", rows), call_total("prod_cloud", cloud) ])
      @out.puts "  passes at CALLS_PER_RUN (#{@config.calls_per_run}): all projects #{passes(rows)}; " \
                "the projects allowed to the cloud in production #{passes(cloud)} (a project not complete has more summaries than its answers show)"
    end

    def call_row(run)
      summaries = lists(run).sum { |_id, ids| outline(ids)[:counts].count { |_key, count| count >= @config.summary_min_facts } }
      facts = batches(run.data.fact_count)
      entities = batches(run.data.members.size)
      [ run.label, yes(run.prod_cloud), facts, entities, summaries, facts + entities + summaries, yes(@result.asker.status(run.label) == "complete") ]
    end

    def call_total(label, rows)
      [ label, "-", *(2..5).map { |index| rows.sum { |row| row[index] } }, yes(rows.all? { |row| row.last == "yes" }) ]
    end

    def passes(rows) = (rows.sum { |row| row[5] }.to_f / @config.calls_per_run).ceil
  end
end
