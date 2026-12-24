# frozen_string_literal: true

require_relative "../../lib/graph_mem/mcp_output_schemas"

class ApplicationTool
  include GraphMem::McpSchema::ToolApi

  COMPACTION_VALVE_TOOLS = ToolMutationPolicy::COMPACTION_VALVE_TOOLS
  MCP_CLIENT_HEADER = "x-mcp-client"
  MCP_PROFILE_NAMES = GraphMem::McpProfile::NAMES
  MCP_ANNOTATION_KEYS = %i[read_only_hint destructive_hint idempotent_hint open_world_hint].freeze
  MAX_TITLE_LENGTH = 40
  # D-7: the longest `query` the four query tools (search, get_entities, rank_observations,
  # summarize) accept. Advertised as `maxLength` (`max_size?: MAX_QUERY_LENGTH` in their arguments)
  # and enforced before any query work; a longer query is refused, never truncated.
  MAX_QUERY_LENGTH = 2_048
  QUERY_TOO_LONG = "Query is too long (max #{MAX_QUERY_LENGTH} characters).".freeze

  class << self
    def input_schema_to_json
      super || { type: "object", properties: {}, required: [] }
    end

    def output_schema_to_json
      super || GraphMem::McpOutputSchemas.for(tool_name)
    end

    def mcp_metadata(profiles:, advertised: true, **hints)
      normalized_profiles = Array(profiles).map(&:to_sym).uniq
      unknown_profiles = normalized_profiles - MCP_PROFILE_NAMES
      raise ArgumentError, "Unknown MCP profiles: #{unknown_profiles.join(', ')}" if unknown_profiles.any?
      raise ArgumentError, "At least one MCP profile is required" if normalized_profiles.empty?
      raise ArgumentError, "MCP advertised flag must be boolean" unless advertised.in?([ true, false ])

      missing_hints = MCP_ANNOTATION_KEYS - hints.keys
      unknown_hints = hints.keys - MCP_ANNOTATION_KEYS
      if missing_hints.any? || unknown_hints.any?
        raise ArgumentError,
              "MCP annotations must contain exactly #{MCP_ANNOTATION_KEYS.join(', ')}"
      end
      raise ArgumentError, "MCP annotation values must be boolean" unless hints.values.all? { |value| value.in?([ true, false ]) }

      @mcp_profiles = normalized_profiles.freeze
      @mcp_advertised = advertised
      annotations(hints.freeze)
    end

    # Sets (with a value) or returns the tool's human-readable name, advertised as `title` in
    # tools/list: short Title Case, at most MAX_TITLE_LENGTH characters, no trailing period. Routing
    # ("use when …") stays in the description.
    #
    #   title "Search Graph"
    #
    # @param value [String, nil]
    # @return [String, nil]
    # @raise [ArgumentError] when the value is blank, too long or ends with a period
    def title(value = nil)
      return @title if value.nil?
      raise ArgumentError, "MCP title must be 1-#{MAX_TITLE_LENGTH} characters without a trailing period" \
        if value.strip.empty? || value.length > MAX_TITLE_LENGTH || value.end_with?(".")

      @title = value.dup.freeze
    end

    # Sets (with a value) or returns the ui:// view (MCP Apps, 1.87.0) a host renders for this
    # tool's calls, advertised as `_meta.ui.resourceUri` in tools/list only on a server that
    # registers that view. Empty by default; traverse_graph and find_shortest_path set it.
    #
    #   mcp_ui_view GraphMem::McpApps::Views::GRAPH_URI
    #
    # @param uri [String, nil]
    # @return [String, nil]
    # @raise [ArgumentError] when the URI isn't a ui:// URI
    def mcp_ui_view(uri = nil)
      return @mcp_ui_view if uri.nil?
      raise ArgumentError, "mcp_ui_view must be a #{MCP::Apps::URI_SCHEME} URI" unless uri.start_with?(MCP::Apps::URI_SCHEME)

      @mcp_ui_view = uri.dup.freeze
    end

    def mcp_profiles
      @mcp_profiles || []
    end

    # @return [Integer, nil] the `maxLength` this tool advertises for `query` (D-7), nil when none
    def query_length_cap
      return @query_length_cap if defined?(@query_length_cap)

      @query_length_cap = input_schema_to_json.dig(:properties, :query, :maxLength)
    end

    def mcp_advertised?
      @mcp_advertised != false
    end
  end

  def call_with_schema_validation!(**args)
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    client_id = current_client_id
    argument_keys = args.keys.map(&:to_s).uniq.sort
    normalized = nil
    raw_result = nil
    result = nil
    error = nil

    if ToolMutationPolicy.compaction_valve?(tool_name)
      paused = CompactionValve.request_pause_if_running!
      logger.warn "[CompactionValve] pause incomplete for #{tool_name}" unless paused
    end

    normalized = ParameterNormalizer.normalize(tool_name, args,
                                               project_id: graph_mem_context.current_project_id)
    refuse_long_query!(normalized)
    arg_validation = self.class.input_schema.call(normalized)
    if arg_validation.errors.any?
      details = arg_validation.errors.to_h
      raise GraphMem::InvalidArgumentsError,
            "Invalid arguments: #{details.to_json}. Correct the argument format required by the tool schema and retry."
    end

    record_client_activity!
    # The server-side fact for every audit row and change set this call writes (each tool's own
    # #call doesn't call super, so this is the one place to set it).
    Current.actor = "mcp:#{tool_name}"
    Current.actor_claim = ActorClaim.transport(client_id: current_client_id, client_info: current_client_info)
    # Write provenance (internal only): which tool wrote, and the request's id, so one call's rows share it.
    Current.tool_name = tool_name
    Current.request_id = current_request_id
    raw_result = call(**normalized)
    result, success_metadata = ToolSuccessResponse.call(
      tool_name: tool_name,
      result: raw_result,
      context: graph_mem_context
    )
    _meta.merge!(success_metadata)
    [ result, _meta ]
  rescue StandardError => e
    error = e
    raise
  ensure
    ToolTelemetry.record(
      tool_name: tool_name,
      client_id: client_id,
      outcome: error ? "error" : "ok",
      error_class: error&.class&.name,
      error_category: telemetry_error_category(error),
      duration_ms: elapsed_ms_since(started_at),
      result_size: error ? nil : result_size_for(raw_result),
      scope: normalized&.[](:scope),
      argument_keys: argument_keys
    )
    record_entity_reads(normalized, raw_result) if result
    Current.actor = nil
    Current.actor_claim = nil
    Current.tool_name = nil
    Current.request_id = nil
  end

  def logger
    Rails.logger
  end

  # D-7: refuses a `query` longer than the tool's advertised cap before validation and before any
  # query work (no search, no ranking, no summary).
  #
  # @param arguments [Hash{Symbol => Object}] the normalized arguments
  # @return [void]
  # @raise [GraphMem::InvalidArgumentsError] QUERY_TOO_LONG
  def refuse_long_query!(arguments)
    cap = self.class.query_length_cap
    query = arguments[:query]
    raise GraphMem::InvalidArgumentsError, QUERY_TOO_LONG if cap && query.is_a?(String) && query.length > cap
  end

  def current_client_id
    hdrs = respond_to?(:headers, true) ? headers : nil
    return GraphMemContext::DEFAULT_CLIENT_ID if hdrs.blank?

    client = client_header_value(hdrs)
    GraphMemContext.normalize_client_id(client)
  end

  def graph_mem_context
    GraphMemContext.for(current_client_id)
  end

  # The MCP session's initialize clientInfo (`{ name:, version: }`), set by the MCP request context
  # for the call; nil over stdio or for a client that sent none.
  #
  # @return [Hash, nil]
  def current_client_info
    Thread.current[:graph_mem_mcp_client_info]
  end

  # Profile serving this call: the request path's profile (/mcp, /mcp/readonly, /mcp/maintenance),
  # set by the MCP request context for the call, or GRAPH_MEM_MCP_PROFILE when there is no HTTP
  # request (stdio, direct calls).
  #
  # @return [Symbol] one of GraphMem::McpProfile::NAMES
  def current_mcp_profile
    Thread.current[:graph_mem_mcp_profile] || GraphMem::McpProfile.from_env
  end

  # The HTTP request's id (ActionDispatch::RequestId), set by the MCP request context for the call;
  # over stdio, or a direct call, a fresh UUID, so the call's rows still share one.
  #
  # @return [String]
  def current_request_id
    Thread.current[:graph_mem_mcp_request_id].presence || SecureRandom.uuid
  end

  # Mcp-Session-Id of the current Streamable HTTP request, or nil over stdio.
  def current_session_id
    Thread.current[:graph_mem_mcp_session_id]
  end

  # True when another MCP session was seen under this same client_id during the
  # current call's conflict window, so both are sharing one context row.
  def concurrent_session?
    @concurrent_session.present?
  end

  # Advice to merge into a response when this client id is being shared.
  # Returns nil when there is nothing to report.
  def shared_client_id_warning(displaced_project: nil)
    return nil unless concurrent_session? || displaced_project

    detail =
      if displaced_project
        "Active project was changed from #{displaced_project.name.inspect} " \
          "(ID #{displaced_project.id}) moments ago."
      else
        "Another MCP session is calling tools under this same client id."
      end

    {
      warning: "Client id #{current_client_id.inspect} appears to be shared by more than one agent. " \
        "#{detail} Context is stored per client id, so these agents overwrite each other's scope.",
      next_move: "Give each agent its own `X-MCP-Client` header value, then call `set_context` again."
    }
  end

  def tool_name
    self.class.tool_name
  end

  # The entities this call read, for EntityRead's daily totals (1.103.0): none, unless a read tool overrides it.
  #
  # @param _arguments [Hash{Symbol => Object}] the normalized arguments
  # @param _result [Object] what #call returned
  # @return [Hash{Symbol => Array<Integer>}] entity ids under `:returned` (listed) or `:opened` (asked for by id)
  def entity_reads(_arguments, _result) = {}

  def description
    if self.class.respond_to?(:description)
      self.class.description
    else
      "#{tool_name} - A general purpose tool."
    end
  end

  private

  # Like ToolTelemetry.record, never able to fail a call.
  def record_entity_reads(arguments, result)
    EntityRead.record(**entity_reads(arguments, result))
  rescue StandardError => e
    logger.warn "[EntityRead] not counted for tool=#{tool_name}: #{e.class}: #{e.message}"
  end

  def elapsed_ms_since(started_at)
    ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
  end

  def telemetry_error_category(error)
    ToolError.category_for(error) if error
  rescue StandardError
    ToolError::CATEGORY_SYSTEM
  end

  def result_size_for(result)
    case result
    when Array then result.size
    when Hash then result.keys.size
    else
      1
    end
  end

  def client_header_value(headers)
    headers.each do |key, value|
      return value if normalized_header_key(key) == MCP_CLIENT_HEADER
    end

    nil
  end

  def normalized_header_key(key)
    key.to_s.sub(/\Ahttp[-_]/i, "").tr("_", "-").downcase
  end

  def record_client_activity!
    context = AgentContext.record_activity!(
      client_id: current_client_id,
      tool_name: tool_name,
      session_id: current_session_id
    )
    @concurrent_session = context.concurrent_session
  rescue StandardError => e
    logger.warn "AgentContext activity record failed for #{current_client_id}: #{e.message}"
  end
end
