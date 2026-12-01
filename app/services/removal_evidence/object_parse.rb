# frozen_string_literal: true

module RemovalEvidence
  # Reads a removal fact against an entity's terms (relation lifecycle plan, item 7; deterministic, no
  # LLM): is the entity the removal's object, and which entity replaced it?
  #
  # - *The object:* the entity's term follows a one-part phrase (every PHRASES entry but the two
  #   "replaced …") with nothing between them but up to three OBJECT_FILLERS, or sits inside
  #   "replaced … with" / "replaced … by" (fillers allowed). The term must close the object: no "'s"
  #   after it, and the next word, if any, ends the clause (punctuation, CLAUSE_ENDS, "in favour of",
  #   the end of the text; "from" / "in" only before a manifest or the project itself) or is one of
  #   OBJECT_HEADS.
  #   "removed SynthLib", "dropped the SynthLib gem" and "removed SynthLib from the Gemfile" name
  #   SynthLib; "removed SynthLib's wrapper", "removed SynthLib from the test helpers", "migrated away
  #   from OldLib to SynthLib" and "SynthLib was removed" don't.
  # - *The replacement:* the first term, in the same clause, after "with" / "by" closing a "replaced …"
  #   match, or after "to", "for", "in favour of" / "in favor of" following the object: an entity of
  #   the project or a global one.
  #
  #   ObjectParse.call("SynthApp replaced SynthLib with SynthParser.", entity: lib, project: app)
  #   # => #<data Result object=true, replacement=#<MemoryEntity name: "SynthParser">>
  module ObjectParse
    OBJECT_FILLERS = %w[the a an our its their old older legacy unused deprecated former previous outdated].freeze
    OBJECT_HEADS = %w[gem library package dependency module crate plugin framework tool sdk].freeze
    CLAUSE_ENDS = %w[and with by for to].freeze
    # "from" / "in" close the object only before one of these (or the project's own name).
    MANIFESTS = %w[gemfile gemfile.lock gemspec package.json package-lock.json yarn.lock pnpm-lock.yaml requirements.txt
                   pyproject.toml pipfile cargo.toml go.mod composer.json pom.xml build.gradle mix.exs dependencies].freeze
    ONE_PART = PHRASES.reject { |phrase| phrase.include?("…") }.map { |phrase| RemovalEvidence.phrase_source(phrase) }.join("|")
    FILLERS = "(?:(?:#{OBJECT_FILLERS.join('|')})\\s+){0,3}".freeze
    HEADS = OBJECT_HEADS.join("|")
    REPLACEMENT_AFTER_OBJECT = /\A(?:\s+(?:#{HEADS}))?\s+(?:to|for|in\s+favou?r\s+of)\s+(?<rest>.*)\z/im
    CLAUSE_BREAK = /[.;:!?,](?=\s|\z)/
    # The most clause words read to find the replacement's candidates.
    REPLACEMENT_WORDS = 12
    # Clause words that can't name an entity alone (EntityTerms ignores terms under its MIN_LENGTH, and these
    # name no entity), so they only find a name that starts with them, never an alias holding them: "a" would
    # otherwise match nearly every aliased entity. The name prefix stays a plain prefix, because the scan
    # splits a name at "+", "'" or a non-ASCII letter and leaves a short fragment ("C++ Runtime" gives "c").
    WEAK_WORDS = (OBJECT_FILLERS + OBJECT_HEADS + CLAUSE_ENDS + %w[new in of favour favor]).to_set.freeze

    Result = Data.define(:object, :replacement)

    module_function

    # @param text [String] the removal fact
    # @param entity [MemoryEntity] the entity the row's relation reaches (the removed one)
    # @param project [MemoryEntity] the Project root the fact belongs to
    # @return [Result] `object` (Boolean) and `replacement` (MemoryEntity, nil)
    def call(text, entity:, project:)
      text = text.to_s
      rest = nil
      object = EntityTerms.for(entity).any? do |term|
        rest = replaced_rest(text, term) || object_rest(text, term, project)
      end
      Result.new(object: object, replacement: object ? replacement(rest, entity, project) : nil)
    end

    # "replaced (fillers) TERM (head) with|by …": the text after "with" / "by".
    def replaced_rest(text, term)
      match = text.match(/\breplaced\s+#{FILLERS}#{term_source(term)}(?:\s+(?:#{HEADS}))?\s+(?:with|by)\b/i)
      match ? match.post_match : nil
    end

    # A one-part phrase, fillers, then TERM closing the object: the text after "to" / "for" / "in
    # favour of" when one follows it ("" when none does), nil when no occurrence names the object.
    def object_rest(text, term, project)
      text.to_enum(:scan, /\b(?:#{ONE_PART})\s+#{FILLERS}#{term_source(term)}(?=\W|\z)/i).each do
        after = Regexp.last_match.post_match
        next unless closes_object?(after, project)

        return after.match(REPLACEMENT_AFTER_OBJECT)&.[](:rest) || ""
      end
      nil
    end

    def closes_object?(after, project)
      return false if after.match?(/\A['’]s\b/i)
      return true if after.strip.empty? || after.match?(/\A\s*[.,;:!?)\]]/)

      word = after[/\A\s+([^\s]+)/, 1].to_s.downcase.sub(/[.,;:!?)\]]+\z/, "")
      return true if CLAUSE_ENDS.include?(word) || OBJECT_HEADS.include?(word) || after.match?(/\A\s+in\s+favou?r\s+of\b/i)
      return false unless %w[from in].include?(word)

      target = after.sub(/\A\s+\S+\s+/, "").sub(/\A#{FILLERS}/i, "")
      MANIFESTS.include?(target[/\A[^\s,;:!?)]+/].to_s.downcase.sub(/\.\z/, "")) ||
        EntityTerms.for(project).any? { |term| target.match?(/\A#{term_source(term)}(?=\W|\z)/i) }
    end

    # The first entity of the project, or a global one, that the clause after the marker names.
    def replacement(rest, entity, project)
      clause = rest.to_s.split(CLAUSE_BREAK).first.to_s
      words = clause.scan(/[\w.-]+/).first(REPLACEMENT_WORDS).map { |word| word.downcase.delete_suffix(".") }.uniq
      return nil if words.empty?

      conditions = words.map { |word| candidate_condition(word) }.join(" OR ")
      candidates = MemoryEntity.where(project_id: [ project.id, nil ]).where.not(id: entity.id).where(conditions)
      candidates.filter_map { |candidate| first_mention(clause, candidate) }.min_by { |index, length, _| [ index, -length ] }&.last
    end

    # The entities a clause word may lead to: a name starting with it, or an alias holding it; a weak word
    # (WEAK_WORDS, or shorter than EntityTerms::MIN_LENGTH) only a name starting with it.
    def candidate_condition(word)
      like = MemoryEntity.sanitize_sql_like(word)
      return MemoryEntity.sanitize_sql_array([ "(name LIKE ?)", "#{like}%" ]) if word.length < EntityTerms::MIN_LENGTH || WEAK_WORDS.include?(word)

      MemoryEntity.sanitize_sql_array([ "(name LIKE ? OR aliases LIKE ?)", "#{like}%", "%#{like}%" ])
    end

    # @return [Array(Integer, Integer, MemoryEntity), nil] where the candidate is first named, and the term's length
    def first_mention(clause, candidate)
      EntityTerms.for(candidate).filter_map do |term|
        index = clause =~ /(?:^|(?<=\W))#{term_source(term)}(?=\W|\z)/i
        [ index, term.length, candidate ] if index
      end.min_by { |index, length, _| [ index, -length ] }
    end

    def term_source(term) = term.split(/\s+/).map { |word| Regexp.escape(word) }.join("\\W+")
  end
end
