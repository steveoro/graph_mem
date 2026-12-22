# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3b: the no-shared-subject policy also dismisses the pending pair rows about a work log, which the
# generators have not made since R4-2, queued before their facts had a kind.
RSpec.describe ReviewPolicies::WorkLogCheck do
  let(:app) { fs_project!("SynthApp") }
  let(:service) { fs_member!(app, "SynthService") }
  let!(:fact) { path!(fs_fact!(app, "SynthApp's nightly export keeps seven copies.")) }
  let!(:old) { path!(fs_observe!(app, "SynthApp's nightly export keeps three copies.")) }

  before { kc_enable! }

  def path!(observation) = observation.tap { FactKeywords.compute!([ observation.reload ]) }

  def supersede_row(term: nil)
    item = { "kind" => "fact_supersede", "fact_observation_id" => fact.id, "observation_id" => old.id, "verdict" => "superseded",
             "confidence" => 0.95, "signals" => { "distance" => 0.05, "term" => term, "scoped" => true }.compact, "content" => old.content,
             "fact_content" => fact.content, "entity_id" => app.id, "entity_name" => app.name, "project_id" => app.id }
    CompactionReviewService.seed_report(report_type: "compaction_review", source: "fact_supersede", source_ref: "fact:#{fact.id}", items: [ item ]).sole
  end

  def contradiction_row(first, second)
    result = ContradictionDetector::Result.new(observation_id_1: first.id, observation_id_2: second.id, distance: 0.05, confidence: 0.9)
    CompactionReviewService.seed_report(report_type: "compaction_review", source: "stale_memory_scan",
                                        items: [ ContradictionDetector.review_item(result) ]).sole
  end

  def ports = [ "Port: 3000", "Port: 3001" ].map { |text| path!(fs_observe!(service, text)) }

  def run_policy = ReviewPolicies::NoSharedSubject.new.call

  it "dismisses an \"Outdated by a fact\" row whose older fact is a work log, with its own reason and no suppression" do
    row = supersede_row
    expect(run_policy["acted"]).to eq(0)

    kc_kind!(old, "work_log")
    expect(run_policy).to include("acted" => 1)
    expect(row.reload).to have_attributes(status: "dismissed", resolution_reason: "a work log is never outdated or contradicted")
    expect(MaintenanceReportSuppression.count).to eq(0)
  end

  it "asks the older fact only, a row a search term found too, as LegacyGuard does" do
    row = supersede_row(term: "nightly")
    kc_kind!(fact, "work_log")
    expect(described_class.status(row)).to eq(:keep)

    kc_kind!(old, "work_log")
    expect(described_class.status(row)).to eq(:dismiss)
  end

  it "dismisses a contradiction row with a work log on either side, a key-value change too" do
    2.times do |side|
      pair = ports
      row = contradiction_row(*pair)
      expect(described_class.status(row)).to eq(:keep)

      kc_kind!(pair[side], "work_log")
      expect(run_policy["acted"]).to eq(1)
      expect(row.reload.resolution_reason).to eq(described_class::REASON)
      MaintenanceReportRow.delete_all
    end
  end

  it "reads an experience fact as a work log, and a kind given for another text not at all" do
    row = supersede_row
    kc_kind!(old, "work_log").update!(content_sha: KnowledgeConsolidation.sha("another text"))
    expect(described_class.status(row)).to eq(:keep)

    old.update!(perspective: "experience")
    expect(described_class.status(row)).to eq(:dismiss)
  end

  it "does nothing with knowledge consolidation off, for another kind of row, or when a fact is gone" do
    row = supersede_row
    kc_kind!(old, "work_log")
    AppSettings.knowledge_consolidation_enabled = false
    expect(described_class.reason(row)).to be_nil
    expect(run_policy["acted"]).to eq(0)

    AppSettings.knowledge_consolidation_enabled = true
    expect(described_class.reason(row)).to eq(described_class::REASON)
    old.mark_obsolete!
    expect(described_class.status(row)).to eq(:not_applicable)
    expect(described_class.status(MaintenanceReportRow.new(kind: "merge"))).to eq(:not_applicable)
  end

  it "runs with fact keywords off, and gives the themes' reason first" do
    AppSettings.fact_keywords_enabled = false
    row = supersede_row
    kc_kind!(old, "work_log")
    row.update!(payload: row.payload.deep_merge("signals" => { "distance" => 0.15 }))
    kc_assign!(fact, "host allowlist", source: "agent")
    kc_assign!(old, "backup", source: "pass")

    expect(run_policy["acted"]).to eq(1)
    expect(row.reload.resolution_reason).to eq("the facts share no theme")
  end
end
