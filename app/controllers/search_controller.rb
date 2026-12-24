# frozen_string_literal: true

# The Search page (UI-3): every mode and filter of the MCP `search` tool, state in the URL. A
# thin adapter around GraphSearch::Page; operators and guests get the same results. A query that is
# one entity id (`42`, `#42`) also opens that entity (the id lookup, page 1 only).
class SearchController < ApplicationController
  include GuestSearchThrottle

  allow_guest :results
  throttle_guest_search :results

  PERMITTED = [ :q, :mode, :strategy, :project_id, :perspective, :occurred_after, :occurred_before, :as_of,
                :include_obsolete, :page, { types: [], match: [] } ].freeze

  # The command palette's list (GET /search.json) is short: it is for a name typed in part, not for browsing.
  PALETTE_SIZE = 8

  # GET /search
  def results
    respond_to do |format|
      format.html do
        @search = GraphSearch::Page.call(search_params, id_lookup: true)
        render :results, status: (@search.error ? :unprocessable_content : :ok)
      end
      format.json { render_palette_results }
    end
  end

  private

  # `{ "results": [{ "id", "name", "type", "project", "path" }] }`, or `{ "error" }` with 422.
  def render_palette_results
    search = GraphSearch::Page.call(search_params, per_page: PALETTE_SIZE, id_lookup: true)
    return render json: { error: search.error }, status: :unprocessable_content if search.error

    results = [ search.id_match, *search.rows ].compact.uniq(&:id).map do |row|
      { id: row.id, name: row.entity.name, type: row.entity.entity_type, project: row.project_name, path: explore_path(entity_id: row.id) }
    end
    render json: { results: results }
  end

  def search_params
    params.permit(*PERMITTED)
  end
end
