# frozen_string_literal: true

# What the newest knowledge consolidation pass did (Dream State R4-1b, docs/plans/done/knowledge-consolidation-plan.md
# item 8), for the Dream State card, as RelationLinkDigest.line does for the link pass: its report's digest (the
# labels written, the fixes linked to their issues (R4-2), the aliases found (R4-3d), the themes adopted and folded,
# what it couldn't do: projects skipped, words still to ask about, fixes still to check, the LLM down) and whether
# its change set was undone (System › Activity lists it with its Undo). A pass that wrote nothing still has its
# report, so the line always shows the newest one.
#
#   KnowledgeConsolidationDigest.line
#   # => { summary: "Consolidation: 412 facts and 37 entities labelled in SynthApp, 9 new themes; SynthKit: not labelled (cloud off)",
#   #      at: <Time>, report_id: 51, uuid: "…", undone: false }
module KnowledgeConsolidationDigest
  module_function

  # @return [MaintenanceReport, nil] the newest pass's report
  def latest = MaintenanceReport.by_type(KnowledgeConsolidation::REPORT_TYPE).recent.order(id: :desc).first

  # @return [Hash, nil] `{ summary:, at:, report_id:, uuid:, undone: }` of the newest pass (`at` nil while it runs,
  #   `uuid` nil when it wrote nothing); nil before the first
  def line
    report = latest
    return nil unless report

    data = report.data.to_h
    set = ChangeSet.find_by(kind: KnowledgeConsolidation::CHANGE_SET_KIND, actor: "knowledge_consolidation:#{report.id}")
    { summary: data["digest"].presence || data["summary"], at: data["finished_at"].presence && Time.zone.parse(data["finished_at"]),
      report_id: report.id, uuid: set&.uuid, undone: set&.undone_at.present? }
  end
end
