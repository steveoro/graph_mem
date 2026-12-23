# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The run won't start, or can't go on: the message is safe to print (no name, no text).
  class Refused < StandardError; end

  # The plan's constants (docs/plans/done/knowledge-consolidation-plan.md, item 10, "Constants") as start
  # values. R4-0 sets them, so each one can be set from the environment variable of the same name, or
  # with `--set NAME=VALUE`, which wins. LABEL_SHARE_DISTANCE starts at 0.05: the first run's one theme
  # folded by embedding, at 0.0999, was wrong. NEAR_BYPASS_DISTANCE is the pairing's near bypass: a pair
  # at that distance or under stays a candidate without the shared-theme check (Pairs).
  #
  #   config = KnowledgeConsolidationMeasure::Config.from(env: { "MAX_THEMES" => "2" })
  #   config.max_themes           # => 2
  #   config.label_share_distance # => 0.05
  #   config.near_bypass_distance # => 0.1
  #   config.frame("factory")     # => "factory, a topic of a software project"
  class Config
    DEFAULTS = {
      "MAX_ASPECTS" => 2, "MAX_THEMES" => 3, "NEW_THEMES_PER_BATCH" => 2, "LABEL_SHARE_DISTANCE" => 0.05,
      "VARIANT_MARGIN" => 0.03, "NEAR_BYPASS_DISTANCE" => 0.10, "VOCABULARY_IN_PROMPT" => 80, "ADOPT_USES" => 10,
      "ADOPT_HOLDERS" => 3, "ADOPT_PROJECTS" => 2, "CALLS_PER_RUN" => 60, "OUTLINE_MIN_FACTS" => 20, "OUTLINE_ROWS" => 15,
      "SUMMARY_MIN_FACTS" => 5, "HINT_NEIGHBOURS" => 5, "LABEL_FRAME" => "%s, a topic of a software project"
    }.freeze
    # Settings that may be 0: no new theme per batch, or no neighbour hint (the run without the hint).
    ZERO_ALLOWED = %w[NEW_THEMES_PER_BATCH HINT_NEIGHBOURS].freeze
    # Facts (or entities) per LLM batch: the plan's BATCH_SIZE, not tuned.
    BATCH_SIZE = 20

    DEFAULTS.each_key { |name| define_method(name.downcase) { @values.fetch(name) } }

    # @param env [Hash{String => String}] the environment (ENV)
    # @param overrides [Hash{String => String}] `--set` values, by constant name
    # @return [Config]
    # @raise [Refused] for an unknown name, a value that isn't a positive number (0 for ZERO_ALLOWED),
    #   or a frame without one "%s"
    def self.from(env: ENV, overrides: {})
      unknown = overrides.keys - DEFAULTS.keys
      raise Refused, "unknown setting: #{unknown.first} (one of #{DEFAULTS.keys.join(', ')})" if unknown.any?

      new(DEFAULTS.to_h { |name, default| [ name, cast(name, default, overrides.fetch(name) { env[name] }) ] })
    end

    def self.cast(name, default, raw)
      return default if raw.nil? || raw.to_s.strip.empty?

      value = case default
      when Integer then Integer(raw.to_s.strip, 10)
      when Float then Float(raw.to_s.strip)
      else raw.to_s
      end
      raise Refused, "#{name} must be #{rule(name, default)}" unless valid?(name, default, value)

      value
    rescue ArgumentError
      raise Refused, "#{name} must be a number"
    end

    def self.valid?(name, default, value)
      return value.scan("%s").size == 1 && !value.gsub("%s", "").include?("%") if default.is_a?(String)

      ZERO_ALLOWED.include?(name) ? !value.negative? : value.positive?
    end

    def self.rule(name, default)
      return "a text with one %s" if default.is_a?(String)

      ZERO_ALLOWED.include?(name) ? "0 or more" : "a positive number"
    end
    private_class_method :cast, :valid?, :rule

    # @param values [Hash{String => Object}] every DEFAULTS name
    def initialize(values)
      @values = values.freeze
    end

    # @return [Hash{String => Object}] every value, by constant name
    def to_h = @values

    # @param label [String]
    # @return [String] the text a label is embedded as, for the mapping by embedding
    def frame(label) = format(label_frame, label)
  end
end
