# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Prints the plan's items 1-10 (R4-0, "What it prints") and the inputs of its pass bars, as counts
  # only: no fact text, no learned label, no entity or project name. Projects are "own" (this
  # repository's) and "project 1..n"; the only words printed are graph_mem's own (the five seed themes
  # of item 8, the kinds, the failure classes).
  #
  #   Report.new(result: result, config: config, options: options, embedder: embedder, labels: labels, samples: samples, out: $stdout).print
  class Report
    include ReportLabels
    include ReportUse
    include ReportBars

    ITEMS = %i[projects per_fact fragmentation inheritance long_lists outdated contradictions lookup kinds calls bars].freeze

    # @param result [Runner::Result]
    # @param config [Config]
    # @param options [Hash]
    # @param embedder [Embedder]
    # @param labels [Labels]
    # @param samples [Samples] what the bars' samples are drawn from
    # @param out [IO]
    def initialize(result:, config:, options:, embedder:, labels:, samples:, out:)
      @result = result
      @runs = result.runs
      @config = config
      @options = options
      @embedder = embedder
      @labels = labels
      @samples = samples
      @out = out
      @answers = Hash.new { |hash, key| hash[key] = [] }
      result.labeller.answers.each_value { |answer| @answers[[ answer.project, answer.target ]] << answer }
    end

    # @return [void]
    def print
      header
      ITEMS.each_with_index do |item, index|
        @out.puts
        send(item, index + 1)
      end
    end

    # @param values [Array<Numeric>]
    # @return [Numeric, nil]
    def self.median(values) = percentile(values, 50)

    # @param values [Array<Numeric>]
    # @param share [Numeric] 0-100
    # @return [Numeric, nil] nearest rank
    def self.percentile(values, share)
      return nil if values.empty?

      sorted = values.sort
      sorted[[ ((share / 100.0) * sorted.size).ceil - 1, 0 ].max]
    end

    private

    def header
      asker = @result.asker
      @out.puts "R4-0 knowledge consolidation measuring run (labels): a dry run, nothing written, counts only"
      @out.puts "settings: #{@config.to_h.map { |name, value| "#{name}=#{name == 'LABEL_FRAME' ? frame_text(value) : value}" }.join(' ')}"
      @out.puts "llm (judge chain, cloud entry: #{yes(@options[:cloud_chain])}, timeout #{@options[:timeout]}s): " \
                "#{@options[:dry_llm] ? 'dry run, nothing sent' : "sent #{asker.calls} of at most #{@options[:max_calls]}"}; " \
                "stopped: #{asker.stop_reason || 'no'}; projects stopped after #{Asker::STOP_AFTER_FAILURES} failures in a row: #{asker.stopped.size}"
      @out.puts "llm errors: #{tally_text(asker.errors)}; failure codes: #{tally_text(asker.codes)}"
      @out.puts "embeddings: #{@embedder.enabled? || @embedder.requests.positive? ? 'on' : 'off'}; requests #{@embedder.requests}, " \
                "from cache #{@embedder.cached}, without a vector #{@embedder.missing}"
      @out.puts "projects: #{@runs.size} (#{@result.own ? 'own first' : 'own Project not found: none is labelled own'}); " \
                "kept off the cloud in production (--production-cloud-off): #{Array(@options[:production_cloud_off]).size}"
    end

    def frame_text(value) = value == Config::DEFAULTS["LABEL_FRAME"] ? "default" : "custom"

    def tally_text(tally) = tally.empty? ? "none" : tally.sort.map { |name, count| "#{name} #{count}" }.join(", ")

    # @return [Array<Labeller::Answer>] the run's answers for the target; for facts, the active ones only
    def answers(run, target)
      list = @answers[[ run.label, target ]]
      target == :fact ? list.select { |answer| run.data.facts[answer.id]&.active } : list
    end

    def stats(run, type) = @result.asker.stats[[ run.label, type ]]

    def batches(count) = (count.to_f / Config::BATCH_SIZE).ceil

    def percent(part, whole) = whole.zero? ? 0.0 : (100.0 * part / whole).round(1)

    def yes(value) = value ? "yes" : "no"

    def title(number, text) = @out.puts("#{number}. #{text}")

    # Columns two spaces apart at least; an empty cell prints as "-".
    def table(headers, rows)
      cells = [ headers, *rows ].map { |row| row.map { |cell| cell.nil? || cell.to_s.empty? ? "-" : cell.to_s } }
      widths = headers.each_index.map { |index| cells.map { |row| row[index].to_s.length }.max }
      cells.each { |row| @out.puts("  #{row.each_with_index.map { |cell, index| cell.ljust(widths[index]) }.join('  ').rstrip}") }
      @out.puts "  (none)" if rows.empty?
    end
  end
end
