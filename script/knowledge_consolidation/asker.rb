# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Sends one batch's prompt through the given client (Llm::Router.client(:judge) in a real run, so the
  # copy's chain, cloud gate and anonymizer apply), with the resumable answer cache, the --max-calls
  # cap and --dry-llm (nothing sent: the batch is only counted). The plan's stop after
  # STOP_AFTER_FAILURES batches in a row with no usable answer is per project: the rest of that project
  # is skipped, and the next project starts afresh. A batch with no usable answer isn't cached, so a
  # rerun asks it again. Each failure is counted by class, and each usable answer by the kind of
  # provider that gave it (the chain's cloud entry, or the local model).
  #
  #   asker = Asker.new(client: Llm::Router.client(:judge), store: store, max_calls: 300, dry: false, chain: "devin,ollama")
  #   asker.start("own")
  #   parsed = asker.ask(prompt, [ "own", :facts ]) { |text| AnswerParser.parse(text, ids, vocabulary: v, config: c) }
  #   asker.stats[[ "own", :facts ]].empty # => 0
  class Asker
    STOP_AFTER_FAILURES = 3
    NUM_PREDICT = 2_048
    # Part of every cache key: answers to an earlier prompt (the topic tree's, or labels-1's six kinds)
    # are never read.
    PROMPT_VERSION = "labels-2"
    # Why a sent batch had no usable answer. `unavailable` is no answer at all: Ollama reports its
    # timeouts so (it has no class of its own), the bridge its unreachable host.
    FAILURES = %i[empty parse refused timeout unavailable other].freeze
    UNAVAILABLE = [ Llm::ChainRun::LOCAL_OUTAGE, Llm::BridgeClient::UNREACHABLE ].freeze
    REFUSED = (Llm::CloudCall::REFUSALS + [ Llm::ChainRun::INLINE_SKIPPED ]).freeze
    # The kind of provider a usable answer came from.
    PROVIDERS = %i[cloud local unknown].freeze

    # Counts per tag (a project label and a batch type: :facts, :entities or :probe).
    Stats = Struct.new(:batches, :sent, :cached, :not_asked, :answered, :failed, :entries, :est_in_tokens, :est_out_tokens,
                       *FAILURES, *PROVIDERS) do
      def self.zero = new(*Array.new(members.size, 0))
    end

    # @return [Hash{Array => Stats}]
    attr_reader :stats

    # @return [Integer] requests sent
    attr_reader :calls

    # @return [Hash{String => Integer}] exceptions raised by the client, by class name (never the message)
    attr_reader :errors

    # @return [Hash{String => Integer}] the failed results' error codes (Llm::FailureClass: never a message)
    attr_reader :codes

    # @return [Set<String>] the projects stopped after STOP_AFTER_FAILURES failures in a row
    attr_reader :stopped

    # @param client [#generate] `generate(prompt, style:, options:)` → `{ ok:, text:, error:, provider: }`
    # @param store [ScratchStore]
    # @param max_calls [Integer] requests at most
    # @param dry [Boolean] --dry-llm
    # @param chain [String] the judge chain's setting, part of the cache key
    # @param options [Hash] the request options
    def initialize(client:, store:, max_calls:, dry:, chain:, options: { num_predict: NUM_PREDICT, format: "json" })
      @client = client
      @store = store
      @max_calls = max_calls
      @dry = dry
      @chain = chain.to_s
      @options = options
      @stats = Hash.new { |hash, tag| hash[tag] = Stats.zero }
      @calls = 0
      @errors = Hash.new(0)
      @codes = Hash.new(0)
      @stopped = Set.new
      @project = nil
      @in_row = 0
    end

    # Starts a project: its own count of failures in a row.
    #
    # @param project [String]
    # @return [void]
    def start(project)
      @project = project
      @in_row = 0
    end

    # @return [Symbol, nil] :cap once --max-calls requests went out; nil before
    def stop_reason = @calls >= @max_calls ? :cap : nil

    # @param project [String]
    # @return [String] complete, failures (some batches failed), stopped (STOP_AFTER_FAILURES in a row:
    #   the rest skipped), cap (--max-calls reached) or dry (--dry-llm)
    def status(project)
      list = %i[facts entities].map { |type| @stats[[ project, type ]] }
      return "stopped" if @stopped.include?(project)
      return @dry ? "dry" : "cap" if list.sum(&:not_asked).positive?

      list.sum(&:failed).positive? ? "failures" : "complete"
    end

    # @param prompt [Llm::Prompt]
    # @param tag [Array] the stats key: [project, type]
    # @param route [Symbol] :chain, or :local for the local probe (its own cache entries, never stopped by the project's failures)
    # @yieldparam text [String] an answer
    # @yieldreturn [AnswerParser::Parsed, nil]
    # @return [AnswerParser::Parsed, nil] the usable parse; nil when not asked, failed or dry
    def ask(prompt, tag, route: :chain, &parse)
      stats = @stats[tag]
      text = prompt.to_s
      stats.batches += 1
      stats.est_in_tokens += estimate(text)
      key = ScratchStore.key("answer", PROMPT_VERSION, @chain, route.to_s, text) # not the request options: a longer timeout reads the cache
      cached = from_cache(key, stats, &parse)
      return cached if cached
      return not_asked(stats) if @dry || stop_reason || (route == :chain && @stopped.include?(@project))

      request(prompt, key, stats, route, &parse)
    end

    # @param text [String]
    # @return [Integer] TokenBudget's estimate
    def estimate(text) = (text.to_s.length.to_f / TokenBudget::CHARS_PER_TOKEN).ceil

    private

    def from_cache(key, stats)
      value = @store.cached(:answers)[key]
      return nil unless value.is_a?(Hash)

      parsed = yield(value["t"].to_s)
      return nil unless parsed&.usable?

      stats.cached += 1
      answered(stats, parsed, value["t"], value["p"])
    end

    def not_asked(stats)
      stats.not_asked += 1
      nil
    end

    def request(prompt, key, stats, route, &parse)
      @calls += 1
      stats.sent += 1
      result = @client.generate(prompt, style: "concise", options: @options)
      failure = failure_of(result)
      return failed(stats, failure, route) if failure

      text = result[:text].to_s
      parsed = parse.call(text)
      return failed(stats, parsed.nil? ? :parse : :empty, route) unless parsed&.usable?

      @store.remember(:answers, key, { "t" => text, "p" => result[:provider].to_s })
      @in_row = 0 if route == :chain
      answered(stats, parsed, text, result[:provider])
    rescue StandardError => e
      @errors[e.class.name] += 1
      failed(stats, e.class.name.include?("Timeout") ? :timeout : :other, route)
    end

    # @return [Symbol, nil] the failure class of a result that holds no answer to parse
    def failure_of(result)
      return :other unless result.is_a?(Hash)

      unless result[:ok]
        error = result[:error].to_s
        @codes[Llm::FailureClass.for(error)] += 1
        return :refused if REFUSED.include?(error)
        return :timeout if error.include?("timeout")

        return UNAVAILABLE.include?(error) ? :unavailable : :other
      end
      result[:text].to_s.strip.empty? ? :empty : nil
    end

    def answered(stats, parsed, text, provider)
      stats.answered += 1
      stats.entries += parsed.entries.size
      stats.est_out_tokens += estimate(text)
      stats[provider_kind(provider)] += 1
      parsed
    end

    def failed(stats, failure, route)
      stats.failed += 1
      stats[failure] += 1
      if route == :chain
        @in_row += 1
        @stopped << @project if @in_row >= STOP_AFTER_FAILURES
      end
      nil
    end

    # @return [Symbol] :cloud or :local by the registry's provider of that name; :unknown otherwise
    def provider_kind(name)
      return :unknown if name.to_s.empty?

      Llm::Registry.fetch(name).cloud? ? :cloud : :local
    rescue KeyError
      :unknown
    end
  end
end
