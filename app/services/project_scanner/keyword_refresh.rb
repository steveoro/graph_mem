# frozen_string_literal: true

class ProjectScanner
  # Fresh keyword paths after a scan (Dream State R3-1, plan item 6). A fact's path (FactKeywords)
  # names the project entities its text mentions, computed when the fact is written, so an older
  # fact naming a class this scan just created ("Added SynthService …" on a Step) wouldn't mention
  # it until a manual `graph_mem:fact_keywords:refresh`. So after its reconcile commits, a scan that
  # created entities or added aliases (the code map's `entities_updated`) marks its project's other
  # active facts pending and requests FactKeywordsJob, which recomputes them in batches. The facts
  # this scan wrote were computed with the new terms already (FactDedupe) and are left as they are.
  # A dry run, or fact keywords turned off, marks nothing. Private methods of ProjectScanner; they
  # read its instance variables.
  module KeywordRefresh
    private

    # @return [Integer] the facts marked pending
    def refresh_fact_keywords!
      return 0 if @dry_run || @project_entity.nil? || !AppSettings.fact_keywords_enabled?
      return 0 unless @created_count.positive? || @code_map_written.to_h[:entities_updated].to_i.positive?

      marked = FactKeywords.project_facts(@project_entity).where.not(id: @scan_fact_ids).update_all(keywords_at: nil)
      FactKeywordsJob.request! if marked.positive?
      marked
    rescue StandardError => e
      # An aid, never a reason to fail the scan: the facts keep their paths until the next refresh.
      @logger.warn "ProjectScanner: keyword paths not marked for a refresh: #{e.class}: #{e.message}"
      0
    end
  end
end
