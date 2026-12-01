# frozen_string_literal: true

class Current < ActiveSupport::CurrentAttributes
  # Write provenance (relation lifecycle plan, item 9) is cut to its columns on change_sets and
  # audit_logs, so a long value (a client's X-Request-Id) never fails an audit write.
  TOOL_NAME_LIMIT = 64
  REQUEST_ID_LIMIT = 255

  attribute :actor
  # What an MCP client says about itself (ActorClaim.transport); nil for the web UI and REST.
  attribute :actor_claim
  attribute :deletion_reason
  # The open ChangeSet::Context (UI-4a), set by ChangeSet.record.
  attribute :change_set
  # Write provenance, copied to change sets and audit rows next to the actor: the MCP tool of the
  # call (nil for REST, the web UI and jobs) and the request id (an HTTP request's, or one UUID per
  # stdio tools/call; nil for jobs). Internal only, never MCP output.
  attribute :tool_name
  attribute :request_id

  # @param value [String, nil]
  def tool_name=(value)
    super(value&.to_s&.first(TOOL_NAME_LIMIT))
  end

  # @param value [String, nil]
  def request_id=(value)
    super(value&.to_s&.first(REQUEST_ID_LIMIT))
  end
end
