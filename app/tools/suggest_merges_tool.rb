# frozen_string_literal: true

class SuggestMergesTool < ApplicationTool
  # The budget stop's hint (Steve, 2026-12-03): a scan that stops restarts at the lowest ids.
  TYPE_HINT = "Pass entity_type to scan one type at a time."
  DEFAULT_THRESHOLD = 0.3
  DEFAULT_LIMIT = 20

  def self.tool_name
    "suggest_merges"
  end

  mcp_metadata(
    profiles: %i[maintenance],
    read_only_hint: true,
    destructive_hint: false,
    idempotent_hint: true,
    open_world_hint: false
  )

  title "Suggest Merges"

  description "Live vector scan of duplicate entities; returns pairs and does not merge. Pass optional `threshold` " \
    "(float, default 0.3 cosine distance), `limit` (integer, default 20), `entity_type` (string). " \
    "Do not use to execute a merge; use `graph_delete` instead. " \
    "Do not use for queued dream-state review rows; use `list_maintenance_review` instead. " \
    "Do not use for observation polarity conflicts; use `detect_contradictions` instead. " \
    "Do not use for compaction job status; use `dream_state_status` instead."

  arguments do
    optional(:threshold).filled(:float)
      .description("Maximum cosine distance to consider as a potential duplicate (0.0 = identical, 1.0 = unrelated). Default: #{DEFAULT_THRESHOLD}.")
    optional(:limit).filled(:integer)
      .description("Maximum number of merge suggestions to return. Default: #{DEFAULT_LIMIT}.")
    optional(:entity_type).maybe(:string)
      .description("Filter suggestions to a specific entity type (e.g., 'Project').")
  end

  # Runs SuggestMergesScan (same-type pairs; exact unless `suggest_merges_mode` is "ann"; stops on
  # `suggest_merges_time_budget_seconds`). A scan the budget stopped says so in `next_move`, an existing
  # text field (Decision 6 of docs/plans/done/mariadb-vector-search-plan.md: one line, no new field).
  #
  # @param threshold [Float, nil] default DEFAULT_THRESHOLD
  # @param limit [Integer, nil] default DEFAULT_LIMIT
  # @param entity_type [String, nil] scan only this type
  # @return [Hash] suggestions, total, threshold_used (and next_move when the budget stopped the scan)
  def call(threshold: nil, limit: nil, entity_type: nil)
    effective_threshold = threshold || DEFAULT_THRESHOLD
    effective_limit = limit || DEFAULT_LIMIT

    scan = SuggestMergesScan.new(threshold: effective_threshold, limit: effective_limit, entity_type: entity_type).call
    result = { suggestions: scan.suggestions, total: scan.suggestions.length, threshold_used: effective_threshold }
    if scan.stopped
      # There's no cursor, so a repeated call re-checks the same lowest ids: one type at a time makes progress.
      type_hint = " #{TYPE_HINT}" if entity_type.blank?
      result[:next_move] = "#{scan.note}#{type_hint} #{ToolSuccessResponse::DEFAULT_HINTS.fetch(self.class.tool_name)}"
    end
    result
  rescue *ToolError::TIMEOUT_CLASSES
    raise
  rescue StandardError => e
    logger.error "SuggestMergesTool unexpected error: #{e.class}: #{e.message}"
    raise McpGraphMemErrors::InternalServerError, "An unexpected error occurred."
  end
end
