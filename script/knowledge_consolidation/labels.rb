# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Item 5: every label of the Level 0 answers, per level group (the first label of a path is an area,
  # the ones below are sub-topics), with its uses (facts), holders (the nodes it was answered under)
  # and projects, its mapping onto the vocabulary, the bars that would adopt it as a learned label, and
  # the adopted label it would become a variant of.
  #
  #   labels = Labels.new(runs: result.runs, vocabulary: result.vocabulary, config: config)
  #   labels.entries.first # => #<struct Entry group=:area, label="testing", uses=12, …>
  #   labels.adopted(:start).size # => 0
  class Labels
    # @!attribute group [Symbol] :area or :subtopic
    # @!attribute label [String] the most used form of its key
    # @!attribute uses [Integer]
    # @!attribute holders [Integer]
    # @!attribute projects [Integer]
    # @!attribute mapping [Vocabulary::Mapping]
    # @!attribute variant_of [String, nil] the adopted learned label it would fold into
    Entry = Struct.new(:group, :label, :uses, :holders, :projects, :mapping, :variant_of, keyword_init: true)
    BARS = %i[start half double].freeze

    # @return [Array<Entry>] by group, then uses (most first), then label
    attr_reader :entries

    # @param runs [Array<Runner::Run>]
    # @param vocabulary [Vocabulary]
    # @param config [Config]
    def initialize(runs:, vocabulary:, config:)
      @vocabulary = vocabulary
      @config = config
      @entries = collect(runs)
      mark_variants
    end

    # @param bar [Symbol] one of BARS: the start values, half of them (rounded up) or double
    # @return [Array<Integer>] ADOPT_USES, ADOPT_HOLDERS, ADOPT_PROJECTS at that bar
    def bar(bar)
      values = [ @config.adopt_uses, @config.adopt_holders, @config.adopt_projects ]
      case bar
      when :half then values.map { |value| (value / 2.0).ceil }
      when :double then values.map { |value| value * 2 }
      else values
      end
    end

    # @param bar [Symbol]
    # @return [Array<Entry>] the learned labels (left their own) that reach the bar
    def adopted(bar)
      uses, holders, projects = bar(bar)
      learned.select { |entry| entry.uses >= uses && entry.holders >= holders && entry.projects >= projects }
    end

    # @return [Array<Entry>] the labels left their own by the mapping
    def learned = @entries.select { |entry| entry.mapping.how == :own }

    # @param group [Symbol] :area or :subtopic
    # @return [Array<String>] that group's seeds no label maps onto
    def unused_seeds(group)
      used = @entries.filter_map { |entry| entry.mapping.target }.to_set
      (group == :area ? Vocabulary::AREAS : Vocabulary::SUBTOPICS).reject { |seed| used.include?(seed) }
    end

    private

    def collect(runs)
      found = Hash.new { |hash, key| hash[key] = { forms: Hash.new(0), uses: 0, holders: Set.new, projects: Set.new } }
      runs.each do |run|
        run.answers.each do |id, entry|
          fact = run.data.facts[id]
          next unless fact&.active && entry[:path]

          entry[:path].each_with_index do |label, index|
            slot = found[[ index.zero? ? :area : :subtopic, Vocabulary.key(label) ]]
            slot[:forms][label] += 1
            slot[:uses] += 1
            slot[:holders] << fact.entity_id
            slot[:projects] << run.label
          end
        end
      end
      found.map do |(group, _key), slot|
        label = slot[:forms].max_by { |form, count| [ count, form ] }.first
        Entry.new(group: group, label: label, uses: slot[:uses], holders: slot[:holders].size, projects: slot[:projects].size,
                  mapping: @vocabulary.map(label))
      end.sort_by { |entry| [ entry.group == :area ? 0 : 1, -entry.uses, entry.label ] }
    end

    # A learned label not adopted at the start values, within LABEL_SHARE_DISTANCE of a label adopted at
    # them, with the second nearest VARIANT_MARGIN farther.
    def mark_variants
      adopted = adopted(:start)
      return if adopted.empty?

      (learned - adopted).each do |entry|
        ranked = adopted.filter_map { |other| (distance = @vocabulary.label_distance(entry.label, other.label)) && [ other.label, distance ] }
                        .sort_by { |label, distance| [ distance, label ] }
        nearest, distance = ranked.first
        second = ranked[1]&.last
        next unless distance && distance <= @config.label_share_distance && (second.nil? || second - distance >= @config.variant_margin)

        entry.variant_of = nearest
      end
    end
  end
end
