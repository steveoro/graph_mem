# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Sends one batch's prompt through the given client (Llm::Router.client(:judge) in a real run, so the
  # copy's chain, cloud gate and anonymizer apply), with the resumable answer cache, the --max-calls
  # cap, --dry-llm (nothing sent: the batch is only counted) and the plan's stop after
  # STOP_AFTER_FAILURES batches in a row with no usable answer. A batch is asked once per run: one
  # with no usable answer is a failure and isn't cached, so a rerun asks it again.
  #
  #   asker = Asker.new(client: Llm::Router.client(:judge), store: store, max_calls: 300, dry: false, chain: "ollama")
  #   parsed = asker.ask(prompt, [ "own", :path ]) { |text| AnswerParser.parse(text, ids, mode: :path, depth: 5) }
  #   asker.stats[[ "own", :path ]].failed # => 0
  class Asker
    STOP_AFTER_FAILURES = 3
    NUM_PREDICT = 2_048

    # Counts per tag (a project label and a batch type).
    Stats = Struct.new(:batches, :asked, :cached, :failed, :not_asked, :answered, :est_in_tokens, :est_out_tokens) do
      def self.zero = new(0, 0, 0, 0, 0, 0, 0, 0)
    end

    # @return [Hash{Array => Stats}]
    attr_reader :stats

    # @return [Integer] requests sent
    attr_reader :calls

    # @return [Hash{String => Integer}] exceptions raised by the client, by class name (never the message)
    attr_reader :errors

    # @param client [#generate] `generate(prompt, style:, options:)` → `{ ok:, text: }`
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
      @failures_in_row = 0
      @errors = Hash.new(0)
    end

    # @return [Symbol, nil] :cap or :llm_unavailable once no more requests go out; nil before
    def stop_reason
      return :cap if @calls >= @max_calls
      return :llm_unavailable if @failures_in_row >= STOP_AFTER_FAILURES

      nil
    end

    # @param prompt [Llm::Prompt]
    # @param tag [Array] the stats key
    # @yieldparam text [String] an answer
    # @yieldreturn [AnswerParser::Parsed, nil]
    # @return [AnswerParser::Parsed, nil] the usable parse; nil when not asked, failed or dry
    def ask(prompt, tag, &parse)
      stats = @stats[tag]
      text = prompt.to_s
      stats.batches += 1
      stats.est_in_tokens += estimate(text)
      key = ScratchStore.key("answer", @chain, text)
      cached = from_cache(key, stats, &parse)
      return cached if cached
      return not_asked(stats) if @dry || stop_reason

      request(prompt, key, stats, &parse)
    end

    # @param text [String]
    # @return [Integer] TokenBudget's estimate
    def estimate(text) = (text.to_s.length.to_f / TokenBudget::CHARS_PER_TOKEN).ceil

    private

    def from_cache(key, stats)
      text = @store.cached(:answers)[key]
      parsed = text && yield(text)
      return nil unless parsed&.usable?

      stats.cached += 1
      stats.est_out_tokens += estimate(text)
      parsed
    end

    def not_asked(stats)
      stats.not_asked += 1
      nil
    end

    def request(prompt, key, stats)
      @calls += 1
      stats.asked += 1
      result = @client.generate(prompt, style: "concise", options: @options)
      text = result.is_a?(Hash) && result[:ok] ? result[:text].to_s : nil
      parsed = text && yield(text)
      return failure(stats) unless parsed&.usable?

      @store.remember(:answers, key, text)
      @failures_in_row = 0
      stats.est_out_tokens += estimate(text)
      parsed
    rescue StandardError => e
      @errors[e.class.name] += 1
      failure(stats)
    end

    def failure(stats)
      stats.failed += 1
      @failures_in_row += 1
      nil
    end
  end
end
