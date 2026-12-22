# frozen_string_literal: true

class ExploreEdits
  # The entity panel's topic labels (Dream State R4-1b, docs/plans/knowledge-consolidation-plan.md item 5, Explore):
  # the operator adds a label to an entity (a Project root or a global one included) or to one of its active facts,
  # from the vocabulary or as a new theme typed in (`source: operator`, adopted, so cloud-safe), removes an own label
  # from either, and asks the next pass again (Relabel). Each add or remove is an `explore.topic_label` change set,
  # undoable. A label given twice is one row, the stronger origin's: an add over a `pass` or an `agent` row (of the
  # label or of one of its variants) deletes it and writes the operator's in the same set, so its Undo puts it back.
  # A name is found by key through variants (TopicLabelMatch's key step), never by embedding; an ignored label is
  # refused; a name no label has becomes a theme, since aspects are closed.
  module Labels
    KIND = "explore.topic_label"
    NOT_A_LABEL = "Not a label: 1-40 characters, with a letter and no | , or ;."
    IGNORED_LABEL = "'%s' is ignored on this server: restore it on the Topic vocabulary page first."
    ALREADY_YOURS = "'%s' is already your label here: nothing changed."
    NO_SUCH_LABEL = "That label isn't one of its own labels: nothing changed."

    # @param target [MemoryEntity, MemoryObservation] an entity, or an active fact
    # @param name [String] a label's name (or a variant's), or a new theme
    # @return [Hash] an ExploreEdits result; `label:` the label written
    def add_topic_label(target, name)
      return refused(Observations::INACTIVE) if target.is_a?(MemoryObservation) && !target.active?

      form = name.to_s.squish
      return refused(NOT_A_LABEL) unless TopicLabel.clean(form)

      match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
      found = match.label_for_key(TopicLabel.key_for(form))
      label = found && match.read(found)
      return refused(format(IGNORED_LABEL, found.label)) if found && !label

      rows = own_rows(target, match, label)
      return refused(format(ALREADY_YOURS, label.label)) if rows.any? { |row| row.source == "operator" }

      entity = panel_entity(target)
      record(KIND, entity, "labelled #{subject_of(target)} '#{label ? label.label : form}'") do
        label ||= TopicLabel.create_or_find_by!(key: TopicLabel.key_for(form)) do |row|
          row.assign_attributes(label: form, label_group: "theme", status: "adopted", source: "operator", own_project_ids: [])
        end
        rows.each(&:destroy!)
        TopicAssignment.create!(topic_label: label, target_column(target) => target.id, source: "operator")
        done("Label '#{label.label}' added to #{subject_of(target)}.", entity, label: label.label)
      end
    end

    # @param target [MemoryEntity, MemoryObservation]
    # @param label_id [Integer, String] a label as the panel shows it (canonical)
    # @return [Hash] an ExploreEdits result
    def remove_topic_label(target, label_id)
      return refused(Observations::INACTIVE) if target.is_a?(MemoryObservation) && !target.active?

      match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
      label = (row = match.label(label_id.to_i)) && match.read(row)
      rows = label ? own_rows(target, match, label) : []
      return refused(NO_SUCH_LABEL) if rows.empty?

      entity = panel_entity(target)
      record(KIND, entity, "removed the label '#{label.label}' from #{subject_of(target)}") do
        rows.each(&:destroy!)
        done("Label '#{label.label}' removed from #{subject_of(target)}.", entity)
      end
    end

    # Relabel (plan item 8): deletes the state rows of the entity and its facts (a Project root: of its whole
    # project), so the next pass asks again. No assignment is touched and no change set written.
    #
    # @param entity [MemoryEntity]
    # @return [Hash] an ExploreEdits result
    def relabel(entity)
      counts = KnowledgeConsolidation.relabel!(entity)
      done("The next labelling pass asks again for #{counts[:facts]} facts and #{counts[:entities]} entities " \
           "(only the pass's own labels change).", entity, changed: [])
    end

    private

    # @return [Array<TopicAssignment>] the target's own rows that read as `label` (none when label is nil)
    def own_rows(target, match, label)
      return [] unless label

      TopicAssignment.where(target_column(target) => target.id).includes(:topic_label)
                     .select { |row| match.read(row.topic_label)&.id == label.id }
    end

    def target_column(target) = target.is_a?(MemoryEntity) ? :memory_entity_id : :memory_observation_id

    def panel_entity(target) = target.is_a?(MemoryEntity) ? target : target.memory_entity

    def subject_of(target) = target.is_a?(MemoryEntity) ? "'#{target.name}'" : "a fact of '#{target.memory_entity.name}'"
  end
end
