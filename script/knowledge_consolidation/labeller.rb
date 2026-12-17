# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The name rule (plan item 2): a theme whose key is the key of a name or alias of an entity of the
  # project (the members' names FactKeywords::TermIndex reads, through EntityTerms) is dropped, unless
  # it is a seed. Keys compare as TermIndex compares terms (RailsCodeMap.lookup_key: case, spaces, "_"
  # and "-" don't matter), after Vocabulary.key (the last word singular).
  #
  #   rule = NameRule.new(project.members, vocabulary)
  #   rule.drops?("synth billing") # => true when a member is named "SynthBilling"
  class NameRule
    # @param text [String]
    # @return [String] the key a theme and an entity term compare by
    def self.name_key(text) = RailsCodeMap.lookup_key(Vocabulary.key(text))

    # @param entities [Array<#name, #aliases>] the project's members
    # @param vocabulary [Vocabulary]
    def initialize(entities, vocabulary)
      @vocabulary = vocabulary
      @keys = entities.flat_map { |entity| EntityTerms.for(entity) }.to_set { |term| self.class.name_key(term) }
    end

    # @param theme [String] a clean theme
    # @return [Boolean]
    def drops?(theme)
      !@vocabulary.seed_key?(Vocabulary.key(theme)) && @keys.include?(self.class.name_key(theme))
    end
  end

  # Turns each batch's parsed answer into labels, in memory, as the pass would write assignments (plan
  # item 2): the name rule first, then the mapping onto the vocabulary as it was before the batch, then
  # the cap: only the first NEW_THEMES_PER_BATCH distinct new keys of a batch (in the batch's order)
  # become learned themes, and the others are dropped from every fact of the batch. Keeps every answer
  # and batch for the report.
  #
  #   labeller = Labeller.new(vocabulary: vocabulary, config: config)
  #   labeller.apply(project: "own", target: :fact, ids: [7, 8], parsed: parsed, name_rule: rule)
  #   labeller.labels_of(:fact, 7)      # => [#<data Label key="testing" …>, #<data Label key="factory" …>]
  #   labeller.project_themes("own")    # => [["factory", 2], ["retry policy", 1]]
  class Labeller
    # One answered fact or entity.
    #
    # @!attribute target [Symbol] :fact or :entity
    # @!attribute project [String] "own" or "project N"
    # @!attribute id [Integer]
    # @!attribute labels [Array<Vocabulary::Label>] its own labels, one per key (aspects first)
    # @!attribute mappings [Array<Vocabulary::Mapping>] its themes as they mapped (those the cap dropped left out)
    # @!attribute kind [String, nil]
    # @!attribute themes_answered [Array<String>] the answer's themes, as parsed
    # @!attribute name_rule [Integer] themes the name rule dropped
    # @!attribute capped [Integer] themes the cap on new themes dropped
    # @!attribute outside [Integer] aspects outside the list
    # @!attribute hinted [Set<String>] the label keys of the neighbours its prompt showed (entities)
    Answer = Struct.new(:target, :project, :id, :labels, :mappings, :kind, :themes_answered, :name_rule, :capped, :outside, :hinted,
                        keyword_init: true)
    # One answered batch: its size and its new keys, kept and dropped by the cap.
    Batch = Struct.new(:project, :target, :size, :new_kept, :new_dropped, keyword_init: true)

    # @return [Hash{Array(Symbol, Integer) => Answer}] by [target, id]
    attr_reader :answers

    # @return [Array<Batch>]
    attr_reader :batches

    # @param vocabulary [Vocabulary]
    # @param config [Config]
    def initialize(vocabulary:, config:)
      @vocabulary = vocabulary
      @config = config
      @answers = {}
      @batches = []
      @theme_uses = Hash.new { |hash, project| hash[project] = Hash.new(0) }
    end

    # @param project [String]
    # @param target [Symbol] :fact or :entity
    # @param ids [Array<Integer>] the batch's ids, in prompt order
    # @param parsed [AnswerParser::Parsed]
    # @param name_rule [NameRule]
    # @param hinted [Hash{Integer => Set<String>}] per entity id, its neighbours' label keys
    # @return [void]
    def apply(project:, target:, ids:, parsed:, name_rule:, hinted: {})
      read = ids.filter_map { |id| (entry = parsed.entries[id]) && [ id, entry, *read_themes(entry, name_rule) ] }
      fresh = read.flat_map { |_id, _entry, mappings, _dropped| mappings.select { |mapping| mapping.how == :new } }.uniq(&:key)
      kept = fresh.first(@config.new_themes_per_batch)
      kept.each { |mapping| @vocabulary.learn(mapping.theme) }
      dropped = (fresh - kept).to_set(&:key)
      read.each do |id, entry, mappings, name_dropped|
        record(project, target, id, entry, mappings, dropped, name_rule: name_dropped, hinted: hinted.fetch(id, Set.new))
      end
      @batches << Batch.new(project: project, target: target, size: ids.size, new_kept: kept.size, new_dropped: dropped.size)
    end

    # @param target [Symbol]
    # @param id [Integer]
    # @return [Array<Vocabulary::Label>] its own labels ([] when not answered)
    def labels_of(target, id) = @answers[[ target, id ]]&.labels || []

    # @param target [Symbol]
    # @param id [Integer]
    # @return [Answer, nil]
    def answer(target, id) = @answers[[ target, id ]]

    # @param project [String]
    # @return [Array<Array(String, Integer)>] the project's theme labels so far with their uses (facts
    #   and entities), biggest first, then by label
    def project_themes(project)
      @theme_uses[project].map { |key, uses| [ @vocabulary.fetch(key).label, uses ] }.sort_by { |label, uses| [ -uses, label ] }
    end

    private

    # @return [Array(Array<Vocabulary::Mapping>, Integer)] the mappings of the themes the name rule keeps, and how many it dropped
    def read_themes(entry, name_rule)
      kept = entry.themes.reject { |theme| name_rule.drops?(theme) }
      [ kept.map { |theme| @vocabulary.map(theme) }, entry.themes.size - kept.size ]
    end

    def record(project, target, id, entry, mappings, dropped, name_rule:, hinted:)
      kept = mappings.reject { |mapping| mapping.how == :new && dropped.include?(mapping.key) }
      themes = kept.map { |mapping| mapping.target || @vocabulary.fetch(mapping.key) }
      labels = (entry.aspects + themes).uniq(&:key)
      labels.select(&:theme?).each { |label| @theme_uses[project][label.key] += 1 }
      @answers[[ target, id ]] = Answer.new(target: target, project: project, id: id, labels: labels, mappings: kept, kind: entry.kind,
                                            themes_answered: entry.themes, name_rule: name_rule, capped: mappings.size - kept.size,
                                            outside: entry.outside, hinted: hinted)
    end
  end
end
