# frozen_string_literal: true

module Llm
  # The fixed vocabulary of failure classes an [llm] line (Llm::UsageLog) and the usage card (Llm::Usage)
  # may carry: a code a provider or the chain returns as `error:`, never its text. Any other value
  # (a provider's own message, a class name, a stub's string) becomes OTHER, so a line can't leak
  # an error message, a path or a name through this key.
  #
  #   Llm::FailureClass.for("bridge_unreachable")           # => "bridge_unreachable"
  #   Llm::FailureClass.for("Errno::ECONNREFUSED: refused") # => "other"
  #
  # Where each code comes from:
  # - bridge request and gate errors: BridgeClient (STATUS_ERRORS, UNREACHABLE, BAD_RESPONSE,
  #   NOT_CONFIGURED, and `bridge_<gate class>` for a 503);
  # - the agent CLI's own failures: the bridge's `cli_*` failure_class arrives as `agent_cli_*`
  #   (BridgeClient::CLI_CLASSES; `cli_timeout` is `agent_cli_timeout`), plus CloudCall::INVALID_JSON;
  # - CloudCall::ROUND_TRIP_FAILED, and BridgeClient::PROMPT_TOO_LONG;
  # - Ollama (SummaryGenerationClient): `provider_unavailable` for every failed request, a timeout
  #   included (it has no class of its own), and its two plain-text codes, mapped by ALIASES;
  # - a refusal (nothing sent), which is its own reason: CloudCall::REFUSALS and the chain's inline_skipped.
  module FailureClass
    OTHER = "other"
    # Why a call was refused before anything was sent (an [llm] line's `refused:`).
    REFUSALS = (CloudCall::REFUSALS + [ ChainRun::INLINE_SKIPPED ]).freeze
    BRIDGE = (BridgeClient::STATUS_ERRORS.values + BridgeClient::GATE_CLASSES.map { |name| "bridge_#{name}" } +
              [ BridgeClient::UNREACHABLE, BridgeClient::BAD_RESPONSE, BridgeClient::NOT_CONFIGURED ]).uniq.freeze
    AGENT_CLI = (BridgeClient::CLI_CLASSES.map { |name| "agent_cli_#{name.delete_prefix('cli_')}" } +
                 [ BridgeClient::TOOL_USE, CloudCall::INVALID_JSON ]).uniq.freeze
    OTHERS = [ BridgeClient::PROMPT_TOO_LONG, CloudCall::ROUND_TRIP_FAILED, ChainRun::LOCAL_OUTAGE ].freeze
    # SummaryGenerationClient's two plain-text errors, as codes.
    ALIASES = { "empty response" => "empty_response", "prompt is blank" => "prompt_blank" }.freeze
    # Every error (not refusal) class, in the order the card lists them.
    ERRORS = (BRIDGE + AGENT_CLI + OTHERS + ALIASES.values + [ OTHER ]).freeze
    ALL = (ERRORS + REFUSALS).freeze

    module_function

    # @param error [String, Symbol, nil] a provider result's `error:`
    # @return [String] the code when it is in ALL (or an alias of one), else OTHER
    def for(error)
      code = ALIASES.fetch(error.to_s, error.to_s)
      ALL.include?(code) ? code : OTHER
    end
  end
end
