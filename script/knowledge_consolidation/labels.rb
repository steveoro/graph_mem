# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Every label the dry run assigned (plan item 4, "Growth"), counted as TopicLabelCount would count it:
  # uses (assignments on active facts and on entities), holders (entities that carry it or hold a fact
  # that does) and projects; for a learned theme, the bars that would adopt it, and the adopted learned
  # theme it would become a variant of. Measure-only facts count nowhere.
  #
  #   labels = Labels.new(result: result, config: config)
  #   labels.entries.first # => #<struct Entry label=#<data Label …>, uses=12, facts=10, entities=2, holders=4, projects=1, variant_of=nil>
  #   labels.adopted(:start).size # => 0
  class Labels
    # @!attribute label [Vocabulary::Label]
    # @!attribute uses [Integer]
    # @!attribute facts [Integer]
    # @!attribute entities [Integer]
    # @!attribute holders [Integer]
    # @!attribute projects [Integer]
    # @!attribute variant_of [String, nil] the adopted learned theme it would fold into
    Entry = Struct.new(:label, :uses, :facts, :entities, :holders, :projects, :variant_of, keyword_init: true)
    BARS = %i[start half double].freeze

    # @return [Array<Entry>] aspects first, then by uses (most first), then label
    attr_reader :entries

    # @param result [Runner::Result]
    # @param config [Config]
    def initialize(result:, config:)
      @vocabulary = result.vocabulary
      @config = config
      @entries = collect(result)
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
    # @return [Array<Entry>] the learned themes that reach the bar
    def adopted(bar)
      uses, holders, projects = bar(bar)
      learned.select { |entry| entry.uses >= uses && entry.holders >= holders && entry.projects >= projects }
    end

    # @return [Array<Entry>] the learned themes
    def learned = @entries.reject { |entry| entry.label.seed? }

    # @param key [String]
    # @return [Entry, nil]
    def [](key) = (@by_key ||= @entries.index_by { |entry| entry.label.key })[key]

    private

    def collect(result)
      slots = Hash.new { |hash, key| hash[key] = { facts: 0, entities: 0, holders: Set.new, projects: Set.new } }
      runs = result.runs.index_by(&:label)
      result.labeller.answers.each_value do |answer|
        fact = answer.target == :fact ? runs.fetch(answer.project).data.facts[answer.id] : nil
        next if answer.target == :fact && !fact&.active

        answer.labels.each do |label|
          slot = slots[label.key]
          slot[answer.target == :fact ? :facts : :entities] += 1
          slot[:holders] << (fact ? fact.entity_id : answer.id)
          slot[:projects] << answer.project
        end
      end
      slots.map do |key, slot|
        Entry.new(label: @vocabulary.fetch(key), uses: slot[:facts] + slot[:entities], facts: slot[:facts], entities: slot[:entities],
                  holders: slot[:holders].size, projects: slot[:projects].size)
      end.sort_by { |entry| [ entry.label.group == :aspect ? 0 : 1, -entry.uses, entry.label.label ] }
    end

    # A learned theme not adopted at the start values, within LABEL_SHARE_DISTANCE of one adopted at
    # them, with the second nearest VARIANT_MARGIN farther.
    def mark_variants
      adopted = adopted(:start)
      return if adopted.empty?

      (learned - adopted).each do |entry|
        ranked = adopted.filter_map { |other| (distance = @vocabulary.label_distance(entry.label.label, other.label.label)) && [ other.label.label, distance ] }
                        .sort_by { |label, distance| [ distance, label ] }
        nearest, distance = ranked.first
        second = ranked.dig(1, 1)
        next unless distance && distance <= @config.label_share_distance && (second.nil? || second - distance >= @config.variant_margin)

        entry.variant_of = nearest
      end
    end
  end
end
