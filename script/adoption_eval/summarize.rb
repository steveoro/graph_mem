# frozen_string_literal: true

# Summarizes auto-adoption eval logs into counts (docs/plans/done/auto-adoption-tests.md §1 and §5).
#
#   ruby script/adoption_eval/summarize.rb ~/adoption-eval/logs/*.jsonl [--csv]
#
# Each log is one headless session named <arm>-<task>-<run>.jsonl: Claude Code stream-json
# (`claude -p --output-format stream-json --verbose`) or, best effort, the Cursor CLI stream.
# Prints one row per arm (task "all") and per arm and task. Read-only: it writes nothing, makes no
# network call and needs no Rails. It never prints prompts, tool inputs or results: only counts.
# The last columns count what a session did with topic labels (TopicUse).
# Plain Ruby (stdlib only).
require "json"
require "optparse"

module AdoptionEval
  GRAPH_MEM = /\Amcp__graph_mem__/
  EDIT_TOOLS = %w[Edit Write MultiEdit NotebookEdit].freeze
  WRITE_TOOLS = %w[graph_write graph_edit graph_delete].freeze
  # graph_mem tool names a ToolSearch query may mention ("search" and "summarize" alone are too common).
  GM_WORDS = /graph[_-]mem|\b(get_context|set_context|get_entities|traverse_graph|find_shortest_path|rank_observations|graph_write|graph_edit|graph_delete)\b/
  WRITE_WORDS = /(?<![a-z])graph_(write|edit|delete)(?![a-z])/
  # A result that ended on the account's usage or rate limit: the session didn't run its course.
  LIMIT_WORDS = /usage limit|rate limit|rate_limit|limit reached|hit your .{0,24}limit|too many requests|overloaded/i
  COLUMNS = %w[arm task n adopted ctx_before_edit median_first_gm_turn mean_gm_calls skill_used toolsearch_gm
               persist_attempts hook_fired median_turns median_tokens median_cost
               topic_loads topic_before_edit hub_before_edit topic_writes topic_lookups topic_folds fix_links].freeze

  NAME = /\A(?<arm>.+)-(?<task>[^-]+)-(?<run>[^-]+)\.jsonl\z/

  # What one Claude Code session did with topic labels (docs/plans/done/knowledge-consolidation-plan.md, R4-3c): the inputs and
  # answers of its graph_mem calls, read only to count them. "Before the edit" is before the session's first one.
  class TopicUse
    # The topic tasks' Conventions entity (topic_fixture.rb).
    HUB = "SynthApp Conventions"

    def initialize
      @names = {} # get_entities and graph_write calls still without an answer, by call id: [ name, before the edit ]
      @edited = false
      @hub = false
      @counts = Hash.new(0)
    end

    # @return [void]
    def edit = @edited = true

    # @param name [String] a graph_mem tool, without its prefix
    # @param input [Hash]
    # @param id [String, nil] the call's id, which its result names
    # @return [void]
    def call(name, input, id)
      @names[id] = [ name, !@edited ] if id
      @counts[:topic_loads] += 1 if !@edited && %w[get_entities search].include?(name) && given?(input["topics"])
      @counts[:topic_lookups] += 1 if name == "search" && input["list_topics"] == true
      return unless name == "graph_write"

      facts = new_facts(input)
      @counts[:topic_writes] += facts.count { |fact| given?(fact["topics"]) }
      @counts[:fix_links] += facts.count { |fact| given?(fact["fixes"]) }
    end

    # @param id [String] the call it answers
    # @param answer [Hash] the tool's answer
    # @return [void]
    def result(id, answer)
      name, before = @names.delete(id)
      case name
      when "get_entities" then @hub ||= before && hashes(answer["entities"]).any? { |entity| entity["name"] == HUB }
      when "graph_write"
        written = hashes(hashes(answer["results"]).map { |row| row["result"] })
        @counts[:topic_folds] += written.sum { |fact| hashes(fact["topics_mapped"]).size }
        @counts[:topic_drops] += written.sum { |fact| hashes(fact["topics_dropped"]).size }
      end
    end

    # @return [Hash{Symbol=>Object}] counts, and for the two "before the edit" ones true or false
    def metrics
      %i[topic_loads topic_writes topic_lookups topic_folds topic_drops fix_links].to_h { |key| [ key, @counts[key] ] }
        .merge(topic_before_edit: @counts[:topic_loads].positive?, hub_before_edit: @hub)
    end

    private

    # The facts a graph_write call creates: its typed operations, and the compatibility array.
    def new_facts(input)
      hashes(input["operations"]).select { |operation| operation["type"].to_s.downcase.include?("observation") } + hashes(input["observations"])
    end

    def given?(value) = value.is_a?(Array) && value.any?

    def hashes(value) = value.is_a?(Array) ? value.grep(Hash) : []
  end

  # One session's metrics, from its JSONL events in order.
  class Session
    attr_reader :arm, :task, :malformed

    # @param path [String] a log named <arm>-<task>-<run>.jsonl
    # @return [Session, nil] nil when the name doesn't fit
    def self.from_file(path)
      match = File.basename(path).match(NAME)
      match && new(match[:arm], match[:task], File.foreach(path))
    end

    # @param arm [String]
    # @param task [String]
    # @param lines [Enumerable<String>] the log's lines
    def initialize(arm, task, lines)
      @arm = arm
      @task = task
      @malformed = 0
      @calls = [] # [message index, tool name] in stream order, graph_mem and edits only
      @messages = []
      @writes = {} # write-tool calls by call id, denied or not
      @flags = Hash.new(false)
      @cursor_calls = {}
      @topics = TopicUse.new
      lines.each { |line| read(line) }
    end

    # @return [Hash{Symbol=>Object}] the per-session metrics (nil for n/a)
    def metrics
      edit_at = @calls.index { |(_, kind)| kind == :edit }
      before = edit_at ? @calls.first(edit_at) : @calls
      first_gm = @calls.find { |(_, kind)| kind.is_a?(String) }
      { adopted: before.any? { |(_, kind)| kind.is_a?(String) },
        ctx_before_edit: before.any? { |(_, kind)| kind == "get_context" },
        first_gm_turn: first_gm && (first_gm[0] + 1),
        gm_calls: @calls.count { |(_, kind)| kind.is_a?(String) },
        skill_used: @flags[:skill], toolsearch_gm: @flags[:toolsearch], hook_fired: @flags[:hook],
        persist_attempts: @writes.size,
        turns: @result&.dig("num_turns"), tokens: tokens, cost: @result&.dig("total_cost_usd"),
        write_search: @flags[:write_search], complete: !@result.nil?, limited: limited?,
        capped: @result&.dig("subtype") == "error_max_turns", **@topics.metrics }
    end

    private

    def read(line)
      return if line.strip.empty?

      event = JSON.parse(line)
      raise JSON::ParserError, "not an object" unless event.is_a?(Hash)

      dispatch(event)
    rescue JSON::ParserError
      @malformed += 1
    end

    def dispatch(event)
      case event["type"]
      when "assistant" then assistant(event)
      when "user" then tool_results(event)
      when "tool_call" then event["subtype"] == "started" ? cursor_call(event) : cursor_done(event)
      when "result" then result(event)
      when "rate_limit_event" then @flags[:rejected] = event.dig("rate_limit_info", "status") == "rejected" # the last event wins
      end
      hook(event) if event["type"] == "system" && event["subtype"].to_s.start_with?("hook")
      deny(event["tool_use_id"], event["tool_name"]) if [ event["type"], event["subtype"] ].include?("permission_denied")
    end

    # Claude Code splits one message across events with the same message id.
    def message_index(id)
      @messages << (id || "event-#{@messages.size}") unless id && @messages.include?(id)
      @messages.index(id) || (@messages.size - 1)
    end

    def assistant(event)
      message = event["message"] || {}
      index = message_index(message["id"])
      Array(message["content"]).each do |block|
        next unless block.is_a?(Hash) && block["type"] == "tool_use"

        tool(index, block["name"].to_s, block["input"].is_a?(Hash) ? block["input"] : {}, block["id"])
      end
    end

    def tool(index, name, input, id = nil)
      if name.match?(GRAPH_MEM)
        gm_call(index, name.sub(GRAPH_MEM, ""), id)
        @topics.call(name.sub(GRAPH_MEM, ""), input, id)
      elsif EDIT_TOOLS.include?(name)
        @calls << [ index, :edit ]
        @topics.edit
      elsif name == "Skill" then @flags[:skill] ||= input.values.grep(String).any? { |value| value.include?("graph-mem-mcp-toolset") }
      elsif name == "ToolSearch" then toolsearch(input.values.grep(String))
      end
    end

    # A `user` event with a tool's result: the answer as an object in tool_use_result.structuredContent, else as JSON in
    # the result's text (a long one may be cut, and then parses as nothing).
    def tool_results(event)
      message, whole = event.values_at("message", "tool_use_result")
      content = message["content"] if message.is_a?(Hash)
      results = content.is_a?(Array) ? content.select { |block| block.is_a?(Hash) && block["type"] == "tool_result" } : []
      structured = whole["structuredContent"] if whole.is_a?(Hash) && results.one?
      results.each do |block|
        answer = structured.is_a?(Hash) ? structured : parsed(block["content"])
        @topics.result(block["tool_use_id"], answer) if answer.is_a?(Hash)
      end
    end

    def parsed(content)
      content = content.grep(Hash).map { |block| block["text"] }.join if content.is_a?(Array)
      JSON.parse(content.to_s)
    rescue JSON::ParserError
      nil
    end

    def toolsearch(queries)
      @flags[:toolsearch] ||= queries.any? { |value| value.match?(GM_WORDS) }
      @flags[:write_search] ||= queries.any? { |value| value.match?(WRITE_WORDS) }
    end

    # The result ended on a usage or rate limit (its text is matched, never printed).
    # As Claude Code 2.1.328 ends a session on the plan's limit (seen 2026-11-19): a rate_limit_event
    # with status "rejected", then an error result with api_error_status 429 and the text "You've hit
    # your 5-hour limit …" (subtype stays "success", 0 tokens). Any one of the three signs counts.
    def limited?
      return false unless @result && @result["is_error"]
      return true if @flags[:rejected] || @result["api_error_status"].to_i == 429

      @result.values_at("result", "subtype", "error", "api_error_type").any? { |value| value.to_s.match?(LIMIT_WORDS) }
    end

    # Cursor CLI (agent -p --output-format stream-json, checked on 2026.11.19): each tool_call event holds
    # one <kind>ToolCall object next to toolCallId and timings. An MCP call names its server in
    # args.providerIdentifier (args.name is "<server>-<tool>"); getMcpToolsToolCall is Cursor's tool
    # lookup; editToolCall changes a file. Names only: arguments and results are never read.
    def cursor_call(event)
      kind, call = cursor_tool(event)
      return unless kind

      index = @messages.size.zero? ? message_index(nil) : @messages.size - 1
      case kind
      when "mcpToolCall"
        name = cursor_gm_tool(call["args"] || {})
        gm_call(index, name, event["tool_call"]["toolCallId"]) if name
        @cursor_calls[event["tool_call"]["toolCallId"]] = name if name
      when "getMcpToolsToolCall" then toolsearch(cursor_lookup(call["args"] || {}))
      when /\A(edit|write|delete)ToolCall\z/ then @calls << [ index, :edit ]
      end
    end

    # A completed call refused by the permissions (permissionDenied, or rejected for an MCP tool).
    def cursor_done(event)
      _kind, call = cursor_tool(event)
      result = call.is_a?(Hash) ? call["result"] : nil
      return unless result.is_a?(Hash) && (result.key?("permissionDenied") || result.key?("rejected"))

      id = event.dig("tool_call", "toolCallId")
      deny(id, "mcp__graph_mem__#{@cursor_calls[id]}") if @cursor_calls.key?(id)
    end

    def cursor_tool(event)
      tool_call = event["tool_call"]
      return unless tool_call.is_a?(Hash)

      tool_call.find { |key, value| key.end_with?("ToolCall") && value.is_a?(Hash) }
    end

    def cursor_gm_tool(args)
      server = args["providerIdentifier"] || args["serverIdentifier"] || args["name"].to_s.split("-").first
      return unless server.to_s.include?("graph_mem")

      (args["toolName"] || args["name"].to_s.split("-", 2).last).to_s
    end

    def cursor_lookup(args)
      args.values_at("server", "toolName").grep(String).then { |values| values.include?("graph_mem") ? values + [ "graph_mem" ] : values }
    end

    def hook(event)
      return unless "#{event['hook_event']} #{event['hook_name']}".include?("SessionStart")

      @flags[:hook] ||= %w[hook_name command stdout output].any? { |key| event[key].to_s.include?("graph_mem") }
    end

    # A graph_mem call, by tool name without the prefix; +id+ is its tool-use or tool-call id.
    def gm_call(index, name, id)
      @calls << [ index, name ]
      persist_attempt(id, name)
    end

    # A persist attempt: a write tool's call counts once per call id, whether a permission rule denied
    # it or it went through (an allow rule outside the eval's flags lets it reach the server).
    def persist_attempt(id, name)
      @writes[id || "write-#{@writes.size}"] = true if WRITE_TOOLS.include?(name)
    end

    def deny(id, name)
      persist_attempt(id, name.to_s.sub(GRAPH_MEM, "")) if name
    end

    def result(event)
      @result = event
      Array(event["permission_denials"]).each { |denial| deny(denial["tool_use_id"], denial["tool_name"]) if denial.is_a?(Hash) }
    end

    def tokens
      usage = @result&.dig("usage")
      return unless usage.is_a?(Hash)

      # Claude Code's snake_case keys, or the Cursor CLI's camelCase ones.
      %w[input_tokens output_tokens cache_creation_input_tokens cache_read_input_tokens
         inputTokens outputTokens cacheWriteTokens cacheReadTokens].sum { |key| usage[key].to_i }
    end
  end

  # The table: one row per arm (task "all"), then one per arm and task.
  class Report
    # @param sessions [Array<Session>]
    def initialize(sessions)
      @sessions = sessions
    end

    # @return [Array<Array<String>>] the rows, COLUMNS first
    def rows(csv: false)
      groups = @sessions.group_by(&:arm).sort.flat_map do |arm, list|
        [ [ arm, "all", list ] ] + list.group_by(&:task).sort.map { |task, part| [ arm, task, part ] }
      end
      [ COLUMNS ] + groups.map { |arm, task, list| row(arm, task, list.map(&:metrics), csv) }
    end

    private

    def row(arm, task, metrics, csv)
      n = metrics.size
      rate = ->(key) { count = metrics.count { |m| m[key] }; csv ? count.to_s : "#{count}/#{n}" }
      sum = ->(key) { metrics.sum { |m| m[key] }.to_s }
      [ arm, task, n.to_s, rate.(:adopted), rate.(:ctx_before_edit), median(metrics.map { |m| m[:first_gm_turn] }),
        format("%.1f", metrics.sum { |m| m[:gm_calls] }.fdiv(n)), rate.(:skill_used), rate.(:toolsearch_gm),
        sum.(:persist_attempts), rate.(:hook_fired), median(metrics.map { |m| m[:turns] }),
        median(metrics.map { |m| m[:tokens] }, "%.0f"), median(metrics.map { |m| m[:cost] }, "%.4f"),
        sum.(:topic_loads), rate.(:topic_before_edit), rate.(:hub_before_edit), sum.(:topic_writes), sum.(:topic_lookups),
        sum.(:topic_folds), sum.(:fix_links) ]
    end

    def median(values, pattern = "%g")
      sorted = values.compact.sort
      return "n/a" if sorted.empty?

      middle = sorted.size / 2
      format(pattern, sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]).fdiv(2))
    end
  end

  # @param paths [Array<String>] the log files
  # @param csv [Boolean]
  # @return [String] the table and a counts-only footer
  def self.summarize(paths, csv: false)
    named = paths.map { |path| [ path, Session.from_file(path) ] }
    sessions = named.map(&:last).compact
    rows = Report.new(sessions).rows(csv: csv)
    table = csv ? rows.map { |row| row.join(",") } : align(rows)
    footer = "#{sessions.size} sessions, #{sessions.sum(&:malformed)} malformed lines skipped, " \
             "#{named.count { |_, session| session.nil? }} files skipped (not <arm>-<task>-<run>.jsonl)"
    (table + [ (csv ? "# " : "") + footer ]).join("\n")
  end

  def self.align(rows)
    widths = rows.transpose.map { |column| column.map(&:length).max }
    rows.map { |row| row.each_with_index.map { |cell, i| cell.ljust(widths[i]) }.join("  ").rstrip }
  end
end

if $PROGRAM_NAME == __FILE__
  csv = false
  parser = OptionParser.new do |opts|
    opts.banner = "Usage: ruby script/adoption_eval/summarize.rb LOG.jsonl... [--csv]"
    opts.on("--csv", "Comma-separated output") { csv = true }
  end
  parser.parse!(ARGV)
  abort(parser.to_s) if ARGV.empty?
  puts AdoptionEval.summarize(ARGV, csv: csv)
end
