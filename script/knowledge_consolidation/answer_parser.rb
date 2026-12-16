# frozen_string_literal: true

require "json"

module KnowledgeConsolidationMeasure
  # Strict parsing of a batch's answer (plan item 2, "Parsing is strict"), as FactSupersede::Judge
  # parses its own: the answer is JSON; an id outside the batch is ignored, and an id given twice is
  # dropped; each label passes Vocabulary.clean_label, a path keeps its first MAX_TOPIC_DEPTH valid
  # labels, and a kind outside the list is no kind. Nothing in an answer is run: it is only matched
  # against the batch's ids and the label rules.
  #
  # The list may come bare, wrapped in an object with one array value (Ollama's JSON mode does), or,
  # for a one-entry batch, as the entry itself.
  #
  #   parsed = AnswerParser.parse('[{"id": 7, "path": ["Testing", "factory"], "kind": "rule"}]', [7, 8], mode: :path, depth: 5)
  #   parsed.entries # => { 7 => { path: ["testing", "factory"], kind: "rule" } }
  #   AnswerParser.parse("not json", [7], mode: :path, depth: 5) # => nil
  module AnswerParser
    MODES = %i[path kind place].freeze

    # @!attribute entries [Hash{Integer => Hash}] the usable answers by id: `{ path:, kind: }`
    # @!attribute ignored [Integer] entries whose id isn't in the batch, or that aren't objects with an id
    # @!attribute repeated [Integer] ids given more than once (all their entries dropped)
    Parsed = Data.define(:entries, :ignored, :repeated) do
      # @return [Boolean] whether any answer of the batch is usable
      def usable? = entries.any?
    end

    module_function

    # @param text [String, nil] the answer
    # @param ids [Array<Integer>] the batch's ids
    # @param mode [Symbol] :path (a path and a kind), :kind (a kind only) or :place (a path only; an
    #   empty or invalid path is a usable "no path" answer: the entity stays)
    # @param depth [Integer] MAX_TOPIC_DEPTH
    # @return [Parsed, nil] nil when the answer isn't JSON of an accepted shape
    def parse(text, ids, mode:, depth:)
      raise ArgumentError, "unknown mode: #{mode.inspect}" unless MODES.include?(mode)

      list = answer_list(JSON.parse(text.to_s, allow_duplicate_key: true))
      return nil unless list

      allowed = ids.to_set
      seen = Hash.new(0)
      ignored = 0
      found = {}
      list.each do |entry|
        id = entry_id(entry)
        unless id && allowed.include?(id)
          ignored += 1
          next
        end

        seen[id] += 1
        answer = usable(entry, mode, depth)
        found[id] = answer if answer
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
    def entry_id(entry)
      return unless entry.is_a?(Hash)

      id = entry["id"]
      return id if id.is_a?(Integer)

      id.to_i if id.is_a?(String) && id.match?(/\A\d{1,18}\z/)
    end

    def usable(entry, mode, depth)
      path = Vocabulary.clean_path(entry["path"], depth) unless mode == :kind
      kind = Vocabulary.clean_kind(entry["kind"]) unless mode == :place
      case mode
      when :path then (path || kind) && { path: path, kind: kind }
      when :kind then kind && { path: nil, kind: kind }
      else entry["path"].is_a?(Array) ? { path: path, kind: nil } : nil
      end
    end
    private_class_method :answer_list, :entry_id, :usable
  end
end
