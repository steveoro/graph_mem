# frozen_string_literal: true

require "optparse"
require "tmpdir"
%w[config guard vocabulary prompts answer_parser scratch_store embedder asker graph_reader labeller label_reader pairs labels runner
   samples outline report_labels report_use report_bars report].each { |file| require_relative file }

module KnowledgeConsolidationMeasure
  # The command line of script/knowledge_consolidation/measure.rb: options, the guards (checked first),
  # then the run inside Guard.read_only, the counts on `out` and the files in MEASURE_DIR.
  #
  #   KnowledgeConsolidationMeasure::CLI.run(%w[--max-calls 60]) # => 0, 1 (failed) or 2 (refused)
  class CLI
    DEFAULT_MAX_CALLS = 300
    # Each LLM request's timeout in seconds: a batch of BATCH_SIZE facts often takes the cloud CLI about
    # the summary timeout (120 s by default), so the run takes a longer one. Not part of the answer cache key.
    DEFAULT_TIMEOUT = 300
    TIMEOUTS = (30..600)
    USAGE = <<~TEXT
      Usage: bin/rails runner script/knowledge_consolidation/measure.rb [options]
        --max-calls N                send at most N LLM requests (default #{DEFAULT_MAX_CALLS}); cached answers don't count
        --timeout SECONDS            each LLM request's timeout, #{TIMEOUTS.min} to #{TIMEOUTS.max} (default #{DEFAULT_TIMEOUT}); a rerun with
                                     another timeout still reads the cached answers
        --project NAME               measure this Project root only (reported as "own")
        --dry-llm                    send nothing: count the batches and estimate their tokens
        --no-embed                   no label embeddings: no theme maps by embedding
        --production-cloud-off IDS   the Project root ids production keeps off the cloud (comma-separated), when the
                                     copy's gate was switched on for them; the first measured gets the local probe
        --example-row ID             the review row of the plan's example pair (item 6 and the pairing bar)
        --set NAME=VALUE             set a threshold (as its environment variable does): #{Config::DEFAULTS.keys.join(', ')}
      MEASURE_DIR is the scratch folder for the caches and the samples (default: under the system temp dir).
    TEXT

    # @param argv [Array<String>]
    # @param out [IO] the counts
    # @param err [IO] refusals and failures
    # @param client [#generate, nil] the LLM client (Llm::Router.client(:judge) when nil)
    # @param embed [#call, nil, Symbol] text → vector; :default is EmbeddingService#embed
    # @return [Integer] the exit status
    def self.run(argv, out: $stdout, err: $stderr, client: nil, embed: :default)
      new(argv, out: out, err: err, client: client, embed: embed).run
    end

    def initialize(argv, out:, err:, client:, embed:)
      @argv = argv.dup
      @out = out
      @err = err
      @client = client
      @embed = embed
    end

    # @return [Integer]
    def run
      options = parse
      return 0 if options[:help]

      dir = ENV.fetch("MEASURE_DIR") { File.join(Dir.tmpdir, "graph_mem_r4_measure") }
      Guard.check!(env: Rails.env, database: Guard.database_name, measure_dir: dir, repo_root: Rails.root)
      config = Config.from(env: ENV, overrides: options[:set])
      raise Refused, "refused: the judge chain has no usable provider (try --dry-llm)" unless options[:dry_llm] || Llm::Router.usable?(:judge)

      measure(options, config, ScratchStore.new(dir))
      0
    rescue Refused, OptionParser::ParseError => e
      @err.puts(e.message)
      2
    rescue StandardError => e
      # Never the message: it may quote a statement or a name.
      @err.puts("failed: #{e.class} at #{e.backtrace.to_a.first(3).map { |line| line[/[^\/]+:\d+/] }.join(' < ')}")
      1
    end

    private

    def measure(options, config, store)
      embedder = Embedder.new(embed: embed_callable(options), store: store, model: EmbeddingConfig.resolved_config[:model])
      result, labels, samples = Guard.read_only do
        options[:cloud_chain] = Llm::Router.cloud_chain?(:judge)
        runner = Runner.new(config: config, options: options, client: @client || Llm::Router.client(:judge), embedder: embedder, store: store,
                            chain: AppSettings.llm_chain_judge, request_options: request_options(options))
        found = runner.call
        labels = Labels.new(result: found, config: config)
        [ found, labels, Samples.new(result: found, labels: labels, store: store) ]
      end
      Report.new(result: result, config: config, options: options, embedder: embedder, labels: labels, samples: samples, out: @out).print
      files = samples.write
      @out.puts
      @out.puts "Files (real text, in MEASURE_DIR: never commit them):"
      files.each { |path| @out.puts "  #{path}" }
    end

    def embed_callable(options)
      return nil if options[:no_embed]
      return @embed unless @embed == :default

      ->(text) { EmbeddingService.instance.embed(text) }
    end

    # `timeout:` is this request's: Ollama's read timeout, the agent CLI's own timeout (the bridge allows up to 600 s).
    def request_options(options)
      { num_ctx: SummarizationConfig.resolved_config[:num_ctx], num_predict: Asker::NUM_PREDICT, format: "json", timeout: options[:timeout] }
    end

    def parse
      options = { max_calls: DEFAULT_MAX_CALLS, timeout: DEFAULT_TIMEOUT, set: {} }
      parser = OptionParser.new do |opts|
        opts.on("--max-calls N", Integer) { |value| options[:max_calls] = value }
        opts.on("--timeout SECONDS", Integer) { |value| options[:timeout] = value }
        opts.on("--project NAME", String) { |value| options[:project] = value }
        opts.on("--dry-llm") { options[:dry_llm] = true }
        opts.on("--no-embed") { options[:no_embed] = true }
        opts.on("--production-cloud-off IDS", Array) { |values| options[:production_cloud_off] = values.map { |value| Integer(value.strip, 10) } }
        opts.on("--example-row ID", Integer) { |value| options[:example_row] = value }
        opts.on("--set NAME=VALUE", String) do |value|
          name, setting = value.split("=", 2)
          raise OptionParser::InvalidArgument, "--set #{name}" if setting.nil?

          options[:set][name.strip] = setting
        end
        opts.on("-h", "--help") do
          @out.puts(USAGE)
          options[:help] = true
        end
      end
      rest = parser.parse(@argv.reject { |arg| arg == "--" })
      raise OptionParser::InvalidArgument, rest.first unless rest.empty?
      raise OptionParser::InvalidArgument, "--max-calls must be 0 or more" if options[:max_calls].negative?
      raise OptionParser::InvalidArgument, "--timeout must be #{TIMEOUTS.min} to #{TIMEOUTS.max} seconds" unless TIMEOUTS.cover?(options[:timeout])

      options
    rescue ArgumentError # Integer() on an id given to --production-cloud-off
      raise OptionParser::InvalidArgument, "--production-cloud-off takes Project root ids"
    end
  end
end
