# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The run won't start, or can't go on: the message is safe to print (no name, no text).
  class Refused < StandardError; end

  # The plan's constants (docs/plans/knowledge-consolidation-plan.md, item 10) as start values. The run
  # tunes them, so each one can be set from the environment variable of the same name, or with
  # `--set NAME=VALUE`, which wins.
  #
  #   config = KnowledgeConsolidationMeasure::Config.from(env: { "SPLIT_BAR" => "30" })
  #   config.split_bar            # => 30
  #   config.topic_reuse_distance # => 0.15
  class Config
    DEFAULTS = {
      "SPLIT_BAR" => 20, "MIN_TOPIC_FACTS" => 3, "MAX_TOPIC_DEPTH" => 5, "MAX_TOPIC_NAME" => 160,
      "TOPIC_REUSE_DISTANCE" => 0.15, "LABEL_SHARE_DISTANCE" => 0.10, "VARIANT_MARGIN" => 0.03,
      "VOCABULARY_IN_PROMPT" => 80, "ADOPT_USES" => 10, "ADOPT_HOLDERS" => 3, "ADOPT_PROJECTS" => 2,
      "CALLS_PER_RUN" => 60, "REPARENT_PER_RUN" => 25, "LABEL_FRAME" => "%s, a topic of a software project"
    }.freeze
    # Facts (or entities) per LLM batch: the plan's 20, not tuned.
    BATCH_SIZE = 20

    DEFAULTS.each_key { |name| define_method(name.downcase) { @values.fetch(name) } }

    # @param env [Hash{String => String}] the environment (ENV)
    # @param overrides [Hash{String => String}] `--set` values, by constant name
    # @return [Config]
    # @raise [Refused] for an unknown name, or a value that isn't a positive number (a frame without "%s")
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
      valid = default.is_a?(String) ? value.scan("%s").size == 1 && !value.gsub("%s", "").include?("%") : value.positive?
      raise Refused, "#{name} must be #{default.is_a?(String) ? 'a text with one %s' : 'a positive number'}" unless valid

      value
    rescue ArgumentError
      raise Refused, "#{name} must be a number"
    end
    private_class_method :cast

    # @param values [Hash{String => Object}] every DEFAULTS name
    def initialize(values)
      @values = values.freeze
    end

    # @return [Hash{String => Object}] every value, by constant name
    def to_h = @values

    # @param label [String]
    # @return [String] the text a label is embedded as, for the vocabulary mapping
    def frame(label) = format(label_frame, label)
  end
end
