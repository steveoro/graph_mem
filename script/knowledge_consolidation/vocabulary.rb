# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The seed vocabulary, the label rules and the mapping of an answer's label onto the vocabulary
  # (plan item 2, "The topic vocabulary"), with no LLM call: by key, else by embedding within
  # LABEL_SHARE_DISTANCE when the second nearest seed is VARIANT_MARGIN farther, else the label is its own.
  # R4-0 has no `topic_labels` table, so the vocabulary is the seed alone.
  #
  #   vocabulary = Vocabulary.new(config: config, embedder: embedder)
  #   Vocabulary.clean_label(" Test  Factories ") # => "test factories"
  #   Vocabulary.key("User factories")            # => "user factory"
  #   vocabulary.map("tests").how                 # => :embedding (onto "testing"), :key or :own
  class Vocabulary
    AREAS = [ "architecture", "implementation", "testing", "deployment", "convention", "data model", "security",
              "performance", "configuration", "documentation", "release", "ci", "dependency", "monitoring",
              "user interface", "api" ].freeze
    SUBTOPICS = [ "factory", "fixture", "mock", "migration", "schema", "validation", "routing", "controller", "view",
                  "background job", "scheduling", "cache", "search", "authentication", "authorization", "logging",
                  "error handling", "email", "file upload", "localization", "command line", "container", "backup",
                  "environment variable", "secret", "linting", "code review", "changelog", "versioning", "branching",
                  "pull request", "upgrade" ].freeze
    SEEDS = (AREAS + SUBTOPICS).freeze
    # The kinds, as stored (`KnowledgeConsolidation::KINDS` in R4-1a).
    KINDS = %w[rule how_it_works decision location fix work_log].freeze
    MAX_LABEL = 40
    # The alias separators and the path separator: never inside a label.
    FORBIDDEN = [ "|", ",", ";", " › " ].freeze
    PATH_SEPARATOR = " › "
    # Distances item 5 counts the embedding mapping at.
    MAPPING_DISTANCES = [ 0.05, 0.10, 0.15 ].freeze

    # @!attribute label [String] the answer's label
    # @!attribute key [String] its key
    # @!attribute target [String, nil] the seed it maps onto (nil when it is its own)
    # @!attribute how [Symbol] :key, :embedding or :own
    # @!attribute nearest [String, nil] the nearest seed by embedding (nil without vectors, or for :key)
    # @!attribute distance [Float, nil] the nearest seed's distance
    # @!attribute second [Float, nil] the second nearest seed's distance
    Mapping = Data.define(:label, :key, :target, :how, :nearest, :distance, :second) do
      # @return [String] the form a Topic is named with: the seed's, else the label's own
      def form = target || label

      # @return [String] the key Topics compare by
      def form_key = Vocabulary.key(form)

      # @param distance [Float]
      # @param margin [Float, nil] nil: no margin rule
      # @return [Boolean] whether the embedding would map it at that distance
      def maps_at?(distance, margin)
        return false if self.distance.nil? || self.distance > distance

        margin.nil? || second.nil? || (second - self.distance) >= margin
      end
    end

    # @param raw [Object] one label of an answer
    # @return [String, nil] lowercased, trimmed and squeezed; nil unless 1-MAX_LABEL characters with a
    #   letter and no FORBIDDEN separator
    def self.clean_label(raw)
      return nil unless raw.is_a?(String)

      label = raw.downcase.gsub(/[[:space:]]+/, " ").strip
      return nil unless label.length.between?(1, MAX_LABEL) && label.match?(/\p{L}/)
      return nil if FORBIDDEN.any? { |separator| label.include?(separator) }

      label
    end

    # @param raw [Object] an answer's path
    # @param depth [Integer] MAX_TOPIC_DEPTH
    # @return [Array<String>, nil] its first `depth` valid labels; nil when none is valid
    def self.clean_path(raw, depth)
      return nil unless raw.is_a?(Array)

      labels = raw.filter_map { |label| clean_label(label) }.first(depth)
      labels.empty? ? nil : labels
    end

    # @param raw [Object] an answer's kind
    # @return [String, nil] one of KINDS ("how it works" is read as how_it_works), else nil
    def self.clean_kind(raw)
      return nil unless raw.is_a?(String)

      kind = raw.strip.downcase.tr(" -", "__")
      KINDS.include?(kind) ? kind : nil
    end

    # @param label [String]
    # @return [String] the key labels compare by (FactKeywords::LlmWords.key of the whole label:
    #   lowercase, "_" and "-" dropped, the last word singular)
    def self.key(label) = FactKeywords::LlmWords.key(label)

    # @param config [Config]
    # @param embedder [Embedder]
    def initialize(config:, embedder:)
      @config = config
      @embedder = embedder
      @by_key = SEEDS.index_by { |seed| self.class.key(seed) }
      @mappings = {}
    end

    # @param seed [String]
    # @return [Symbol] :area or :subtopic
    def group_of(seed) = AREAS.include?(seed) ? :area : :subtopic

    # @param label [String] a clean label
    # @return [Mapping] cached by key
    def map(label)
      key = self.class.key(label)
      @mappings[key] ||= begin
        seed = @by_key[key]
        seed ? Mapping.new(label: label, key: key, target: seed, how: :key, nearest: nil, distance: nil, second: nil) : by_embedding(label, key)
      end
    end

    # @return [Array<Mapping>] every label mapped so far
    def mappings = @mappings.values

    # @param left [String] a clean label
    # @param right [String] a clean label
    # @return [Float, nil] the distance between the two labels' framed vectors
    def label_distance(left, right)
      @embedder.distance(@config.frame(left), @config.frame(right))
    end

    private

    def by_embedding(label, key)
      ranked = SEEDS.filter_map { |seed| (distance = label_distance(label, seed)) && [ seed, distance ] }.sort_by { |seed, distance| [ distance, seed ] }
      nearest, distance = ranked.first
      second = ranked[1]&.last
      mapping = Mapping.new(label: label, key: key, target: nil, how: :own, nearest: nearest, distance: distance, second: second)
      return mapping unless mapping.maps_at?(@config.label_share_distance, @config.variant_margin)

      mapping.with(target: nearest, how: :embedding)
    end
  end
end
