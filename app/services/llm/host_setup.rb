# frozen_string_literal: true

require "shellwords"

module Llm
  # Settings › Summaries › Host setup (2026-12-03): the one host command that sets up the bridge for the
  # agent-CLI profiles and models the chains use now, the two .env lines graph_mem then reads, and what
  # still keeps calls off the bridge. Text only: it prints a command for the operator to paste on the
  # host and never reads, loads or runs anything there (llm_bridge_isolation_spec).
  #
  #   setup = Llm::HostSetup.new
  #   setup.profiles  # => { "devin" => ["swe-2.1", "swe-2"], "claude" => ["haiku", "sonnet"] }
  #   setup.command   # => "cd /path/to/graph_mem && script/llm_bridge/setup.sh --profile devin:swe-2.1,swe-2 --profile claude:haiku,sonnet"
  #   setup.env_lines # => ["LLM_BRIDGE_URL=http://127.0.0.1:8765", "LLM_BRIDGE_TOKEN_FILE=/path/to/home/.local/state/agent-cli/bridge.token"]
  #   setup.warnings  # => [[:inline_off, {}], [:no_cloud_project, {}]]
  class HostSetup
    SCRIPT = "script/llm_bridge/setup.sh"
    DEFAULT_PORT = 8765

    # @param env [#[]] where LLM_BRIDGE_URL and GRAPH_MEM_HOST_HOME are read (ENV)
    # @param container [Boolean] whether graph_mem runs in the container (its root isn't the host checkout)
    # @param root [String, Pathname] the checkout the command changes to outside the container
    def initialize(env: ENV, container: ScanRootPolicy.container?, root: Rails.root)
      @env = env
      @container = container
      @root = root.to_s
    end

    # @return [Boolean] true in the container: the command has no `cd`, the operator runs it from the checkout
    def container? = @container

    # @return [Boolean] whether any chain names an agent-CLI profile
    def used? = profiles.any?

    # The profiles of every chain (summary, scan, judge, consolidation), in the order they first appear, each with its
    # models (primary, then backups) without repeats. A profile with no model set keeps an empty list.
    #
    # @return [Hash{String => Array<String>}]
    def profiles
      @profiles ||= Router::TASKS.each_with_object({}) do |task, table|
        Router.chain(task).select { |name| Chain.profile_entry?(name) }.each do |name|
          Chain.models(name).each do |profile, model|
            next unless AgentCliProvider::PROFILES.include?(profile)

            models = (table[profile] ||= [])
            models << model if model.match?(AgentCliProvider::MODEL_PATTERN) && models.exclude?(model)
          end
        end
      end
    end

    # @return [String] the shell-escaped command line (with `cd <root> &&` outside the container)
    def command
      args = profiles.flat_map { |name, models| [ "--profile", models.empty? ? name : "#{name}:#{models.join(',')}" ] }
      args += [ "--port", port.to_s ] unless port == DEFAULT_PORT
      line = Shellwords.join([ SCRIPT, *args ])
      container? ? line : "cd #{Shellwords.escape(@root)} && #{line}"
    end

    # @return [Array<String>] the .env lines the script prints, for the host's default state dir
    def env_lines
      [ "LLM_BRIDGE_URL=http://127.0.0.1:#{port}", "LLM_BRIDGE_TOKEN_FILE=#{token_file}" ]
    end

    # @return [Array<Array(Symbol, Hash)>] what keeps calls off the bridge after the setup, as locale key
    #   and interpolations: :blank_model (per profile), :inline_off, :no_cloud_project, :bridge_unset
    def warnings
      list = profiles.select { |_name, models| models.empty? }.keys.map { |profile| [ :blank_model, { profile: profile } ] }
      list << [ :inline_off, {} ] if summary_uses_bridge? && Chain.split_models(AppSettings.llm_inline_cloud_tasks).exclude?("summary")
      list << [ :no_cloud_project, {} ] unless MemoryEntity.cloud_projects.exists?
      list << [ :bridge_unset, {} ] if BridgeClient.new(env: @env).reason == "url_unset"
      list
    end

    private

    # @return [Integer] the port of a valid LLM_BRIDGE_URL, else DEFAULT_PORT
    def port
      number = BridgeClient::URL_PATTERN.match(@env["LLM_BRIDGE_URL"].to_s)&.[](1).to_i
      number.between?(1024, 65_535) ? number : DEFAULT_PORT
    end

    def token_file
      home = @env["GRAPH_MEM_HOST_HOME"].presence || (container? ? nil : Dir.home)
      home ? File.join(home, BridgeClient::DEFAULT_TOKEN_FILE.delete_prefix("~/")) : BridgeClient::DEFAULT_TOKEN_FILE
    end

    def summary_uses_bridge?
      Router.chain(:summary).any? { |name| Chain.profile_entry?(name) }
    end
  end
end
