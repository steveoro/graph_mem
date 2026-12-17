# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"

module KnowledgeConsolidationMeasure
  # The MEASURE_DIR folder, outside the repository (Guard checks): the resumable caches (LLM answers
  # and label vectors, one JSON line each) and, per run, the sample and label files. Everything here
  # may hold real fact text, so folders are 0700 and files 0600.
  #
  #   store = ScratchStore.new("/tmp/graph_mem_r4_measure")
  #   store.cached(:answers)                 # => { "<sha>" => { "t" => "[{\"id\": 7, ...}]", "p" => "ollama" } }
  #   store.remember(:answers, sha, { "t" => text, "p" => provider })
  #   store.write_tsv("facts.tsv", %w[id text], rows) # => the file's path
  class ScratchStore
    CACHES = { answers: "answers.jsonl", vectors: "vectors.jsonl" }.freeze

    # @param dir [String] the folder (created when missing)
    # @param stamp [String] the run's folder name
    def initialize(dir, stamp: Time.now.utc.strftime("run-%Y%m%d-%H%M%S"))
      @dir = File.expand_path(dir)
      @stamp = stamp
      @caches = {}
      make_dir(File.join(@dir, "cache"))
    end

    # @return [String]
    attr_reader :dir

    # @param name [Symbol] a CACHES key
    # @return [Hash{String => Object}] the cache's entries, read once (a line that isn't JSON is skipped)
    def cached(name)
      @caches[name] ||= begin
        path = cache_file(name)
        entries = {}
        File.foreach(path) { |line| (record = parse(line)) && entries[record["k"]] = record["v"] } if File.exist?(path)
        entries
      end
    end

    # @param name [Symbol] a CACHES key
    # @param key [String]
    # @param value [Object] JSON-able
    # @return [void]
    def remember(name, key, value)
      cached(name)[key] = value
      path = cache_file(name)
      File.open(path, File::WRONLY | File::APPEND | File::CREAT, 0o600) { |file| file.puts(JSON.generate("k" => key, "v" => value)) }
    end

    # @param name [String] a file name
    # @param header [Array<String>]
    # @param rows [Array<Array>] cells, tabs and line breaks turned into spaces
    # @return [String] the written file's path
    def write_tsv(name, header, rows)
      folder = File.join(@dir, @stamp)
      make_dir(folder)
      path = File.join(folder, name)
      lines = [ header, *rows ].map { |cells| cells.map { |cell| cell.to_s.gsub(/[\t\r\n]+/, " ") }.join("\t") }
      File.open(path, File::WRONLY | File::TRUNC | File::CREAT, 0o600) { |file| file.puts(lines) }
      path
    end

    # @param parts [Array<String>]
    # @return [String] a SHA-256 key for them
    def self.key(*parts) = Digest::SHA256.hexdigest(JSON.generate(parts))

    private

    def cache_file(name) = File.join(@dir, "cache", CACHES.fetch(name))

    def make_dir(path)
      FileUtils.mkdir_p(path, mode: 0o700)
    end

    def parse(line)
      record = JSON.parse(line)
      record.is_a?(Hash) && record.key?("k") ? record : nil
    rescue JSON::ParserError
      nil
    end
  end
end
