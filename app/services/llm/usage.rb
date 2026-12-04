# frozen_string_literal: true

module Llm
  # Per-day LLM usage counters for the System usage card (agent-CLI PR5), filled from each [llm] line
  # (Llm::UsageLog): `llm:usage:<yyyy-mm-dd>:<task>:<provider>:<field>` in Rails.cache, kept two days.
  # Numbers only: never a prompt, an answer, a project name or a path. A counting failure never fails
  # the call, and a cache that can't be read shows zeros. It runs on every call, Ollama-only chains
  # included: one synchronous Rails.cache.increment per non-zero field (3 for an ok call, at most 5).
  #
  # Why a call failed: an error also counts under `error_class:<code>` (the line's `failure_class`,
  # Llm::FailureClass::ERRORS) and a refusal under `refusal:<reason>` (Llm::FailureClass::REFUSALS),
  # read back by `day(day, breakdown: true)`.
  #
  #   Llm::Usage.count(task: "scan", provider: "ollama", outcome: "ok", fallback_step: 1, est_in_tokens: 40, est_out_tokens: 9)
  #   Llm::Usage.day(Time.zone.today)
  #   # => { "scan" => { "ollama" => { calls: 1, ok: 1, errors: 0, fallbacks: 1, refused: 0, est_tokens: 49 } } }
  #   Llm::Usage.day(Time.zone.today, breakdown: true)
  #   # => { "scan" => { "ollama" => { calls: 2, …, errors: 2, error_classes: { "bridge_busy" => 1, "bridge_unreachable" => 1 },
  #   #      refusals: { "budget_exhausted" => 1 } } } }
  module Usage
    FIELDS = %i[calls ok errors fallbacks refused est_tokens].freeze
    PROVIDERS = [ OllamaProvider::NAME, AgentCliProvider::NAME ].freeze
    KEEP = 2.days
    ERROR_PREFIX = "error_class:"
    REFUSAL_PREFIX = "refusal:"

    module_function

    # @param line [Hash] an [llm] line's fields (symbol keys)
    # @return [void]
    def count(line)
      provider = line[:provider].to_s
      return unless PROVIDERS.include?(provider) && Router::TASKS.map(&:to_s).include?(line[:task].to_s)

      increments(line).each do |field, amount|
        Rails.cache.increment(key(Budget.today, line[:task], provider, field), amount, expires_in: KEEP) if amount.positive?
      end
    rescue StandardError
      nil
    end

    # @param day [Date]
    # @param breakdown [Boolean] also read the failure classes and refusal reasons (one `read_multi`
    #   either way)
    # @return [Hash{String => Hash{String => Hash{Symbol => Integer, Hash}}}] per task and provider, only
    #   the pairs with any count; with `breakdown:`, a pair also has `error_classes:` and `refusals:`
    #   (`{ code => count }`, only the non-zero ones, in Llm::FailureClass order; empty when none)
    def day(day, breakdown: false)
      keys = Router::TASKS.product(PROVIDERS, fields(breakdown)).to_h { |task, provider, field| [ key(day, task, provider, field), [ task.to_s, provider, field ] ] }
      values = Rails.cache.read_multi(*keys.keys)
      keys.each_with_object({}) do |(cache_key, (task, provider, field)), table|
        amount = values[cache_key].to_i
        next unless amount.positive?

        store(table, task, provider, field, amount, breakdown)
      end
    rescue StandardError
      {}
    end

    def increments(line)
      refused = line[:refused].present?
      failed = !refused && line[:outcome] != "ok"
      amounts = { calls: refused ? 0 : 1, ok: line[:outcome] == "ok" ? 1 : 0, errors: failed ? 1 : 0,
                  fallbacks: line[:fallback_step].to_i.positive? ? 1 : 0, refused: refused ? 1 : 0,
                  est_tokens: line[:est_in_tokens].to_i + line[:est_out_tokens].to_i }
      reason = reason_field(line, refused, failed)
      reason ? amounts.merge(reason => 1) : amounts
    end

    # @return [String, nil] the breakdown field of an error or a refusal; a refusal outside
    #   FailureClass::REFUSALS isn't broken down
    def reason_field(line, refused, failed)
      if refused
        reason = line[:refused].to_s
        "#{REFUSAL_PREFIX}#{reason}" if FailureClass::REFUSALS.include?(reason)
      elsif failed
        "#{ERROR_PREFIX}#{FailureClass.for(line[:failure_class])}"
      end
    end

    def fields(breakdown)
      return FIELDS unless breakdown

      FIELDS + FailureClass::ERRORS.map { |code| "#{ERROR_PREFIX}#{code}" } + FailureClass::REFUSALS.map { |code| "#{REFUSAL_PREFIX}#{code}" }
    end

    # Puts one counter in the table: a plain field on the pair's hash (made on first use; a breakdown
    # read starts it with its two hashes), a failure class or refusal reason in the nested one.
    def store(table, task, provider, field, amount, breakdown)
      start = FIELDS.index_with(0)
      start = start.merge(error_classes: {}, refusals: {}) if breakdown
      pair = ((table[task] ||= {})[provider] ||= start)
      name = field.to_s
      if name.start_with?(ERROR_PREFIX) then pair[:error_classes][name.delete_prefix(ERROR_PREFIX)] = amount
      elsif name.start_with?(REFUSAL_PREFIX) then pair[:refusals][name.delete_prefix(REFUSAL_PREFIX)] = amount
      else pair[field] = amount
      end
    end

    def key(day, task, provider, field)
      "llm:usage:#{day.iso8601}:#{task}:#{provider}:#{field}"
    end
    private_class_method :increments, :reason_field, :fields, :store, :key
  end
end
