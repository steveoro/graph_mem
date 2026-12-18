# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The topic vocabulary of a dry run (plan items 2 and 4): the seed's 16 aspects (a closed list) and
  # 32 themes, plus the themes the run's answers make, kept in memory (R4-0 has no `topic_labels`
  # table). An answer's theme maps with no LLM call: by key onto any label (a seed theme, an aspect,
  # a theme learned earlier in the run), else by embedding onto a seed theme within
  # LABEL_SHARE_DISTANCE when the second nearest is VARIANT_MARGIN farther, else it is new. No learned
  # theme is adopted during the run, so the embedding targets are the seed's themes only.
  #
  #   vocabulary = Vocabulary.new(config: config, embedder: embedder)
  #   Vocabulary.clean_label(" Test  Factories ") # => "test factories"
  #   Vocabulary.key("User factories")            # => "user factory"
  #   vocabulary.map("factories").how             # => :seed_key (also :aspect_key, :learned_key, :embedding, :new)
  #   vocabulary.learn("retry policy")            # => #<data Label key="retry policy", group=:theme, source=:learned>
  class Vocabulary
    ASPECTS = [ "architecture", "implementation", "testing", "deployment", "convention", "data model", "security",
                "performance", "configuration", "documentation", "release", "ci", "dependency", "monitoring",
                "user interface", "api" ].freeze
    THEMES = [ "factory", "fixture", "mock", "migration", "schema", "validation", "routing", "controller", "view",
               "background job", "scheduling", "cache", "search", "authentication", "authorization", "logging",
               "error handling", "email", "file upload", "localization", "command line", "container", "backup",
               "environment variable", "secret", "linting", "code review", "changelog", "versioning", "branching",
               "pull request", "upgrade" ].freeze
    SEEDS = (ASPECTS + THEMES).freeze
    # The kinds, as stored (`KnowledgeConsolidation::KINDS` in R4-1a). `issue` is a bug or problem report
    # (something broken, wrong or missing) without its fix: R4-0 pairs it with the fix that follows.
    KINDS = %w[rule how_it_works decision location fix issue work_log].freeze
    MAX_LABEL = 40
    # They separate lists in prompts and on the page: never inside a label.
    FORBIDDEN = [ "|", ",", ";" ].freeze
    # Distances item 3 counts the mapping by embedding at.
    MAPPING_DISTANCES = [ 0.05, 0.10, 0.15 ].freeze
    # How an answer's theme maps (Mapping#how).
    HOWS = %i[seed_key aspect_key learned_key embedding new].freeze

    # One label: a seed (aspect or theme) or a theme the run learned.
    Label = Data.define(:key, :label, :group, :source) do
      # @return [Boolean]
      def seed? = source == :seed

      # @return [Boolean]
      def theme? = group == :theme
    end

    # How one answer's theme reads in the vocabulary as it was when the batch was answered.
    #
    # @!attribute theme [String] the answer's form
    # @!attribute key [String]
    # @!attribute how [Symbol] one of HOWS
    # @!attribute target [Label, nil] the label it maps onto (nil when :new)
    # @!attribute nearest [Label, nil] the nearest seed theme by embedding (nil when matched by key, or without vectors)
    # @!attribute distance [Float, nil] its distance
    # @!attribute second [Float, nil] the second nearest seed theme's distance
    Mapping = Data.define(:theme, :key, :how, :target, :nearest, :distance, :second) do
      # @param distance [Float]
      # @param margin [Float, nil] nil: no margin rule
      # @return [Boolean] whether the embedding would map it at that distance
      def maps_at?(distance, margin)
        return false if self.distance.nil? || self.distance > distance

        margin.nil? || second.nil? || (second - self.distance) >= margin
      end

      # @return [Boolean] matched by key (a seed, an aspect or a learned theme)
      def by_key? = %i[seed_key aspect_key learned_key].include?(how)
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
    # @param embedder [Embedder, #distance]
    def initialize(config:, embedder:)
      @config = config
      @embedder = embedder
      @labels = SEEDS.to_h do |seed|
        [ self.class.key(seed), Label.new(key: self.class.key(seed), label: seed, group: ASPECTS.include?(seed) ? :aspect : :theme, source: :seed) ]
      end
      @nearest = {}
    end

    # @return [Array<Label>] every label: the seeds, then the learned themes in the order learned
    def labels = @labels.values

    # @return [Array<Label>] the themes the run learned
    def learned = labels.reject(&:seed?)

    # @param key [String]
    # @return [Label, nil]
    def fetch(key) = @labels[key]

    # @param raw [String] a clean label
    # @return [Label, nil] the aspect with that key (aspects are closed: nothing else is one)
    def aspect(raw)
      label = @labels[self.class.key(raw)]
      label if label&.group == :aspect
    end

    # @param key [String]
    # @return [Boolean] the key of a seed, aspect or theme
    def seed_key?(key) = @labels[key]&.seed? || false

    # @param theme [String] a clean theme
    # @return [Mapping] against the vocabulary as it is now
    def map(theme)
      key = self.class.key(theme)
      found = @labels[key]
      if found
        how = found.seed? ? (found.theme? ? :seed_key : :aspect_key) : :learned_key
        return Mapping.new(theme: theme, key: key, how: how, target: found, nearest: nil, distance: nil, second: nil)
      end

      nearest, distance, second = nearest_seed_theme(theme, key)
      mapping = Mapping.new(theme: theme, key: key, how: :new, target: nil, nearest: nearest, distance: distance, second: second)
      mapping.maps_at?(@config.label_share_distance, @config.variant_margin) ? mapping.with(how: :embedding, target: nearest) : mapping
    end

    # @param theme [String] a clean theme no label has
    # @return [Label] the new theme (a `counting` row, `source: learned`, in R4-1a), or the label its key has
    def learn(theme)
      key = self.class.key(theme)
      @labels[key] ||= Label.new(key: key, label: theme, group: :theme, source: :learned)
    end

    # @param left [String] a clean label
    # @param right [String] a clean label
    # @return [Float, nil] the distance between the two labels' framed vectors
    def label_distance(left, right)
      @embedder.distance(@config.frame(left), @config.frame(right))
    end

    private

    # @return [Array(Label, Float, Float)] the nearest seed theme, its distance and the second nearest's; nils without vectors
    def nearest_seed_theme(theme, key)
      @nearest[key] ||= begin
        ranked = labels.select { |label| label.seed? && label.theme? }
                       .filter_map { |label| (distance = label_distance(theme, label.label)) && [ label, distance ] }
                       .sort_by { |label, distance| [ distance, label.key ] }
        [ ranked.dig(0, 0), ranked.dig(0, 1), ranked.dig(1, 1) ]
      end
    end
  end
end
