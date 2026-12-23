# frozen_string_literal: true

module KnowledgeConsolidation
  # One knowledge consolidation pass (docs/plans/done/knowledge-consolidation-plan.md item 8): the seed, then one
  # project at a time (the projects setting, under the cloud rule), its fact batches, then its entity batches;
  # then, over the same projects, so that the labelling spends the calls first: whether a new theme means a label the
  # vocabulary has (R4-3d, Aliases), one call each; (R4-2, step 3) the "fixed by" links
  # (Resolutions), one judge call per batch of a fix's issues; then (R4-3a, step 4) the summaries of the long lists'
  # labels (Summarizer), one call each; last (R4-1b, step 5, no LLM call) the vocabulary's count, adoptions and folds
  # (TopicLabelCount), unless a stop was requested.
  # One `dream.consolidation` change set for the whole pass, actor `knowledge_consolidation:<report id>`; its
  # counts go to an internal MaintenanceReport (`knowledge_consolidation_run`). Between LLM calls it checks
  # CooperativeStop and reports StepProgress; it stops after CALLS_PER_RUN calls, and after EMPTY_BATCHES batches
  # in a row with no usable answer. No LLM call runs inside a transaction. KnowledgeConsolidationJob runs it.
  #
  #   report = KnowledgeConsolidation::Pass.new.call
  #   report.data["summary"] # => "Consolidation: 412 facts and 37 entities labelled in SynthApp, 9 new themes"
  #   report.data["skipped"] # => ["SynthKit: not labelled (cloud off)"]
  class Pass
    PROGRESS_LABEL = "Topic labels"
    ALIASES_LABEL = "Label aliases"
    LINKS_LABEL = "Fixed-by links"
    SUMMARIES_LABEL = "Topic summaries"
    # Aliases the digest names; it counts the others.
    NAMED_ALIASES = 3

    # @param calls [Integer] the most LLM calls (CALLS_PER_RUN)
    def initialize(calls: CALLS_PER_RUN)
      @limit = calls
      @calls = 0
      @empty = 0
      @counts = Hash.new(0)
      @projects = []
      @skipped = []
      @labelled = []
      @aliases = []
      @stopped = nil
    end

    # @return [MaintenanceReport] the pass's report
    def call
      TopicLabelSeed.ensure!
      @report = MaintenanceReport.create!(report_type: REPORT_TYPE, data: { "started_at" => Time.current.iso8601, "finished_at" => nil })
      actor = "knowledge_consolidation:#{@report.id}"
      Current.set(actor: actor) do
        ChangeSet.record(kind: CHANGE_SET_KIND, actor: actor) do |context|
          KnowledgeConsolidation.project_roots.each do |root|
            break if @stopped

            label_project(root)
          end
          find_aliases
          link_fixes
          summarize
          context.id && ChangeSet.find(context.id).update_columns(summary: summary.truncate(255))
        end
      end
      @growth = TopicLabelCount.call unless CooperativeStop.requested?
      finish
    end

    private

    def label_project(root)
      return @skipped << "#{root.name}: not labelled (cloud off)" unless KnowledgeConsolidation.labelled?(root)

      match = TopicLabelMatch.new(project_id: root.id, cloud_capable: KnowledgeConsolidation.cloud_capable?(root))
      labeller = Labeller.new(root, match)
      writer = Writer.new(project_id: root.id, match: match)
      fact_batches = labeller.fact_batches
      run_batches(labeller, writer, match, fact_batches)
      # Entities after the facts: built now, so their hints read the labels this pass gave.
      entity_batches = labeller.entity_batches
      run_batches(labeller, writer, match, entity_batches)
      asked = (fact_batches + entity_batches).sum { |batch| batch.items.size }
      @counts["pending"] += asked - %w[facts entities stamped].sum { |key| writer.counts[key] }
      record_project(root, writer)
      @labelled << [ root, match ]
    end

    # R4-3d, after every project's labelling: one call per project with new words; the others wait for the next pass.
    def find_aliases
      @labelled.each_with_index do |(root, match), index|
        break if @stopped

        # Read again: an earlier project's answer may have settled a word they share.
        step = Aliases.new(root, match.reload!, actor: Current.actor)
        words = step.pending
        next if words.empty?

        unless stop?
          asked = words.first(Aliases::WORDS_PER_CALL)
          usable_call?(step.ask(asked)) { |text| step.write!(asked, text) }
          StepProgress.report(done: index + 1, total: @labelled.size, label: ALIASES_LABEL)
        end
        @aliases.concat(step.made)
        record(root, "aliases" => step.made.size, "words_pending" => words.size - step.answered)
      end
      # The summaries' groups read the aliases just made.
      @labelled.each { |_root, match| match.reload! } if @aliases.any?
    end

    # Step 3 (R4-2). A project with facts still pending waits for a later pass: an older issue may have no kind yet.
    # Left out when only a local model could judge and its answers aren't wanted (R4-3d).
    def link_fixes
      return @links_off = @labelled.any? if KnowledgeConsolidation.cloud_only? && !Llm::Router.cloud_chain?(:judge)

      pairing = nil
      @labelled.each do |root, match|
        break if @stopped

        step = Resolutions.new(Labeller.new(root, match), pairing: pairing ||= TopicLabels::Pairing.build)
        next if step.waiting?

        fixes = step.fixes
        fixes.each_with_index do |fix, index|
          break if stop?

          check_fix(step, fix)
          StepProgress.report(done: index + 1, total: fixes.size, label: LINKS_LABEL)
        end
        record_links(root, step, fixes.size) if fixes.any?
      end
    end

    # A fix with no issue candidate costs no call. What the judge answered before a stop is written, without the stamp.
    def check_fix(step, fix)
      candidates = step.candidates(fix)
      return unless candidates

      verdicts = candidates.each_slice(FactSupersede::Judge::BATCH_SIZE).flat_map { |batch| judge(step, fix, batch) }
      step.write!(fix, verdicts, complete: verdicts.size == candidates.size)
    end

    # @return [Array<FactSupersede::Judge::Verdict>] [] when the batch wasn't sent
    def judge(step, fix, batch)
      return [] if stop? || !Llm::Router.usable?(:judge, cloud_only: KnowledgeConsolidation.cloud_only?)

      verdicts = step.judge(fix, batch)
      return [].tap { @counts["refused"] += 1 } if verdicts == :refused

      @calls += 1
      verdicts.any?(&:judged) ? @empty = 0 : empty_batch!
      verdicts
    end

    # Step 4 (R4-3a). What the calls left don't reach waits for the next pass.
    def summarize
      @labelled.each do |root, match|
        break if @stopped

        step = Summarizer.new(root, match)
        step.prune!
        groups = step.pending
        written = 0
        groups.each_with_index do |group, index|
          break if stop?

          written += 1 if usable_call?(step.ask(group)) { |text| step.write!(group, text) }
          StepProgress.report(done: index + 1, total: groups.size, label: SUMMARIES_LABEL)
        end
        record(root, "summaries" => written, "summaries_pending" => groups.size - written) if groups.any?
      end
    end

    # Counts one call of a step that writes its answer whole.
    #
    # @param text [String, Symbol] what KnowledgeConsolidation.ask answered
    # @yieldparam text [String] the answer
    # @yieldreturn [Boolean] whether it was usable, and written
    # @return [Boolean]
    def usable_call?(text)
      return false.tap { @counts["refused"] += 1 } if REFUSALS.include?(text)

      @calls += 1
      return false.tap { empty_batch! } unless text != :failed && yield(text)

      @empty = 0
      true
    end

    def run_batches(labeller, writer, match, batches)
      total = batches.sum { |batch| batch.items.size }
      done = 0
      batches.each do |batch|
        break if stop?

        run_batch(labeller, writer, match, batch)
        done += batch.items.size
        StepProgress.report(done: done, total: total, label: PROGRESS_LABEL)
      end
    end

    def run_batch(labeller, writer, match, batch)
      text = labeller.ask(batch)
      return split_batch(labeller, writer, match, batch) if text == ANONYMIZER_REFUSED
      return @counts["refused"] += 1 if text == :refused

      @calls += 1
      answer = text == :failed ? nil : Answer.parse(text, batch.ids, facts: batch.facts)
      return unanswered(writer, batch, text) unless answer&.usable?

      @empty = 0
      answer.resolve!(name_keys: labeller.name_keys, match: match) if batch.facts
      answer.counts.each { |key, value| @counts["answer_#{key}"] += value }
      writer.write!(batch, answer)
      match.reload!
    end

    # R4-3d: one item whose text the anonymizer refuses must not hold up its batch, and then its project's links. The
    # batch is halved until that item is alone, and it gets an attempt. A refused prompt sent nothing: only a half that
    # goes out is a call. A prompt refused without any item too is no item's fault: nothing is recorded. Asked for each
    # part, since an answer in between may have added a label to the prompts.
    def split_batch(labeller, writer, match, batch)
      return @counts["refused"] += 1 if labeller.refused_without_items?(batch)

      if batch.items.one?
        @counts["refused"] += 1
        return writer.attempt!(batch)
      end
      batch.halves.each { |half| run_batch(labeller, writer, match, half) unless stop? }
    end

    # A call no provider answered writes nothing (the LLM is down); an answer with nothing usable is an attempt.
    def unanswered(writer, batch, text)
      empty_batch!
      writer.attempt!(batch) unless text == :failed
    end

    def empty_batch!
      @empty += 1
      @counts["failed_batches"] += 1
      # Set here too: after the pass's last batch nothing asks stop? again.
      @stopped ||= "LLM unavailable" if @empty >= EMPTY_BATCHES
    end

    def stop?
      @stopped ||= if CooperativeStop.requested? then "stop requested"
      elsif @calls >= @limit then "call cap"
      elsif @empty >= EMPTY_BATCHES then "LLM unavailable"
      end
    end

    def record_project(root, writer)
      @projects << { "id" => root.id, "name" => root.name, **writer.counts.to_h }
      %w[facts entities new_labels].each { |key| @counts[key] += writer.counts[key] }
    end

    def record_links(root, step, fixes)
      record(root, { "links" => 0, "fixes_linked" => 0 }.merge(step.counts.slice("links", "fixes_linked"),
                                                               "fixes_unchecked" => fixes - step.counts["fixes_checked"]))
    end

    # A later step's counts, in the project's row and the pass's.
    def record(root, counts)
      @projects.find { |project| project["id"] == root.id }.merge!(counts)
      counts.each { |key, value| @counts[key] += value }
    end

    def summary
      names = @projects.map { |project| project["name"] }
      text = "Consolidation: #{@counts['facts']} facts and #{@counts['entities']} entities labelled"
      text += " in #{names.to_sentence}" if names.any?
      text += ", #{@counts['new_labels']} new themes" if @counts["new_labels"].positive?
      text += ", #{@counts['fixes_linked']} #{'fix'.pluralize(@counts['fixes_linked'])} linked" if @counts["fixes_linked"].positive?
      text += ", #{@counts['summaries']} #{'summary'.pluralize(@counts['summaries'])}" if @counts["summaries"].positive?
      text
    end

    def finish
      data = @report.data.merge("finished_at" => Time.current.iso8601, "calls" => @calls, "stopped" => @stopped, "summary" => summary,
                                "projects" => @projects, "skipped" => @skipped, "counts" => @counts.to_h, "growth" => @growth,
                                "digest" => digest)
      @report.update!(data: data)
      @report
    end

    # The line the report shows: what the pass did, what it couldn't (item 8).
    def digest
      parts = [ summary ]
      parts << "LLM unavailable, #{@counts['pending']} pending" if @stopped == "LLM unavailable"
      parts << aliases_line if @aliases.any?
      parts << "#{@counts['words_pending']} new #{'word'.pluralize(@counts['words_pending'])} still to ask about" if @counts["words_pending"].positive?
      parts << "fixes not linked (the judge chain names no cloud provider)" if @links_off
      parts << "#{@counts['fixes_unchecked']} #{'fix'.pluralize(@counts['fixes_unchecked'])} still to check" if @counts["fixes_unchecked"].positive?
      parts << "#{@counts['summaries_pending']} #{'summary'.pluralize(@counts['summaries_pending'])} still to write" if @counts["summaries_pending"].positive?
      parts << growth_line if @growth && (@growth["adopted"].any? || @growth["folded"].any?)
      parts.concat(@skipped)
      parts.join("; ")
    end

    # Not in the summary, which is the change set's: its Undo leaves the aliases, and Restore takes one back.
    def aliases_line
      named = @aliases.first(NAMED_ALIASES).join(", ")
      named += " and #{@aliases.size - NAMED_ALIASES} more" if @aliases.size > NAMED_ALIASES
      "#{@aliases.size} #{'alias'.pluralize(@aliases.size)} found (#{named})"
    end

    def growth_line
      "themes adopted: #{@growth['adopted'].size}, folded: #{@growth['folded'].size}"
    end
  end
end
