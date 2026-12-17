# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"

module KnowledgeConsolidationMeasure
  # The MEASURE_DIR folder, outside the repository (Guard checks): the resumable caches (LLM answers
  # and label vectors, one JSON line each) and, per run, the sample and label files. Everything here
  # may hold real fact text, so folders are 0700 and files 0600. The default MEASURE_DIR is a fixed
  # name in the shared temp dir, so a folder or a cache file found there is used only when it is the
  # user's own and private (a link, another owner or a group or other bit is refused), and files are
  # opened without following a link.
  #
  #   store = ScratchStore.new("/tmp/graph_mem_r4_measure")
  #   store.cached(:answers)                 # => { "<sha>" => { "t" => "[{\"id\": 7, ...}]", "p" => "ollama" } }
  #   store.remember(:answers, sha, { "t" => text, "p" => provider })
  #   store.write_tsv("facts.tsv", %w[id text], rows) # => the file's path
  class ScratchStore
    CACHES = { answers: "answers.jsonl", vectors: "vectors.jsonl" }.freeze
    DIR_REFUSAL = "refused: MEASURE_DIR and its folders must be your own and private (0700)"
    FILE_REFUSAL = "refused: MEASURE_DIR's cache files must be your own regular files and private (0600)"

    # @param dir [String] the folder (created when missing)
    # @param stamp [String] the run's folder name
    # @raise [Refused] when the folder or its cache folder is a link, another user's, or open to the group or others
    def initialize(dir, stamp: Time.now.utc.strftime("run-%Y%m%d-%H%M%S"))
      @dir = File.expand_path(dir)
      @stamp = stamp
      @caches = {}
      make_dir(@dir)
      make_dir(File.join(@dir, "cache"))
    end

    # @return [String]
    attr_reader :dir

    # @param name [Symbol] a CACHES key
    # @return [Hash{String => Object}] the cache's entries, read once (a line that isn't JSON is skipped)
    # @raise [Refused] when the cache file isn't the user's own private regular file
    def cached(name)
      @caches[name] ||= read_cache(cache_file(name))
    end

    # @param name [Symbol] a CACHES key
    # @param key [String]
    # @param value [Object] JSON-able
    # @return [void]
    # @raise [Refused] when the cache file isn't the user's own private regular file
    def remember(name, key, value)
      cached(name)[key] = value
      path = cache_file(name)
      check_file!(path)
      File.open(path, File::WRONLY | File::APPEND | File::CREAT | File::NOFOLLOW, 0o600) { |file| file.puts(JSON.generate("k" => key, "v" => value)) }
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
      File.open(path, File::WRONLY | File::TRUNC | File::CREAT | File::NOFOLLOW, 0o600) { |file| file.puts(lines) }
      path
    end

    # @param parts [Array<String>]
    # @return [String] a SHA-256 key for them
    def self.key(*parts) = Digest::SHA256.hexdigest(JSON.generate(parts))

    private

    def cache_file(name) = File.join(@dir, "cache", CACHES.fetch(name))

    def read_cache(path)
      entries = {}
      return entries unless check_file!(path)

      File.open(path, File::RDONLY | File::NOFOLLOW) { |file| file.each_line { |line| (record = parse(line)) && entries[record["k"]] = record["v"] } }
      entries
    end

    # mkdir_p sets the mode only on the folders it creates, so the folder is checked after it, as found.
    def make_dir(path)
      FileUtils.mkdir_p(path, mode: 0o700)
      raise Refused, DIR_REFUSAL unless own_and_private?(File.lstat(path), &:directory?)
    end

    # @return [Boolean] false when the file is missing; true when it is the user's own private regular file
    # @raise [Refused] otherwise (a link, a folder, another owner's, or open to the group or others)
    def check_file!(path)
      raise Refused, FILE_REFUSAL unless own_and_private?(File.lstat(path), &:file?)

      true
    rescue Errno::ENOENT
      false
    end

    # @yieldparam stat [File::Stat] the lstat
    # @yieldreturn [Boolean] the kind expected
    def own_and_private?(stat) = yield(stat) && stat.owned? && (stat.mode & 0o077).zero?

    def parse(line)
      record = JSON.parse(line)
      record.is_a?(Hash) && record.key?("k") ? record : nil
    rescue JSON::ParserError
      nil
    end
  end
end
