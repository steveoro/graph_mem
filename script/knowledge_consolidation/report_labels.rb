# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Report's items 1-5 (R4-0, "What it prints"): per project, the labels per fact and entity,
  # fragmentation, inheritance and the long lists. Mixed into Report, whose helpers it uses.
  module ReportLabels
    private

    def projects(number)
      title(number, "Per project: what to label, the batches, the answers")
      table(%w[project prod_cloud copy_cloud facts measure_only entities fact_batches entity_batches sent cached not_asked
               facts_answered entities_answered est_in_tokens est_out_tokens status], @runs.map { |run| project_row(run) })
      @out.puts "  failures by class, and usable answers by the provider that gave them (cloud: the chain's cloud entry; local: the local model):"
      rows = @runs.map do |run|
        list = [ stats(run, :facts), stats(run, :entities) ]
        [ run.label, list.sum(&:failed), *Asker::FAILURES.map { |name| list.sum(&name) }, *Asker::PROVIDERS.map { |name| list.sum(&name) } ]
      end
      table([ "project", "failed", *Asker::FAILURES.map(&:to_s), *Asker::PROVIDERS.map { |name| "by_#{name}" } ], rows)
      @out.puts "  #{probe_text}"
    end

    def project_row(run)
      facts = stats(run, :facts)
      entities = stats(run, :entities)
      both = [ facts, entities ]
      [ run.label, yes(run.prod_cloud), yes(run.copy_cloud), run.data.fact_count, run.data.facts.size - run.data.fact_count,
        run.data.members.size, facts.batches, entities.batches, both.sum(&:sent), both.sum(&:cached), both.sum(&:not_asked),
        answers(run, :fact).size, answers(run, :entity).size, both.sum(&:est_in_tokens), both.sum(&:est_out_tokens), @result.asker.status(run.label) ]
    end

    def probe_text
      run = @runs.find(&:probe)
      unless run
        reason = if !@options[:cloud_chain] then "the judge chain has no cloud entry: every batch above is the local model's"
        elsif Array(@options[:production_cloud_off]).empty? then "no --production-cloud-off given"
        else "no project given to --production-cloud-off was measured"
        end
        return "local probe: not run (#{reason})"
      end

      probe = stats(run, :probe)
      "local probe on #{run.label} (production keeps it off the cloud; the cloud refused for these calls): batches #{probe.batches}, " \
        "sent #{probe.sent}, cached #{probe.cached}, usable answers #{probe.answered} (by_local #{probe.local}, by_cloud #{probe.cloud}); " \
        "failed #{probe.failed}: #{Asker::FAILURES.map { |name| "#{name} #{probe[name]}" }.join(', ')}"
    end

    def per_fact(number)
      title(number, "Own labels per fact and per entity (% of those answered)")
      rows = @runs.flat_map { |run| [ share_row(run.label, "facts", answers(run, :fact)), share_row(run.label, "entities", answers(run, :entity)) ] }
      rows += [ share_row("all", "facts", @runs.flat_map { |run| answers(run, :fact) }),
                share_row("all", "entities", @runs.flat_map { |run| answers(run, :entity) }) ]
      table(%w[project target answered none one two three_plus with_aspect with_theme two_themes aspect_and_theme], rows)
    end

    def share_row(project, target, list)
      themes = list.map { |answer| answer.labels.count(&:theme?) }
      aspects = list.map { |answer| answer.labels.count { |label| !label.theme? } }
      sizes = list.map { |answer| answer.labels.size }
      [ project, target, list.size, *[ 0, 1, 2 ].map { |size| percent(sizes.count(size), list.size) }, percent(sizes.count { |size| size >= 3 }, list.size),
        percent(aspects.count(&:positive?), list.size), percent(themes.count(&:positive?), list.size), percent(themes.count { |count| count >= 2 }, list.size),
        percent(aspects.zip(themes).count { |aspect, theme| aspect.positive? && theme.positive? }, list.size) ]
    end

    def fragmentation(number)
      title(number, "Fragmentation: the themes answered, by how each maps onto the vocabulary")
      pairs = @runs.flat_map { |run| [ [ run, :fact ], [ run, :entity ] ] }
      table(%w[project target themes distinct seed_key aspect_key learned_key embedding new single_use name_rule capped new_kept new_dropped
               new_mean_per_batch new_max_per_batch aspects_outside], pairs.map { |run, target| fragmentation_row(run, target) })
      @out.puts "  the themes no key matched, onto a seed theme by embedding at each distance, without and with VARIANT_MARGIN (#{@config.variant_margin}):"
      columns = Vocabulary::MAPPING_DISTANCES.flat_map { |distance| [ "emb_le_#{format('%.2f', distance)}", "emb_le_#{format('%.2f', distance)}_margin" ] }
      table([ "project", "target", "no_key", *columns, "no_vector" ], pairs.map { |run, target| embedding_row(run, target) })
      bars = Labels::BARS.map { |bar| "#{bar} (#{@labels.bar(bar).join('/')}) #{@labels.adopted(bar).size}" }
      @out.puts "  learned themes the bars would adopt (uses/holders/projects): #{bars.join('; ')}"
      @out.puts "  learned themes that would become variants of one adopted at the start values: #{@labels.learned.count(&:variant_of)}"
    end

    def fragmentation_row(run, target)
      list = answers(run, target)
      mappings = list.flat_map(&:mappings)
      hows = mappings.map(&:how).tally
      uses = list.flat_map { |answer| answer.labels.select(&:theme?).map(&:key) }.tally
      batches = @result.labeller.batches.select { |batch| batch.project == run.label && batch.target == target }
      [ run.label, target == :fact ? "facts" : "entities", mappings.size, mappings.map { |mapping| mapping.target&.key || mapping.key }.uniq.size,
        *Vocabulary::HOWS.map { |how| hows.fetch(how, 0) }, uses.count { |_key, count| count == 1 }, list.sum(&:name_rule), list.sum(&:capped),
        batches.sum(&:new_kept), batches.sum(&:new_dropped), batches.empty? ? 0.0 : (batches.sum(&:new_kept).to_f / batches.size).round(2),
        batches.map(&:new_kept).max.to_i, list.sum(&:outside) ]
    end

    def embedding_row(run, target)
      loose = answers(run, target).flat_map(&:mappings).reject(&:by_key?)
      counts = Vocabulary::MAPPING_DISTANCES.flat_map do |distance|
        [ loose.count { |mapping| mapping.maps_at?(distance, nil) }, loose.count { |mapping| mapping.maps_at?(distance, @config.variant_margin) } ]
      end
      [ run.label, target == :fact ? "facts" : "entities", loose.size, *counts, loose.count { |mapping| mapping.distance.nil? } ]
    end

    def inheritance(number)
      title(number, "Inheritance down active part_of, below the root")
      table(%w[project entities own_label any_label root_children root_children_labelled facts_answered theme_by_inheritance_only scan_facts
               scan_facts_with_theme entity_labels repeat_hinted], @runs.map { |run| inheritance_row(run) })
    end

    def inheritance_row(run)
      reader = @result.reader
      members = run.data.members
      children = members.select { |entity| run.data.parent_of[entity.id] == run.data.root.id }
      own = ->(id) { @result.labeller.labels_of(:entity, id).any? }
      chain_theme = ->(entity_id) { reader.inherited(run, entity_id).any?(&:theme?) }
      facts = answers(run, :fact)
      entities = answers(run, :entity)
      [ run.label, members.size, members.count { |entity| own.call(entity.id) }, members.count { |entity| reader.inherited(run, entity.id).any? },
        children.size, children.count { |entity| own.call(entity.id) }, facts.size,
        facts.count { |answer| answer.labels.none?(&:theme?) && chain_theme.call(run.data.facts.fetch(answer.id).entity_id) },
        run.data.scan_facts.size, run.data.scan_facts.values.count { |fact| chain_theme.call(fact.entity_id) },
        entities.sum { |answer| answer.labels.size }, entities.sum { |answer| answer.labels.count { |label| answer.hinted.include?(label.key) } } ]
    end

    def long_lists(number)
      title(number, "Long lists: entities over OUTLINE_MIN_FACTS (#{@config.outline_min_facts}) facts, their outline by own labels")
      table(%w[project list facts labels rows largest_row no_own_label no_own_pct load_median_pct load_max_pct],
            @runs.flat_map { |run| lists(run).each_with_index.map { |(_id, ids), index| list_row(run, ids, index + 1) } })
    end

    # @return [Array<Array(Integer, Array<Integer>)>] the entities over OUTLINE_MIN_FACTS active facts, biggest first
    def lists(run)
      run.data.own_facts.select { |_id, ids| ids.size > @config.outline_min_facts }.sort_by { |id, ids| [ -ids.size, id ] }
    end

    def list_row(run, ids, index)
      row = outline(ids)
      loads = row[:counts].keys.map { |key| percent(ids.count { |id| @result.reader.fact_labels(id).any? { |label| label.key == key } }, ids.size) }
      [ run.label, "L#{index}", ids.size, row[:counts].size, [ row[:counts].size, @config.outline_rows ].min, row[:largest], row[:none],
        percent(row[:none], ids.size), Report.median(loads), loads.max ]
    end

    # @return [Hash] `counts` (own label key → facts), `largest` (the largest row's facts), `none` (facts with no own label)
    def outline(ids)
      own = ids.map { |id| @result.labeller.labels_of(:fact, id) }
      counts = own.flat_map { |labels| labels.map(&:key) }.tally
      { counts: counts, largest: counts.values.max.to_i, none: own.count(&:empty?) }
    end
  end
end
