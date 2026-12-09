# frozen_string_literal: true

module System
  # System › Activity (UI-7 S6): every recorded change set, newest first, with Undo while it is
  # undoable (ChangesController#undo). The row-level history is the Audit log. `kind`, `actor` and
  # `tool` params narrow the feed (ChangeSet.filtered).
  class ActivityController < BaseController
    self.nav_section = :activity

    PER_PAGE = 50

    # GET /system/activity(?kind=&actor=&tool=&page=)
    def index
      @filters = filter_params.to_h.symbolize_keys.compact_blank
      @change_sets = ChangeSet.filtered(@filters).page(params[:page]).per(PER_PAGE)
      @total_count = ChangeSet.count if @filters.any?
      load_options
    end

    private

    # The selects' options. A filter value that isn't listed (an exact actor from a link, say, or a
    # list cut at the cap) stays selectable.
    def load_options
      @kind_options = ChangeSet.kind_options | Array(@filters[:kind])
      @tool_options = ChangeSet.tool_options | Array(@filters[:tool])
      @actor_options = ChangeSet.actor_family_options | Array(@filters[:actor])
    end

    def filter_params
      params.permit(:kind, :actor, :tool)
    end
  end
end
