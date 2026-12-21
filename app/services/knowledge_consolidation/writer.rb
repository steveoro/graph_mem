# frozen_string_literal: true

module KnowledgeConsolidation
  # Writes one batch's answer (docs/plans/knowledge-consolidation-plan.md items 1-3 and 8): in one short
  # transaction, inside the pass's open change set. Each fact or entity is re-read and skipped when it is gone, no
  # longer active, or its text changed since the prompt; its `pass` assignments are replaced by the answer's (the
  # operator's and agents' stay, and a label they hold gets no second row); its state row is written. One the answer
  # left out gets an attempt; after MAX_ATTEMPTS it is stamped with no labels and no kind. No graph row is written.
  #
  # The kind: a fact with `perspective: "experience"` is a work log; the fix side of an `agent` or `operator`
  # "fixed by" link is a fix; else the answer's.
  #
  #   writer = Writer.new(project_id: root.id, match: match)
  #   writer.write!(batch, answer)  # => { "facts" => 18, "attempted" => 2, "stamped" => 0, "changed" => 0, … }
  #   writer.attempt!(batch)        # an answer with nothing usable: every item gets an attempt
  class Writer
    TARGET = { true => :memory_observation_id, false => :memory_entity_id }.freeze
    # Re-read rows are held until the batch commits, so no edit lands between the check and the write.
    SHARED = "LOCK IN SHARE MODE"

    # @return [Hash{String => Integer}] what this writer did so far: "facts" and "entities" labelled, "attempted", "stamped", "changed"
    #   (gone, inactive or edited since the prompt), "new_labels", "assignments" (created), "removed"
    attr_reader :counts

    # @param project_id [Integer] the Project root's id (a new learned label's own project)
    # @param match [TopicLabelMatch]
    def initialize(project_id:, match:)
      @project_id = project_id
      @match = match
      @counts = Hash.new(0)
      @created = {}
    end

    # @param batch [Labeller::Batch]
    # @param answer [Answer] resolved (Answer#resolve!) for a fact batch
    # @return [Hash{String => Integer}] #counts
    def write!(batch, answer)
      ActiveRecord::Base.transaction do
        current = current_items(batch)
        fixes = batch.facts ? FactResolution.where(fix_observation_id: current.keys, source: %w[agent operator]).pluck(:fix_observation_id).to_set : Set.new
        current.each_value do |item|
          entry = answer.entries[item.id]
          next attempt(batch, item) unless entry

          labels = label_ids(entry)
          replace!(TARGET.fetch(batch.facts), item.id, labels)
          kind = kind_for(item, entry.kind, fixes) if batch.facts
          state!(batch, item, kind: kind, classified: true)
          @counts[batch.facts ? "facts" : "entities"] += 1
        end
      end
      @counts
    end

    # @param batch [Labeller::Batch] a batch whose answer had nothing usable
    # @return [Hash{String => Integer}] #counts
    def attempt!(batch)
      ActiveRecord::Base.transaction { current_items(batch).each_value { |item| attempt(batch, item) } }
      @counts
    end

    private

    # @return [Hash{Integer => Labeller::FactItem, Labeller::EntityItem}] the items still as they were asked, re-read
    #   with a lock; the others counted as changed
    def current_items(batch)
      found = batch.facts ? current_facts(batch) : current_entities(batch)
      @counts["changed"] += batch.items.size - found.size
      found
    end

    def current_facts(batch)
      rows = MemoryObservation.active.where(id: batch.ids).lock(SHARED).pluck(:id, :content, :perspective).to_h { |id, *rest| [ id, rest ] }
      batch.items.each_with_object({}) do |item, found|
        content, perspective = rows[item.id]
        found[item.id] = item.with(perspective: perspective) if content && KnowledgeConsolidation.sha(content) == item.sha
      end
    end

    def current_entities(batch)
      rows = MemoryEntity.where(id: batch.ids).lock(SHARED).pluck(:id, :name, :entity_type, :description).to_h { |id, *rest| [ id, rest ] }
      batch.items.each_with_object({}) do |item, found|
        name, type, description = rows[item.id]
        found[item.id] = item if name && KnowledgeConsolidation.entity_sha(name, type, description) == item.sha
      end
    end

    # @return [Array<Integer>] the label ids the entry gives, aspects first
    def label_ids(entry)
      aspects = entry.aspects.filter_map { |aspect| @match.label_for_key(TopicLabel.key_for(aspect))&.id }
      themes = entry.themes.filter_map { |result| theme_label(result)&.id }
      (aspects + themes).uniq
    end

    # @param result [TopicLabelMatch::Result]
    # @return [TopicLabel, nil] its label; a new theme's `counting` row (source learned), created once
    def theme_label(result)
      if result.new?
        key = TopicLabel.key_for(result.form)
        return @created[key] if @created.key?(key)

        label = TopicLabel.create_or_find_by!(key: key) do |row|
          row.assign_attributes(label: result.form, label_group: "theme", status: "counting", source: "learned", own_project_ids: [ @project_id ])
        end
        @counts["new_labels"] += 1 if label.previously_new_record?
        return @created[key] = label.previously_new_record? ? label : @match.read(label)
      end
      own_words!(result.label) if result.how == :key
      result.label
    end

    # The project used the label's own words: it joins the label's own projects (the cloud rule reads them).
    def own_words!(label)
      return if label.seed? || label.own_projects.include?(@project_id)

      label.update_columns(own_project_ids: (label.own_projects + [ @project_id ]).sort)
    end

    # Deletes the target's `pass` rows the answer doesn't give and creates the answer's labels no row holds.
    def replace!(column, id, label_ids)
      rows = TopicAssignment.where(column => id).to_a
      rows.each do |row|
        next if row.source != "pass" || label_ids.include?(row.topic_label_id)

        row.destroy!
        @counts["removed"] += 1
      end
      held = rows.map(&:topic_label_id).to_set
      (label_ids - held.to_a).each do |label_id|
        TopicAssignment.create!(topic_label_id: label_id, column => id, source: "pass")
        @counts["assignments"] += 1
      end
    end

    def kind_for(item, kind, fixes)
      return "work_log" if item.perspective == "experience"

      fixes.include?(item.id) ? "fix" : kind
    end

    def attempt(batch, item)
      state = state_model(batch).find_or_initialize_by(TARGET.fetch(batch.facts) => item.id)
      attempts = state.content_sha == item.sha && state.classified_at.nil? ? state.attempts.to_i + 1 : 1
      return state!(batch, item, attempts: attempts, classified: false) if attempts < MAX_ATTEMPTS

      replace!(TARGET.fetch(batch.facts), item.id, [])
      state!(batch, item, attempts: attempts, classified: true)
      @counts["stamped"] += 1
    end

    def state!(batch, item, classified:, kind: nil, attempts: 0)
      state = state_model(batch).find_or_initialize_by(TARGET.fetch(batch.facts) => item.id)
      state.assign_attributes(content_sha: item.sha, attempts: attempts, classified_at: classified ? Time.current : nil)
      state.assign_attributes(kind: kind, resolutions_checked_at: nil) if batch.facts
      @counts["attempted"] += 1 unless classified
      state.save!
    end

    def state_model(batch) = batch.facts ? ConsolidationFact : ConsolidationEntity
  end
end
