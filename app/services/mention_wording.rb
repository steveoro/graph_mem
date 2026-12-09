# frozen_string_literal: true

# Reads how a fact names an entity it mentions (Dream State R3-2, plan items 1 and 2): deterministic,
# no LLM. The verb key is the wording right before the mentioned entity in its clause, reduced to a
# base form ("Added SynthService" → `add`, "Caused by SynthCache" → `cause by`, "SynthService was
# added" → `add`, passive). `negated` when a negator stands in the clause before the entity ("Never
# touched SynthService", "Not caused by SynthCache"), `other_subject` when another entity's term stands
# between the clause's start and the verb, `none` when no word (or no valid key) comes before it. The
# term that names the entity is read too: a single plain word ("scope" for SynthExport::Scope) isn't
# distinctive.
#
#   wording = MentionWording.new("Refactored SynthService to read from SynthCache.", [ step, service, cache ])
#   wording.read(service, holder: step) # => #<data Reading verb="refactor", passive=false, distinctive=true>
#   wording.read(cache, holder: step)   # => #<data Reading verb="other_subject", passive=false, distinctive=true>
class MentionWording
  FILLERS = %w[the a an new our its missing existing].freeze
  PARTICLES = %w[about after around by for from in into of on to with].freeze
  CONJUNCTIONS = %w[and or & ,].freeze
  NONE = "none"
  OTHER_SUBJECT = "other_subject"
  NEGATED = "negated"
  # Whole words, any case, plus any word ending in "n't" (didn't, wasn't): a fact that may say the
  # opposite of its verb. It over-matches ("Not sure, but added SynthService"): a lost use is
  # acceptable, an edge stating the opposite isn't (PR #236 review).
  NEGATORS = %w[not never no nor neither cannot without].freeze
  NEGATOR_PAIRS = [ %w[instead of], %w[rather than] ].freeze
  # A key: one or two words of lowercase ASCII letters, the second a particle, at most 24 characters.
  KEY = /\A[a-z]+(?: (?:#{PARTICLES.join('|')}))?\z/
  MAX_KEY = 24
  CLAUSE_BREAK = /[.;:!?](?=\s|\z)|\n/
  PUNCTUATION = /\A[`'"“”‘’()\[\]*_~]+\z/
  PASSIVE = /\A['’]?\s+(?:(?:has|have|had)\s+been|will\s+be|(?:is|was)\s+being|was|were|is|are|be|been|got|gets|get)\s+
             (?:(?:now|also|then|first|just|already|finally|later|recently|fully|newly)\s+)?([A-Za-z]+)\b/xi
  # Words the suffix rules get wrong, and the irregular forms that matter.
  EXCEPTIONS = {
    "built" => "build", "rebuilt" => "rebuild", "wrote" => "write", "written" => "write", "rewrote" => "rewrite",
    "rewritten" => "rewrite", "broke" => "break", "broken" => "break", "made" => "make", "ran" => "run", "did" => "do",
    "done" => "do", "does" => "do", "was" => "be", "were" => "be", "is" => "be", "are" => "be", "been" => "be",
    "has" => "have", "had" => "have", "got" => "get", "found" => "find", "kept" => "keep", "left" => "leave", "led" => "lead",
    "sent" => "send", "read" => "read", "created" => "create", "creating" => "create", "embedded" => "embed",
    "embed" => "embed", "synced" => "sync", "developed" => "develop", "focused" => "focus", "during" => "during",
    "deleted" => "delete", "deleting" => "delete", "completed" => "complete", "completing" => "complete"
  }.freeze
  # A stem (past "-ed" or "-ing" taken off) that lost its final "e": "creat" isn't, "updat" is.
  NEEDS_E = /(?:[^aeiou]at|[^aeiou]ut|v|z|c|[^aeiou]ar|(?:[^aeiou]|u)ir|[^aeiou]ur|[^aeiouly]l|[^aeiou][aeiouy][mkp]|
             [^aeiou](?:id|ud|od|ad|in|il)|[^s]s|ang|rg|dg|lg)\z/x

  # What a fact says about one mentioned entity. `verb` is a key, NONE or OTHER_SUBJECT; nil when the
  # text doesn't name the entity at all (its path is stale).
  Reading = Data.define(:verb, :passive, :distinctive)

  # The entities' terms (EntityTerms), matched as FactKeywords::TermIndex matches them (case, spaces,
  # "_" and "-" aside, a plural for its singular), with each match's place in the text.
  class Terms < FactKeywords::TermIndex
    Match = Data.define(:names, :start, :stop)

    # @param rows [Array<Array(Integer, String, String)>] id, name and aliases of each entity
    def initialize(rows)
      @rows = rows
      super(nil)
    end

    # @param text [String]
    # @return [Array<Match>] each run of words that names entities, in text order
    def matches(text)
      found = text.to_enum(:scan, WORD).map { Regexp.last_match }
      words = found.map { |match| match[0] }
      result = []
      index = 0
      while index < words.size
        names, length = longest_match(words, index)
        result << Match.new(names: names.to_a, start: found[index].begin(0), stop: found[index + length - 1].end(0)) if names
        index += length
      end
      result
    end

    private

    def project_entities = @rows
  end

  class << self
    # @param word [String]
    # @return [String] its base form by a short suffix list ("added" → "add", "relies" → "rely",
    #   "fixes" → "fix"); a word that isn't a verb form stays as written ("due", "regression")
    def base(word)
      word = word.downcase
      return EXCEPTIONS[word] if EXCEPTIONS.key?(word)
      return word if word.length <= 3 || !word.match?(/[aeiouy]/)
      return "#{word[0..-4]}y" if word.match?(/i(?:es|ed)\z/) && word.length > 4
      return word[0..-3] if word.match?(/(?:ss|sh|ch|x|zz|o)es\z/)
      return word if word.end_with?("eed")
      return restore(word[0..-3]) if word.end_with?("ed") && word[0..-3].match?(/[aeiouy]/)
      return restore(word[0..-4]) if word.end_with?("ing") && word[0..-4].match?(/[aeiouy]/)
      return word[0..-2] if word.end_with?("s") && !word.match?(/(?:ss|us|is|as|os)\z/)

      word
    end

    # @param term [String] a name, an alias or the text that named an entity
    # @return [Boolean] true for a code or name shape: "::", "/", ".", "_", a digit, an inner capital,
    #   or two or more words
    def distinctive?(term)
      term = term.to_s.strip
      term.match?(%r{::|/|\.|_|\d|\s}) || term[1..].to_s.match?(/[A-Z]/)
    end

    private

    def restore(stem)
      return stem[0..-2] if stem.match?(/([bgmnprt])\1\z/)

      stem.match?(NEEDS_E) ? "#{stem}e" : stem
    end
  end

  # @param text [String] the fact
  # @param entities [Array<MemoryEntity>] the holder and the entities its keyword path mentions
  def initialize(text, entities)
    @text = text.to_s
    @matches = Terms.new(entities.map { |entity| [ entity.id, entity.name, entity.aliases ] }).matches(@text)
    @entities = entities
  end

  # @param mentioned [MemoryEntity] an entity the fact's path mentions
  # @param holder [MemoryEntity] the entity that holds the fact
  # @return [Reading]
  def read(mentioned, holder:)
    occurrence = @matches.find { |match| match.names == [ mentioned.name ] } || @matches.find { |match| match.names.include?(mentioned.name) }
    return Reading.new(verb: nil, passive: false, distinctive: false) unless occurrence

    verb, passive = verb_before(occurrence, mentioned, holder)
    Reading.new(verb: verb, passive: passive, distinctive: self.class.distinctive?(term(occurrence, mentioned)))
  end

  private

  # The stored name or alias the text names the entity by, else the text itself (a spelling that
  # matches only without case, spaces, "_" and "-").
  def term(occurrence, mentioned)
    span = @text[occurrence.start...occurrence.stop].sub(/['’]s\z/, "")
    stored = [ mentioned.name, *mentioned.aliases.to_s.split(/[,|;]/).map(&:strip) ]
    stored.find { |candidate| candidate.casecmp?(span) } || span
  end

  # @return [Array(String, Boolean)] the key (or NONE / OTHER_SUBJECT / NEGATED) and whether it is a passive
  def verb_before(occurrence, mentioned, holder)
    clause_start = (@text.to_enum(:scan, CLAUSE_BREAK).map { Regexp.last_match.begin(0) }.select { |at| at < occurrence.start }.max || -1) + 1
    items = items_before(occurrence, clause_start)
    return [ NEGATED, false ] if negated?(items)

    index = skip_list(items, items.size - 1)
    return passive_after(occurrence) if index.negative?

    kind, word = items[index]
    return [ NONE, false ] if kind == :term

    key, verb_index = key_at(items, index)
    return [ NONE, false ] unless key&.match?(KEY) && key.length <= MAX_KEY
    return [ OTHER_SUBJECT, false ] if other_subject?(items, verb_index, mentioned, holder)

    [ key, false ]
  end

  # The clause's words and terms before the occurrence: [:word, "Added"] or [:term, Match].
  def items_before(occurrence, clause_start)
    items = []
    cursor = clause_start
    @matches.each do |match|
      next if match.start < clause_start || match.stop > occurrence.start

      words(@text[cursor...match.start]).each { |word| items << [ :word, word ] }
      items << [ :term, match ]
      cursor = match.stop
    end
    words(@text[cursor...occurrence.start].to_s.sub(/[`'"“‘(\[*]+\s*\z/, "")).each { |word| items << [ :word, word ] }
    items
  end

  def words(gap)
    gap.to_s.split(/\s+/).reject { |word| word.empty? || word.match?(PUNCTUATION) }
       .map { |word| word.length > 1 ? word.delete_suffix(",") : word }
  end

  # Steps back over fillers, and over a list ("SynthService, SynthCache, and SynthTask" counts for all three).
  def skip_list(items, index)
    index = skip_fillers(items, index)
    while conjunction?(items, index)
      previous = index
      previous = skip_fillers(items, previous - 1) while conjunction?(items, previous)
      break unless previous >= 0 && items[previous][0] == :term

      index = skip_fillers(items, previous - 1)
    end
    index
  end

  def conjunction?(items, index) = index >= 0 && items[index][0] == :word && CONJUNCTIONS.include?(items[index][1].downcase)

  def skip_fillers(items, index)
    index -= 1 while index >= 0 && items[index][0] == :word && FILLERS.include?(items[index][1].downcase)
    index
  end

  # @return [Array(String, Integer), Array(nil, nil)] the key and the index of its verb word
  def key_at(items, index)
    word = items[index][1]
    return [ nil, nil ] if CONJUNCTIONS.include?(word.downcase) # "or SynthService" with no list before it
    if PARTICLES.include?(word.downcase)
      previous = items[index - 1] if index.positive?
      return [ nil, nil ] unless previous && previous[0] == :word && previous[1].match?(/\A[A-Za-z]+\z/)

      return [ "#{self.class.base(previous[1])} #{word.downcase}", index - 1 ]
    end
    word.match?(/\A[A-Za-z]+\z/) ? [ self.class.base(word), index ] : [ nil, nil ]
  end

  # Another entity's term before the verb is its subject, unless the verb is a gerund right after a
  # particle or "while" / "before" / "when" ("Fixes SynthIssue by warming SynthCache": `warm`).
  def other_subject?(items, verb_index, mentioned, holder)
    gerund = verb_index.positive? && items[verb_index][1].downcase.end_with?("ing") && items[verb_index - 1][0] == :word &&
             (PARTICLES + %w[while before when]).include?(items[verb_index - 1][1].downcase)
    return false if gerund

    items.first(verb_index).any? do |kind, match|
      kind == :term && match.names.none? { |name| name.casecmp?(holder.name) || name == mentioned.name }
    end
  end

  # A negator among the clause's words before the entity (terms keep two words from reading as a pair).
  def negated?(items)
    words = items.map { |kind, word| kind == :word ? word.downcase.tr("’", "'").gsub(/\A[^a-z']+|[^a-z']+\z/, "") : nil }
    words.any? { |word| negator?(word) } || words.each_cons(2).any? { |pair| NEGATOR_PAIRS.include?(pair) }
  end

  def negator?(word) = word.present? && (NEGATORS.include?(word) || word.end_with?("n't"))

  # Nothing before the entity: "SynthService was added" counts as `add`, a passive; "was not added" is
  # negated.
  def passive_after(occurrence)
    participle = @text[occurrence.stop..].to_s.match(PASSIVE)&.[](1)
    return [ NONE, false ] unless participle
    return [ NEGATED, false ] if negator?(participle.downcase)

    key = self.class.base(participle)
    verb_form = participle.match?(/(?:ed|en)\z/i) || (EXCEPTIONS.key?(participle.downcase) && !%w[be have do].include?(key))
    verb_form && key.match?(KEY) ? [ key, true ] : [ NONE, false ]
  end
end
