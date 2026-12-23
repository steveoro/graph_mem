# frozen_string_literal: true

require "json"

module KnowledgeConsolidation
  # The pass's alias question (Dream State R4-3d, answer 50; docs/plans/done/knowledge-consolidation-plan.md item 4,
  # "Aliases"): does a new theme mean the SAME topic as a label the vocabulary has? One `:consolidation` call per project
  # and pass takes up to WORDS_PER_CALL words. A yes makes the word a `variant` of that label, as an alias the operator
  # adds; a none leaves it counting. Labels are listed as the project's prompts list them (TopicLabelMatch#listable?).
  #
  # A word is asked about once, in one project: either answer writes the pass's name in `decided_by` and leaves
  # `decided_at` empty, so the word isn't decided and still counts, folds and is adopted. One with no answer has no mark
  # and is asked again. Restore on the page takes an alias back and decides the word, so it is never asked again.
  #
  # The question needs a cloud answer, whatever knowledge_consolidation_local_llm says: a local model called nearly
  # every word an alias (the plan's kickoff numbers), and an alias changes what every project reads. So a project whose
  # prompts can't go to the cloud has no pending word.
  #
  #   step = Aliases.new(root, match, actor: "knowledge_consolidation:51")
  #   words = step.pending.first(Aliases::WORDS_PER_CALL)
  #   step.write!(words, step.ask(words)) # => true
  #   step.made                           # => ["permissions: authorization"]
  class Aliases
    WORDS_PER_CALL = 50
    # Tokens for that many words and labels of up to TopicLabel::MAX_LENGTH characters.
    NUM_PREDICT = 2048
    # Measured at R4-3d's kickoff: no wrong alias on 44 words with known answers. Measure again before changing it.
    INTRO = <<~TEXT
      These are topic labels of notes about software projects. For each new word, say which label of the list means the SAME topic: a synonym, an abbreviation or another form of it, so that every note about the word belongs under the label and the word adds nothing.
      A narrower topic, a broader one, or one that is only related is NOT the same: answer null. When in doubt, answer null.
      Answer with one JSON object, each new word as a key and the label or null as its value.
      Labels:
    TEXT

    # @return [Array<String>] the aliases made so far, "word: label"
    attr_reader :made
    # @return [Integer] the words that got an answer, a yes or a none
    attr_reader :answered

    # @param root [MemoryEntity] a Project root
    # @param match [TopicLabelMatch] the project's vocabulary view, freshly read
    # @param actor [String] the pass, as its change set names it
    def initialize(root, match, actor:)
      @root = root
      @match = match
      @actor = actor
      @made = []
      @answered = 0
    end

    # @return [Array<TopicLabel>] the undecided counting themes this project used in its own words, never asked about,
    #   that its prompts may list; by id
    def pending
      return [] unless @match.cloud_capable

      @pending ||= @match.labels.select { |label| open?(label) && label.own_projects.include?(@root.id) && @match.listable?(label, own: true) }.sort_by(&:id)
    end

    # @param words [Array<TopicLabel>]
    # @return [Llm::Prompt] scoped to the project
    def prompt(words)
      prompt = Llm::Prompt.new.trusted(INTRO)
      list(prompt, targets.values)
      list(prompt.trusted("New words:\n"), words)
      prompt.scoped(Llm::Scope.for_entities([ @root ]))
    end

    # One LLM call. Never inside a transaction.
    #
    # @param words [Array<TopicLabel>] at most WORDS_PER_CALL
    # @return [String, Symbol] the answer's text, one of REFUSALS or :failed (KnowledgeConsolidation.ask)
    def ask(words) = KnowledgeConsolidation.ask(num_predict: NUM_PREDICT, cloud_only: true) { prompt(words) }

    # @param words [Array<TopicLabel>] the words asked about
    # @param text [String] the answer
    # @return [Boolean] false when it isn't one JSON object with each key once: nothing is written
    def write!(words, text)
      answers = parse(text, words)
      return false unless answers

      answers.each { |word, label| settle!(word, label) }
      true
    end

    private

    def open?(label) = label.theme? && label.status == "counting" && label.decided_at.nil? && label.decided_by.nil?

    # @return [Hash{String => TopicLabel}] the labels listed, by key: every adopted one the project's prompts may list
    def targets
      @targets ||= @match.labels.select { |label| label.status == "adopted" && @match.listable?(label) }.sort_by(&:label).index_by(&:key)
    end

    def list(prompt, labels) = labels.each { |label| prompt.trusted("- ").data(label.label).trusted("\n") }

    # Strict: a word left out, given in two forms, or answered with anything but null or a label of the list has no answer.
    #
    # @return [Hash{TopicLabel => TopicLabel, nil}, nil] the label or nil (a none) of each word answered; nil when the
    #   answer has another shape
    def parse(text, words)
      object = JSON.parse(text, allow_duplicate_key: false)
      return nil unless object.is_a?(Hash)

      given = object.to_a.group_by { |word, _label| TopicLabel.key_for(word) }
      words.each_with_object({}) do |word, answers|
        entries = given.fetch(word.key, [])
        next unless entries.one?

        value = entries.first.last
        label = targets[TopicLabel.key_for(value)] if value.is_a?(String)
        answers[word] = label if label || value.nil?
      end
    rescue JSON::ParserError
      nil
    end

    # One short transaction, both rows re-read with a lock: the operator may have decided on either during the call, and
    # then nothing is written.
    def settle!(word, label)
      TopicLabel.transaction do
        rows = TopicLabel.where(id: [ word.id, label&.id ].compact).order(:id).lock.index_by(&:id)
        row = rows[word.id]
        next unless row && open?(row) && (label.nil? || rows[label.id]&.status == "adopted")

        row.update!(decided_by: @actor, **(label ? { status: "variant", variant_of: rows[label.id] } : {}))
        @answered += 1
        @made << "#{row.label}: #{rows[label.id].label}" if label
      end
    end
  end
end
