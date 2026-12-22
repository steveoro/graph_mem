# frozen_string_literal: true

require "rails_helper"

# Dream State R4-2 (plan item 7): the no-shared-subject policy also dismisses the pending pair rows whose facts, labelled
# since, the theme rule no longer pairs.
RSpec.describe ReviewPolicies::ThemeCheck do
  let(:app) { fs_project!("SynthApp") }
  let(:service) { fs_member!(app, "SynthService") }
  let!(:fact) { path!(fs_fact!(app, "The SynthApp host allowlist must name the reverse proxy.")) }
  let!(:old) { path!(fs_observe!(app, "SynthApp's nightly export keeps seven copies.")) }

  before { kc_enable! }

  def path!(observation) = observation.tap { FactKeywords.compute!([ observation.reload ]) }

  def supersede_row(verdict: "superseded", distance: 0.15, term: nil, observation: old)
    item = { "kind" => "fact_supersede", "fact_observation_id" => fact.id, "observation_id" => observation.id, "verdict" => verdict,
             "confidence" => 0.95, "signals" => { "distance" => distance, "term" => term, "scoped" => true }.compact, "content" => observation.content,
             "fact_content" => fact.content, "entity_id" => app.id, "entity_name" => app.name, "project_id" => app.id }
    CompactionReviewService.seed_report(report_type: "compaction_review", source: "fact_supersede", source_ref: "fact:#{fact.id}", items: [ item ]).sole
  end

  def contradiction_row(first, second, distance: 0.12)
    result = ContradictionDetector::Result.new(observation_id_1: first.id, observation_id_2: second.id, distance: distance, confidence: 0.9)
    CompactionReviewService.seed_report(report_type: "compaction_review", source: "stale_memory_scan",
                                        items: [ ContradictionDetector.review_item(result) ]).sole
  end

  def apart!(first = fact, second = old)
    kc_assign!(first, "host allowlist", source: "agent")
    kc_assign!(second, "backup", source: "pass")
  end

  def run_policy = ReviewPolicies::NoSharedSubject.new.call

  it "dismisses a row, judged too, whose facts share no theme, with its own reason and no suppression" do
    apart!
    row = supersede_row

    expect(run_policy).to include("acted" => 1)
    expect(row.reload).to have_attributes(status: "dismissed", resolution_reason: "the facts share no theme")
    expect(MaintenanceReportSuppression.count).to eq(0)
  end

  it "keeps a row whose facts share a theme, are near, or have none, and one a search term found" do
    kept = []
    row = supersede_row
    kept << described_class.status(row)
    apart!
    kept << described_class.status(supersede_row(observation: path!(fs_observe!(app, "The allowlist is read at boot."))))
    row.update!(payload: row.payload.deep_merge("signals" => { "distance" => 0.08 }))
    kept << described_class.status(row)
    row.update!(payload: row.payload.deep_merge("signals" => { "distance" => 0.15, "term" => "nightly" }))
    expect(kept).to all(eq(:keep))
    expect(described_class.status(row)).to eq(:not_applicable)

    row.update!(payload: row.payload.merge("signals" => { "distance" => 0.15 }))
    expect(described_class.status(row)).to eq(:dismiss)
    kc_assign!(old, "host allowlist", source: "operator")
    expect(described_class.status(row)).to eq(:keep)
    expect(run_policy["acted"]).to eq(0)
  end

  it "dismisses a contradiction row whose facts share no theme, a key-value change excepted" do
    fs_member!(app, "SynthFeature")
    calls = [ "It calls SynthFeature on every save.", "It does not call SynthFeature on every save." ].map { |text| path!(fs_observe!(service, text)) }
    ports = [ "Port: 3000", "Port: 3001" ].map { |text| path!(fs_observe!(service, text)) }
    rows = [ calls, ports ].map { |pair| apart!(*pair) && contradiction_row(*pair) }
    expect(rows.map { |row| ReviewPolicies::SubjectCheck.status(row) }).to all(eq(:keep))

    expect(run_policy["acted"]).to eq(1)
    expect(rows.map { |row| row.reload.status }).to eq(%w[dismissed active])
    expect(rows.first.resolution_reason).to eq("the facts share no theme")
  end

  it "dismisses a fallback contradiction row the stale scan would reroute to the judge" do
    pair = [ "Deploy by running the rake task by hand.", "Do not deploy by running the rake task by hand." ].map { |text| path!(fs_observe!(service, text)) }
    row = contradiction_row(*pair)
    apart!(*pair)

    expect(ReviewPolicies::SubjectCheck.status(row)).to eq(:reroute)
    expect(described_class.reason(row)).to eq("the facts share no theme")
  end

  it "leaves the keyword paths' answer and reason first, and a row whose fact is gone to the dangling policy" do
    fs_member!(app, "SynthFeature")
    feature = path!(fs_observe!(fs_member!(app, "SynthLedger"), "It reads SynthFeature."))
    other = path!(fs_observe!(service, "It does not start at boot."))
    row = contradiction_row(feature, other)
    apart!(feature, other)
    gone = supersede_row.tap { old.mark_obsolete! }

    run_policy
    expect(row.reload.resolution_reason).to eq(ReviewPolicies::SubjectCheck::REASON)
    expect(described_class.status(gone)).to eq(:not_applicable)
    expect(gone.reload.status).to eq("active")
  end

  it "does nothing with the policy off, or with knowledge consolidation off" do
    apart!
    row = supersede_row
    AppSettings.enable_review_policy_no_shared_subject = false
    expect(run_policy).to include("disabled" => true)

    AppSettings.enable_review_policy_no_shared_subject = true
    AppSettings.knowledge_consolidation_enabled = false
    expect(run_policy["acted"]).to eq(0)
    expect(described_class.status(row)).to eq(:not_applicable)
    expect(row.reload.status).to eq("active")
  end

  it "runs with fact keywords off: the themes don't need them" do
    apart!
    row = supersede_row
    AppSettings.fact_keywords_enabled = false

    expect(run_policy["acted"]).to eq(1)
    expect(row.reload.resolution_reason).to eq("the facts share no theme")
  end

  it "keeps such a row from auto-apply, even with the no-shared-subject policy off" do
    AppSettings.enable_auto_apply_fact_supersede = true
    AppSettings.enable_review_policy_no_shared_subject = false
    supersede_row
    apart!
    expect(ReviewPolicies::AutoApplyFactSupersede.new.call["acted"]).to eq(0)

    kc_assign!(old, "host allowlist", source: "operator")
    expect(ReviewPolicies::AutoApplyFactSupersede.new.call["acted"]).to eq(1)
    expect(old.reload).not_to be_active
  end

  it "counts a project's common themes once per run, and reads each row's facts anew under its lock" do
    others = Array.new(3) { |index| path!(fs_observe!(app, "SynthApp statement number #{index}.")).tap { |row| kc_assign!(row, "host allowlist", source: "pass") } }
    kc_assign!(fact, "host allowlist", source: "agent")
    18.times { |index| kc_assign!(fs_observe!(service, "SynthService statement number #{index}."), index < 6 ? "host allowlist" : "backup", source: "pass") }
    others.each { |row| supersede_row(observation: row) }
    counts = 0
    listener = ->(*, payload) { counts += 1 if payload[:sql].include?("GROUP BY") && payload[:sql].include?("topic_assignments") }

    stats = ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { run_policy }

    expect(stats["acted"]).to eq(3)
    expect(counts).to eq(1)
  end
end
