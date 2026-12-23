# frozen_string_literal: true

require "json"

module KnowledgeConsolidation
  # One batch's answer, parsed strictly (docs/plans/done/knowledge-consolidation-plan.md item 2, "Parsing is strict"),
  # then held to the name rule, mapped onto the vocabulary and capped (#resolve!). Nothing in an answer is run: it
  # is only matched against the batch's ids, the aspect list and the label rules.
  #
  # - The answer is one JSON object keyed by id; a key outside the batch is ignored, a repeated id dropped.
  # - An aspect is kept when its key is one of TopicLabelSeed::ASPECTS' (at most MAX_ASPECTS); a theme whose key
  #   is an aspect's counts as that aspect.
  # - A theme is kept when TopicLabel.clean passes it (at most MAX_THEMES, one per key); a kind outside KINDS is
  #   no kind. An entity's answer gives aspects only (answer 44): a theme in it is dropped.
  # - The name rule drops a fact's theme whose key is a project entity's name or alias, unless it is a seed or one's
  #   built-in alias; then each theme is mapped (TopicLabelMatch) and only the first NEW_THEMES_PER_BATCH new keys of the
  #   batch stay. A theme that reads as an aspect ("docs") joins the aspects while there is room, else it is dropped.
  #
  #   answer = Answer.parse('{"7": {"aspects": ["Testing"], "themes": ["factories"], "kind": "rule"}}', [7, 8])
  #   answer.entries[7].aspects # => ["testing"]
  #   answer.resolve!(name_keys: Set["synthbilling"], match: match).entries[7].themes.first.key # => "factory"
  class Answer
    # @!attribute aspects [Array<String>] aspect labels (TopicLabelSeed::ASPECTS' forms)
    # @!attribute themes [Array<String>, Array<TopicLabelMatch::Result>] clean forms; mapped results after #resolve!
    # @!attribute kind [String, nil]
    Entry = Data.define(:aspects, :themes, :kind)

    ASPECT_BY_KEY = TopicLabelSeed::ASPECTS.index_by { |aspect| TopicLabel.key_for(aspect) }.freeze
    # An id key as the raw text spells it: a repeated one is found here, since the parser keeps the last.
    ID_KEY = /"(\d{1,18})"\s*:/

    # @return [Hash{Integer => Entry}] the usable answers by id
    attr_reader :entries
    # @return [Hash{String => Integer}] what the rules dropped: "ignored" (ids outside the batch), "repeated",
    #   "outside" (aspects not on the list), "entity_themes", "names" (the name rule), "dropped" (an ignored
    #   label), "capped" (new themes past the cap); `new` holds the new keys kept
    attr_reader :counts

    # @param text [String, nil] the answer, restored
    # @param ids [Array<Integer>] the batch's ids
    # @param facts [Boolean] a fact batch (kinds and themes asked) or an entity batch (aspects only)
    # @return [Answer, nil] nil when the answer isn't one JSON object
    def self.parse(text, ids, facts: true)
      object = JSON.parse(text.to_s, allow_duplicate_key: true)
      object.is_a?(Hash) ? new(object, text.to_s, ids, facts) : nil
    rescue JSON::ParserError
      nil
    end

    # @param value [Object] an answer's kind
    # @return [String, nil] the stored form ("how it works" is how_it_works), nil outside KINDS
    def self.kind(value)
      return nil unless value.is_a?(String)

      form = value.strip.downcase.gsub(/[\s-]+/, "_")
      KINDS.include?(form) ? form : nil
    end

    def initialize(object, text, ids, facts)
      @facts = facts
      @counts = Hash.new(0)
      allowed = ids.to_h { |id| [ id.to_s, id ] }
      repeated = text.scan(ID_KEY).flatten.tally.select { |_key, count| count > 1 }.keys.to_set
      @entries = {}
      object.each do |key, item|
        id = allowed[key.to_s.strip]
        next @counts["ignored"] += 1 unless id
        next @counts["repeated"] += 1 if repeated.include?(key.to_s.strip)

        entry = entry(item)
        @entries[id] = entry if entry
      end
    end

    # @return [Boolean] whether any answer of the batch is usable
    def usable? = @entries.any?

    # The name rule, the mapping and the cap, in that order (item 2). Themes become TopicLabelMatch::Result.
    #
    # @param name_keys [Set<String>] RailsCodeMap.lookup_key of each project name and alias, singular
    # @param match [TopicLabelMatch]
    # @return [self]
    def resolve!(name_keys:, match:)
      mapped = @entries.transform_values do |entry|
        results = entry.themes.filter_map do |theme|
          next drop("names") if name_keys.include?(self.class.name_key(theme)) && !TopicLabelSeed.seed_key?(theme)

          match.map(theme) || drop("dropped")
        end
        aspects, themes = results.partition { |result| result.label&.aspect? }
        [ entry.with(aspects: (entry.aspects | aspects.map { |result| result.label.label }).first(MAX_ASPECTS)), themes ]
      end
      kept = mapped.values.flat_map { |_entry, results| results.select(&:new?).map(&:key) }.uniq.first(NEW_THEMES_PER_BATCH).to_set
      @counts["new"] = kept.size
      @entries = mapped.transform_values do |entry, results|
        capped, themes = results.partition { |result| result.new? && !kept.include?(result.key) }
        @counts["capped"] += capped.size
        entry.with(themes: themes.uniq(&:key))
      end
      self
    end

    # @param text [String]
    # @return [String] the key the name rule compares: RailsCodeMap.lookup_key of the singular key
    def self.name_key(text) = RailsCodeMap.lookup_key(TopicLabel.key_for(text))

    private

    def drop(reason)
      @counts[reason] += 1
      nil
    end

    # @return [Entry, nil] nil when the item answers nothing: a fact with no kind and no label, an entity with
    #   no aspects list
    def entry(item)
      return nil unless item.is_a?(Hash)

      aspects = aspects(item["aspects"])
      themes = @facts ? themes(item["themes"], aspects) : []
      @counts["entity_themes"] += Array(item["themes"]).size unless @facts
      kind = @facts ? self.class.kind(item["kind"]) : nil
      answered = @facts ? (kind || aspects.any? || themes.any?) : item["aspects"].is_a?(Array)
      answered ? Entry.new(aspects: aspects.first(MAX_ASPECTS), themes: themes, kind: kind) : nil
    end

    def aspects(raw)
      Array(raw).filter_map do |value|
        clean = TopicLabel.clean(value)
        (clean && ASPECT_BY_KEY[TopicLabel.key_for(clean)]) || drop("outside")
      end.uniq
    end

    # A theme with an aspect's key joins the aspects while there is room.
    def themes(raw, aspects)
      Array(raw).filter_map { |value| TopicLabel.clean(value) }.uniq { |theme| TopicLabel.key_for(theme) }.reject do |theme|
        aspect = ASPECT_BY_KEY[TopicLabel.key_for(theme)]
        aspects << aspect if aspect && aspects.size < MAX_ASPECTS && !aspects.include?(aspect)
        aspect
      end.first(MAX_THEMES)
    end
  end
end
