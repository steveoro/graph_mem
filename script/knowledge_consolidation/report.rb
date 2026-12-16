# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Prints the plan's items 1-11 (R4-0, "What it prints") as counts only: no fact text, no label, no
  # entity or project name. Projects are "own" (this repository's) and "project 1..n".
  #
  #   Report.new(result: result, config: config, options: options, embedder: embedder, labels: labels, out: $stdout).print
  class Report
    BATCH_TYPES = %i[path reask kind place].freeze
    KIND_NAMES = [ *Vocabulary::KINDS, "none" ].freeze

    # @param result [Runner::Result]
    # @param config [Config]
    # @param options [Hash]
    # @param embedder [Embedder]
    # @param labels [Labels]
    # @param out [IO]
    def initialize(result:, config:, options:, embedder:, labels:, out:)
      @result = result
      @runs = result.runs
      @config = config
      @options = options
      @embedder = embedder
      @labels = labels
      @out = out
    end

    # @return [void]
    def print
      header
      %i[level0 lists root_facts reuse vocabulary names reparenting kinds outdated contradictions calls].each_with_index do |item, index|
        @out.puts
        send(item, index + 1)
      end
    end

    # @param values [Array<Numeric>]
    # @return [Numeric, nil]
    def self.median(values) = percentile(values, 50)

    # @param values [Array<Numeric>]
    # @param share [Numeric] 0-100
    # @return [Numeric, nil] nearest rank
    def self.percentile(values, share)
      return nil if values.empty?

      sorted = values.sort
      sorted[[ ((share / 100.0) * sorted.size).ceil - 1, 0 ].max]
    end

    private

    def header
      asker = @result.asker
      @out.puts "R4-0 knowledge consolidation measuring run: a dry run, nothing written, counts only"
      @out.puts "settings: #{@config.to_h.map { |name, value| name == 'LABEL_FRAME' ? "#{name}=#{value == Config::DEFAULTS[name] ? 'default' : 'custom'}" : "#{name}=#{value}" }.join(' ')}"
      @out.puts "llm (judge chain, cloud entry: #{@options[:cloud_chain] ? 'yes' : 'no'}): " \
                "#{@options[:dry_llm] ? 'dry run, nothing sent' : "sent #{asker.calls} of at most #{@options[:max_calls]}"}; " \
                "stopped: #{asker.stop_reason || 'no'}; errors: #{asker.errors.empty? ? 'none' : asker.errors.map { |name, count| "#{name} #{count}" }.join(', ')}"
      @out.puts "embeddings: #{@embedder.enabled? || @embedder.requests.positive? ? 'on' : 'off'}; requests #{@embedder.requests}, " \
                "from cache #{@embedder.cached}, without a vector #{@embedder.missing}"
      @out.puts "projects: #{@runs.size} (#{@result.own ? 'own first' : 'own Project not found: none is labelled own'})"
    end

    def level0(number)
      title(number, "Level 0 and placement batches per project")
      rows = @runs.flat_map do |run|
        BATCH_TYPES.filter_map do |type|
          stats = @result.asker.stats[[ run.label, type ]]
          next if stats.batches.zero? && type != :path

          [ run.label, type, run.over.size, run.over.sum { |_entity, ids| ids.size }, *stats.to_a ]
        end
      end
      table(%w[project batch nodes_over_bar facts_over_bar batches sent cached failed not_asked answered est_in_tokens est_out_tokens], rows)
    end

    def lists(number)
      run = @runs.first
      title(number, "The two longest lists (#{run&.label || 'none'})")
      rows = Array(run&.over&.first(2)).each_with_index.map { |(entity, ids), index| list_row(run, entity, ids, index + 1) }
      table([ "list", "facts", *(1..@config.max_topic_depth).map { |level| "topics_l#{level}" }, "depth", "leaves", "leaf_min", "leaf_median",
              "leaf_max", "in_place", "in_place_pct", "to_knowledge_child", "over_bar_at_limit", "over_bar_other" ], rows)
    end

    def list_row(run, entity, ids, index)
      tree = run.tree
      node = tree.node_for(entity)
      topics = tree.topics_under(node)
      sizes = topics.select { |topic| topic.children.empty? }.map { |topic| tree.active_count(topic) }
      in_place = ids.count { |id| tree.holder_of(id).equal?(node) }
      knowledge = ids.count { |id| (holder = tree.holder_of(id)) && !holder.topic? && !holder.equal?(node) }
      other = (tree.over_bar[:no_progress] + tree.over_bar[:not_asked]).count { |topic| topic.top.equal?(node) }
      [ "list #{index}", ids.size, *(1..@config.max_topic_depth).map { |level| topics.count { |topic| topic.level == level } },
        topics.map(&:level).max.to_i, sizes.size, sizes.min.to_i, self.class.median(sizes).to_i, sizes.max.to_i, in_place,
        percent(in_place, ids.size), knowledge, tree.over_bar[:depth_limit].count { |topic| topic.top.equal?(node) }, other ]
    end

    def root_facts(number)
      title(number, "Root facts: where they go")
      rows = @runs.map do |run|
        ids = run.data.own_facts.fetch(run.data.root.id, [])
        moves = ids.map { |id| run.tree.first_moves.fetch(id, :stays) }.tally
        [ run.label, ids.size, ids.size > @config.split_bar ? "yes" : "no", moves.fetch(:new, 0), moves.fetch(:name, 0) + moves.fetch(:knowledge, 0),
          moves.fetch(:knowledge, 0), moves.fetch(:embedding, 0), moves.fetch(:stays, 0) ]
      end
      table(%w[project root_facts over_bar new_topic name_match of_which_knowledge_child embedding_match in_place], rows)
    end

    def reuse(number)
      title(number, "Label reuse within a node (label groups after the first, against the Topics planned so far)")
      rows = @runs.map do |run|
        sums = run.tree.reuse.values.each_with_object(Hash.new(0)) { |counts, all| counts.each { |key, value| all[key] += value } }
        [ run.label, sums[:groups], sums[:name], *TopicTree::REUSE_DISTANCES.map { |distance| sums[distance] }, sums[:no_vector] ]
      end
      table(%w[project groups by_name embedding_le_0.10 embedding_le_0.15 embedding_le_0.20 no_vector], rows)
    end

    def vocabulary(number)
      title(number, "The vocabulary (unique labels per level group)")
      rows = %i[area subtopic].map do |group|
        entries = @labels.entries.select { |entry| entry.group == group }
        by_distance = Vocabulary::MAPPING_DISTANCES.flat_map do |distance|
          own = entries.reject { |entry| entry.mapping.how == :key }
          [ own.count { |entry| entry.mapping.maps_at?(distance, nil) }, own.count { |entry| entry.mapping.maps_at?(distance, @config.variant_margin) } ]
        end
        [ group, entries.size, entries.count { |entry| entry.mapping.how == :key }, *by_distance,
          entries.count { |entry| entry.mapping.how == :own }, entries.count { |entry| entry.mapping.how == :own && entry.mapping.distance.nil? },
          @labels.unused_seeds(group).size ]
      end
      table([ "group", "labels", "seed_by_key", *Vocabulary::MAPPING_DISTANCES.flat_map { |d| [ "emb_le_#{format('%.2f', d)}", "emb_le_#{format('%.2f', d)}_margin" ] },
              "own", "own_no_vector", "seeds_unused" ], rows)
      bars = Labels::BARS.map { |bar| "#{bar} (#{@labels.bar(bar).join('/')}) #{@labels.adopted(bar).size}" }
      @out.puts "  learned labels the bars would adopt (uses/holders/projects): #{bars.join('; ')}"
      @out.puts "  learned labels that would become variants of one adopted at the start values: #{@labels.learned.count(&:variant_of)}"
      @out.puts "  mapping used for the tree: LABEL_SHARE_DISTANCE with VARIANT_MARGIN; the labels are in the files below"
    end

    def names(number)
      lengths = @runs.flat_map do |run|
        run.tree.topics.map { |topic| topic.name.length } +
          run.placement.new_topics.keys.map { |label| "#{run.data.root.name}#{Vocabulary::PATH_SEPARATOR}#{label}".length }
      end
      title(number, "Topic names")
      @out.puts "  topics #{lengths.size}; length median #{self.class.median(lengths).to_i}, p95 #{self.class.percentile(lengths, 95).to_i}, " \
                "max #{lengths.max.to_i}; over MAX_TOPIC_NAME (#{@config.max_topic_name}) #{lengths.count { |length| length > @config.max_topic_name }}"
    end

    def reparenting(number)
      title(number, "Re-parenting the root's direct children")
      rows = @runs.map do |run|
        counts = Hash.new(0).merge(run.placement.counts)
        [ run.label, counts[:children], *Placement::EXCLUSIONS.map { |reason| counts[reason] }, counts[:eligible], counts[:answered],
          counts[:to_existing], counts[:to_new], counts[:no_path], counts[:alone], counts[:not_answered], counts[:new_root_topics],
          counts[:entity_only_topics], counts[:moved_along], counts[:depth_before], counts[:depth_after] ]
      end
      table(%w[project children excl_scan excl_dependency excl_project excl_conventions eligible answered to_existing_topic to_new_topic
               stay_no_path stay_alone not_answered new_root_topics entity_only_topics moved_along depth_before depth_after], rows)
    end

    def kinds(number)
      tally = Hash.new(0)
      experience = 0
      @runs.each do |run|
        run.answers.each do |id, entry|
          fact = run.data.facts[id]
          next unless fact&.active

          experience += 1 if fact.experience?
          tally[fact.experience? ? "work_log" : (entry[:kind] || "none")] += 1
        end
      end
      title(number, "Kinds of the facts answered")
      @out.puts "  #{KIND_NAMES.map { |kind| "#{kind} #{tally[kind]}" }.join(', ')} (work_log includes #{experience} experience facts)"
    end

    def outdated(number)
      rows = @result.pairs.select { |row| row[:pair].kind == "fact_supersede" }
      title(number, "\"Outdated\" rows of the last #{Pairs::WINDOW_DAYS} days, re-run with the leaf scope")
      @out.puts "  rows #{rows.size}; a fact gone #{rows.count { |row| row[:missing] }}; found by a term #{rows.count { |row| row[:pair].term }}"
      groups = rows.reject { |row| row[:missing] }.group_by { |row| [ row[:pair].status, row[:pair].band ] }.sort
      table(%w[status band rows today_le_0.20 today_le_0.45 leaf_le_0.20 leaf_le_0.45], groups.map do |(status, band), list|
        [ status, band, list.size, *Pairs::BARS.map { |bar| list.count { |row| row[bar][:today] } }, *Pairs::BARS.map { |bar| list.count { |row| row[bar][:leaf] } } ]
      end)
    end

    def contradictions(number)
      rows = @result.pairs.select { |row| row[:pair].kind == "contradiction" }
      present = rows.reject { |row| row[:missing] }
      title(number, "Contradiction rows of the last #{Pairs::WINDOW_DAYS} days")
      @out.puts "  rows #{rows.size}; a fact gone #{rows.size - present.size}; two holders today (the leaf scope drops them) " \
                "#{present.count { |row| !row[:same_holder_today] }}; one holder today, two leaves after the dry run " \
                "#{present.count { |row| row[:same_holder_today] && !row[:in_leaf] }}; kept #{present.count { |row| row[:in_leaf] }}"
    end

    def calls(number)
      title(number, "Calls of a full first pass")
      rows = @runs.map { |run| call_row(run) }
      totals = rows.transpose.drop(1).map { |column| column.all?(Integer) ? column.sum : "-" }
      table(%w[project path_batches kind_batches topics_asked_again their_batches placement_batches level2_topics total complete],
            rows + [ [ "all", *totals.first(7), rows.all? { |row| row.last == "yes" } ? "yes" : "no" ] ])
      total = rows.sum { |row| row[7] }
      passes = (total.to_f / @config.calls_per_run).ceil
      moved = @runs.sum { |run| run.placement.counts.fetch(:moved, 0) }
      @out.puts "  passes at CALLS_PER_RUN (#{@config.calls_per_run}): #{passes} (fits in 10: #{passes <= 10 ? 'yes' : 'no'}); " \
                "entity moves #{moved}, passes at REPARENT_PER_RUN (#{@config.reparent_per_run}): #{(moved.to_f / @config.reparent_per_run).ceil}"
    end

    def call_row(run)
      tree = run.tree
      asked_again = tree.reasked + tree.over_bar[:not_asked]
      path = run.over.sum { |_entity, ids| batches(ids.size) }
      kind = batches(run.data.facts_under_bar(@config.split_bar).size)
      again = asked_again.sum { |topic| batches(tree.active_count(topic)) }
      place = batches(run.placement.counts.fetch(:eligible, 0))
      level2 = tree.topics.size + run.placement.counts.fetch(:new_root_topics, 0)
      complete = BATCH_TYPES.none? { |type| (stats = @result.asker.stats[[ run.label, type ]]).not_asked.positive? || stats.failed.positive? }
      [ run.label, path, kind, asked_again.size, again, place, level2, path + kind + again + place + level2, complete ? "yes" : "no" ]
    end

    def batches(count) = (count.to_f / Config::BATCH_SIZE).ceil

    def percent(part, whole) = whole.zero? ? 0 : (100.0 * part / whole).round(1)

    def title(number, text) = @out.puts("#{number}. #{text}")

    def table(headers, rows)
      cells = [ headers, *rows ].map { |row| row.map(&:to_s) }
      widths = headers.each_index.map { |index| cells.map { |row| row[index].to_s.length }.max }
      cells.each { |row| @out.puts("  #{row.each_with_index.map { |cell, index| cell.ljust(widths[index]) }.join('  ').rstrip}") }
      @out.puts "  (none)" if rows.empty?
    end
  end
end
