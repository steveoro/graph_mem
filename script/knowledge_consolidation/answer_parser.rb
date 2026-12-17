# frozen_string_literal: true

require "json"

module KnowledgeConsolidationMeasure
  # Strict parsing of a batch's answer (plan item 2, "Parsing is strict"), as FactSupersede::Judge
  # parses its own: the answer is JSON; an id outside the batch is ignored, and an id given twice is
  # dropped; an aspect is kept only when its key is an aspect's (at most MAX_ASPECTS); a theme is kept
  # when Vocabulary.clean_label passes it (at most MAX_THEMES, one per key); a kind outside the list is
  # no kind. Nothing in an answer is run: it is only matched against the batch's ids, the lists and the
  # label rules. The name rule, the cap on new themes and the mapping come after (Labeller).
  #
  # The list may come bare, wrapped in an object with one array value (Ollama's JSON mode does), or,
  # for a one-entry batch, as the entry itself.
  #
  #   parsed = AnswerParser.parse('[{"id": 7, "aspects": ["Testing"], "themes": ["factories"], "kind": "rule"}]', [7, 8],
  #                               vocabulary: vocabulary, config: config)
  #   parsed.entries[7].themes # => ["factories"]
  #   AnswerParser.parse("not json", [7], vocabulary: vocabulary, config: config) # => nil
  module AnswerParser
    # @!attribute entries [Hash{Integer => Entry}] the usable answers by id
    # @!attribute ignored [Integer] entries whose id isn't in the batch, or that aren't objects with an id
    # @!attribute repeated [Integer] ids given more than once (all their entries dropped)
    Parsed = Data.define(:entries, :ignored, :repeated) do
      # @return [Boolean] whether any answer of the batch is usable
      def usable? = entries.any?
    end

    # @!attribute aspects [Array<Vocabulary::Label>] the aspects kept
    # @!attribute themes [Array<String>] the themes kept, clean, in answer order
    # @!attribute kind [String, nil]
    # @!attribute outside [Integer] aspects given that are no aspect (another word, or not a label)
    Entry = Data.define(:aspects, :themes, :kind, :outside)

    module_function

    # @param text [String, nil] the answer
    # @param ids [Array<Integer>] the batch's ids
    # @param vocabulary [Vocabulary]
    # @param config [Config] MAX_ASPECTS, MAX_THEMES
    # @param kinds [Boolean] facts (a kind asked) or entities (no kind; empty lists are an answer: none fits)
    # @return [Parsed, nil] nil when the answer isn't JSON of an accepted shape
    def parse(text, ids, vocabulary:, config:, kinds: true)
      list = answer_list(JSON.parse(text.to_s, allow_duplicate_key: true))
      return nil unless list

      allowed = ids.to_set
      seen = Hash.new(0)
      ignored = 0
      found = {}
      list.each do |item|
        id = entry_id(item)
        unless id && allowed.include?(id)
          ignored += 1
          next
        end

        seen[id] += 1
        entry = usable(item, vocabulary, config, kinds)
        found[id] = entry if entry
      end
      repeated = seen.select { |_id, count| count > 1 }.keys
      Parsed.new(entries: found.except(*repeated), ignored: ignored, repeated: repeated.size)
    rescue JSON::ParserError
      nil
    end

    def answer_list(parsed)
      return parsed if parsed.is_a?(Array)
      return unless parsed.is_a?(Hash)
      return [ parsed ] if parsed.key?("id")

      arrays = parsed.values.select { |value| value.is_a?(Array) }
      arrays.first if arrays.size == 1
    end

    # An integer id, or a string of digits (some models quote ids).
    def entry_id(item)
      return unless item.is_a?(Hash)

      id = item["id"]
      return id if id.is_a?(Integer)

      id.to_i if id.is_a?(String) && id.match?(/\A\d{1,18}\z/)
    end

    # @return [Entry, nil] nil when the item answers nothing: a fact with no kind and no label, an
    #   entity with neither list
    def usable(item, vocabulary, config, kinds)
      raw_aspects = Array(item["aspects"])
      aspects = raw_aspects.filter_map { |raw| (clean = Vocabulary.clean_label(raw)) && vocabulary.aspect(clean) }.uniq.first(config.max_aspects)
      outside = raw_aspects.count { |raw| (clean = Vocabulary.clean_label(raw)).nil? || vocabulary.aspect(clean).nil? }
      themes = Array(item["themes"]).filter_map { |raw| Vocabulary.clean_label(raw) }.uniq { |theme| Vocabulary.key(theme) }.first(config.max_themes)
      kind = kinds ? Vocabulary.clean_kind(item["kind"]) : nil
      answered = kinds ? (kind || aspects.any? || themes.any?) : (item["aspects"].is_a?(Array) || item["themes"].is_a?(Array))
      answered ? Entry.new(aspects: aspects, themes: themes, kind: kind, outside: outside) : nil
    end
    private_class_method :answer_list, :entry_id, :usable
  end
end
