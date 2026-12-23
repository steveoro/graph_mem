# frozen_string_literal: true

require "json"

module KnowledgeConsolidation
  # One project's topic summaries (Dream State R4-3a, docs/plans/done/knowledge-consolidation-plan.md item 6): for each of
  # its entities with more than TopicLabels::Outline::OUTLINE_MIN_FACTS active facts, each label that
  # SUMMARY_MIN_FACTS of them carry as their own gets 1-2 sentences, from one `:consolidation` call with the entity's
  # name, the label and those facts as data. TopicSummary keeps them; `get_entities`' outline shows them. A row is
  # rewritten when its group's digest changes, and deleted when its group no longer qualifies. Labels are read as the
  # project's prompts read them (TopicLabelMatch#read), so no label that isn't cloud-safe goes to the cloud. Rows are
  # derived text: no audit row, no change set.
  #
  #   step = Summarizer.new(root, match)
  #   step.prune!
  #   step.pending.each { |group| step.write!(group, step.ask(group)) }
  class Summarizer
    # Facts of one label a summary needs.
    SUMMARY_MIN_FACTS = 5
    NUM_PREDICT = 512
    # The facts' share of a prompt, in characters: a big group's facts are cut shorter, so every one is in it and the
    # prompt stays within Ollama's default context window.
    FACTS_LIMIT = 16_000

    # @!attribute entity [MemoryEntity]
    # @!attribute label [TopicLabel] as the project reads it
    # @!attribute facts [Array<Array(Integer, String)>] id and text, by id
    Group = Data.define(:entity, :label, :facts) do
      # @return [Array(Integer, Integer)] what a TopicSummary row is unique by
      def key = [ entity.id, label.id ]

      # @return [String] the SHA-256 of the facts' `id:content_sha` pairs, by id
      def digest = KnowledgeConsolidation.sha(facts.map { |id, text| "#{id}:#{KnowledgeConsolidation.sha(text)}" }.join("\n"))
    end

    # @param root [MemoryEntity] a Project root
    # @param match [TopicLabelMatch] the project's vocabulary view
    def initialize(root, match)
      @root = root
      @match = match
    end

    # @return [Integer] the rows deleted: those of the project's entities whose group no longer qualifies
    def prune!
      keys = groups.to_set(&:key)
      gone = stored.reject { |key, _row| keys.include?(key) }.map { |_key, (id, _digest)| id }
      gone.empty? ? 0 : TopicSummary.where(id: gone).delete_all
    end

    # @return [Array<Group>] the groups with no summary yet, or facts changed since; the biggest first
    def pending = groups.reject { |group| stored[group.key]&.last == group.digest }

    # @param group [Group]
    # @param scope [Llm::Scope] the entity's project
    # @return [Llm::Prompt]
    def prompt(group, scope = scope_of(group))
      limit = [ Labeller::TEXT_LIMIT, FACTS_LIMIT / [ group.facts.size, 1 ].max ].min
      prompt = Llm::Prompt.new.trusted(<<~TEXT).trusted(Labeller::DATA_NOTE)
        You summarize what the notes on one part of a software project say about one topic, so that a reader knows whether to load them. Write 1 or 2 plain sentences, at most 300 characters, with the most important points and no introduction.
        Answer only with JSON: {"summary": "<1-2 sentences, at most 300 characters>"}
      TEXT
      prompt.trusted("Entity: ").data(group.entity.name.to_s).trusted("\nTopic: ").data(group.label.label).trusted("\n")
      group.facts.each { |_id, text| prompt.trusted("- ").data(text.to_s.squish.truncate(limit)).trusted("\n") }
      prompt.scoped(scope)
    end

    # One LLM call. Never inside a transaction. A prompt the anonymizer refuses sends nothing, and is asked once more
    # without the facts it refuses: one of them would keep the group from ever having a summary. #write! still takes
    # the whole group, so its digest covers them and the group isn't pending again.
    #
    # @param group [Group]
    # @return [String, Symbol] the answer's text, one of REFUSALS or :failed (KnowledgeConsolidation.ask)
    def ask(group)
      text = send_prompt(group)
      return text unless text == ANONYMIZER_REFUSED

      rest = without_refused(group)
      rest.facts.empty? ? text : send_prompt(rest)
    end

    # @param group [Group]
    # @param text [String] the answer
    # @return [Boolean] false when it has another shape or is too long, or the entity went meanwhile: nothing is
    #   written, and a summary written before stays until a later pass
    def write!(group, text)
      summary = parse(text)
      return false unless summary

      TopicSummary.upsert({ memory_entity_id: group.entity.id, topic_label_id: group.label.id, summary: summary, facts_digest: group.digest,
                            summarized_at: Time.current })
      true
    rescue ActiveRecord::InvalidForeignKey
      false
    end

    private

    def scope_of(group) = Llm::Scope.for_entities([ group.entity ])

    def send_prompt(group) = KnowledgeConsolidation.ask(num_predict: NUM_PREDICT) { prompt(group) }

    # Each fact is read alone, so at its longest: the facts left are cut less than the whole group's were. No facts when
    # the entity's name or the label is refused. Nothing is sent; one scope, so the names to mask are read once.
    #
    # @return [Group] the group with the facts the anonymizer takes
    def without_refused(group)
      scope = scope_of(group)
      refused = ->(facts) { Llm::CloudCall.anonymizer_refuses?(prompt(group.with(facts: facts), scope)) }
      group.with(facts: refused.call([]) ? [] : group.facts.reject { |fact| refused.call([ fact ]) })
    end

    # @return [Hash{Array(Integer, Integer) => Array(Integer, String)}] each stored row's id and digest, by its key
    def stored
      @stored ||= TopicSummary.where(memory_entity_id: MemoryEntity.where(id: @root.id).or(MemoryEntity.where(project_id: @root.id)).select(:id))
                              .pluck(:memory_entity_id, :topic_label_id, :id, :facts_digest).to_h { |entity_id, label_id, *row| [ [ entity_id, label_id ], row ] }
    end

    def groups
      @groups ||= begin
        entities = long_entities
        facts = MemoryObservation.active.where(memory_entity_id: entities.keys).order(:id).pluck(:id, :memory_entity_id, :content)
        labels = own_labels(facts.map(&:first))
        facts.flat_map { |id, entity_id, text| labels.fetch(id, []).map { |label| [ [ entity_id, label ], [ id, text ] ] } }
             .group_by(&:first).select { |_key, rows| rows.size >= SUMMARY_MIN_FACTS }
             .map { |(entity_id, label), rows| Group.new(entity: entities.fetch(entity_id), label: label, facts: rows.map(&:last)) }
             .sort_by { |group| [ -group.facts.size, *group.key ] }
      end
    end

    # @return [Hash{Integer => MemoryEntity}] the root and the members past OUTLINE_MIN_FACTS, by id
    def long_entities
      entities = MemoryEntity.where(id: @root.id).or(MemoryEntity.where(project_id: @root.id))
      ids = MemoryObservation.active.where(memory_entity_id: entities.select(:id)).group(:memory_entity_id)
                             .having("COUNT(*) > ?", TopicLabels::Outline::OUTLINE_MIN_FACTS).pluck(:memory_entity_id)
      MemoryEntity.where(id: ids).index_by(&:id)
    end

    # @return [Hash{Integer => Array<TopicLabel>}] each fact's own labels as the project reads them, each once
    def own_labels(fact_ids)
      TopicAssignment.where(memory_observation_id: fact_ids).pluck(:memory_observation_id, :topic_label_id).group_by(&:first).transform_values do |rows|
        rows.filter_map { |_id, label_id| (row = @match.label(label_id)) && @match.read(row) }.uniq
      end
    end

    def parse(text)
      answer = JSON.parse(text)
      summary = answer["summary"] if answer.is_a?(Hash)
      return nil unless summary.is_a?(String)

      summary = summary.squish
      summary if summary.length.between?(1, TopicSummary::MAX_LENGTH)
    rescue JSON::ParserError
      nil
    end
  end
end
