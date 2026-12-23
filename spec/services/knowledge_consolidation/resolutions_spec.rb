# frozen_string_literal: true

require "rails_helper"

# Dream State R4-2 (plan items 7 and 8, step 3): the pass's "fixed by" links, a fix fact against its older issues.
RSpec.describe KnowledgeConsolidation::Resolutions, :with_test_embeddings do
  let(:app) { fs_project!("SynthApp") }
  let(:service) { fs_member!(app, "SynthService") }
  let(:importer) { fs_member!(app, "SynthImporter") }
  let(:verdicts) { Hash.new("resolves") }
  let(:prompts) { [] }
  let(:down) { { ok: false, text: "", error: "connection refused", latency_ms: 1.0 } }
  let(:provider) { answering }
  let!(:issue) { fact!(importer, "The importer drops the last row of a file.", "issue", "file import", days: 9) }
  let!(:fix) { fact!(service, "The importer dropped the last row; it now reads up to the end.", "fix", "file import", days: 1) }

  before do
    kc_enable!
    MemoryRelation.create!(from_entity: service, to_entity: importer, relation_type: "depends_on")
  end

  # Answers a judge batch with each statement's verdict (nil leaves it out), and a labelling batch with a rule.
  def answering(cloud: false)
    FakeProvider.new(cloud: cloud) do |prompt, **|
      text = prompt.to_s
      next { ok: true, text: kc_answer(text) { { aspects: [ "implementation" ], themes: [], kind: "rule" } }.to_json, error: nil, latency_ms: 1.0 } unless judge?(text)

      prompts << text
      answers = asked(text).filter_map { |id| { id: id, verdict: verdicts[id], confidence: 0.9, reason: "It names the last row." } if verdicts[id] }
      { ok: true, text: answers.to_json, error: nil, latency_ms: 1.0 }
    end
  end

  def judge?(text) = text.include?("\n\nSTATEMENTS:\n")
  def asked(text) = JSON.parse(text[/\n\nSTATEMENTS:\n(\[.*?\])\n/m, 1]).map { |row| row["id"] }

  # A fact the pass has answered already, `distance` from the ones at 0.
  def fact!(entity, content, kind, *themes, days:, distance: 0.0, **attributes)
    row = kc_place!(fs_observe!(entity, content, created_at: days.days.ago, **attributes), distance)
    kc_kind!(row, kind)
    themes.each { |theme| kc_assign!(row, theme, source: "pass") }
    row
  end

  def run_pass(with: provider, calls: KnowledgeConsolidation::CALLS_PER_RUN)
    with_llm_provider(with) { KnowledgeConsolidation::Pass.new(calls: calls).call }
  end

  def links = FactResolution.pluck(:issue_observation_id, :fix_observation_id, :source)
  def checked?(fact) = ConsolidationFact.find_by!(memory_observation_id: fact.id).resolutions_checked_at.present?
  def pass_set = ChangeSet.where(kind: "dream.consolidation").order(:id).last

  it "links a fix to the older issue it resolves: one pass row in the pass's change set, no review row" do
    report = run_pass

    expect(links).to eq([ [ issue.id, fix.id, "pass" ] ])
    expect(pass_set.audit_logs.where(auditable_type: "FactResolution").pluck(:action)).to eq([ "create" ])
    expect(pass_set.actor).to eq("knowledge_consolidation:#{report.id}")
    expect(MaintenanceReportRow.count).to eq(0)
    expect([ issue, fix ].map { |fact| fact.reload.status }).to all(eq("active"))
    expect(checked?(fix)).to be(true)
    expect(report.data["summary"]).to end_with(", 1 fix linked")
    expect(report.data["projects"].sole).to include("links" => 1, "fixes_linked" => 1, "fixes_unchecked" => 0)
    expect(KnowledgeConsolidationDigest.line[:summary]).to include("1 fix linked").and exclude("still to check")
  end

  it "writes nothing for any other verdict, and marks the fix checked" do
    verdicts[issue.id] = "superseded"
    report = run_pass

    expect([ links, MaintenanceReportRow.count, checked?(fix) ]).to eq([ [], 0, true ])
    expect(report.data["summary"]).not_to include("linked")
  end

  describe "what goes to the judge" do
    it "is the older active issues the fix may pair with, not yet linked: by a theme, or within the bypass" do
      near = fact!(importer, "The importer stops before the end.", "issue", "parser", days: 8, distance: 0.05)
      shared = fact!(importer, "The importer skips a row.", "issue", "file import", days: 8, distance: 0.15)
      source = fact!(app, "The importer forgets a row.", "issue", "file import", days: 8, tags: [ "fact" ])
      linked = fact!(importer, "The importer loses a row.", "issue", "file import", days: 8)
      FactResolution.create!(issue_observation: linked, fix_observation: fix, source: "operator")
      fact!(importer, "The importer reads a file twice.", "issue", "parser", days: 8, distance: 0.15)
      fact!(importer, "The importer fails on an empty file.", "issue", "file import", days: 8, distance: 0.5)
      # Held by an entity nothing joins to the fix's: the keyword paths call the two unrelated, and aren't asked here.
      apart = fact!(fs_member!(app, "SynthLedger"), "The ledger drops a row.", "issue", "file import", days: 8)
      fact!(importer, "The importer drops the first row.", "issue", "file import", days: 0)
      fact!(importer, "The importer reads rows in order.", "how_it_works", "file import", days: 8)
      fact!(importer, "The importer dropped a row.", "issue", "file import", days: 8).mark_obsolete!
      fact!(importer, "Found that the importer drops rows.", "issue", "file import", days: 8, perspective: "experience")
      fact!(importer, "The importer lost its rows.", "issue", "file import", days: 8).update_columns(content: "The importer writes rows.")

      run_pass

      expect(prompts.flat_map { |text| asked(text) }).to contain_exactly(issue.id, near.id, shared.id, source.id, apart.id)
      expect(links).to include([ linked.id, fix.id, "operator" ])
    end

    it "is never an issue that names another project" do
      fs_project!("SynthKit")
      issue.update!(content: "SynthKit drops the last row of a file.")
      kc_place!(issue, 0.0) && kc_kind!(issue, "issue")

      run_pass

      expect([ prompts, links, checked?(fix) ]).to eq([ [], [], true ])
    end

    it "reads the fix side of a stated link as a fix, whatever kind the pass gave it" do
      other = fact!(service, "The reader keeps the last row.", "how_it_works", "file import", days: 2)
      closed = fact!(importer, "The reader loses its place.", "issue", "parser", days: 8, distance: 0.5)
      FactResolution.create!(issue_observation: closed, fix_observation: other, source: "agent")

      run_pass

      expect(links).to include([ issue.id, other.id, "pass" ])
    end
  end

  it "asks nothing for a fix with no issue candidate, and marks it checked" do
    issue.mark_obsolete!

    expect(run_pass.data["calls"]).to eq(1) # the entities' labels
    expect([ prompts, checked?(fix) ]).to eq([ [], true ])
  end

  it "leaves a fix with an unjudged candidate unchecked, keeps the links it got, and asks only for the rest next time" do
    other = fact!(importer, "The importer skips a row.", "issue", "file import", days: 8)
    verdicts[other.id] = nil
    report = run_pass
    expect([ links.map(&:first), checked?(fix) ]).to eq([ [ issue.id ], false ])
    expect(report.data["digest"]).to include("1 fix still to check")

    verdicts[other.id] = "unrelated"
    run_pass
    expect(asked(prompts.last)).to eq([ other.id ])
    expect(checked?(fix)).to be(true)
  end

  it "doesn't ask again for a checked fix; an edited one is asked again, and a relabelled one only for new pairs" do
    run_pass
    run_pass
    expect(prompts.size).to eq(1)

    KnowledgeConsolidation.relabel!(app)
    kinds = { issue.id => "issue", fix.id => "fix" }
    relabel = FakeProvider.new do |prompt, **|
      prompts << prompt.to_s if judge?(prompt.to_s)
      { ok: true, text: kc_answer(prompt.to_s) { |id, _| { aspects: [ "implementation" ], themes: [ "file import" ], kind: kinds[id] } }.to_json, error: nil, latency_ms: 1.0 }
    end
    run_pass(with: relabel)
    expect([ prompts.size, checked?(fix) ]).to eq([ 1, true ])

    FactResolution.delete_all
    fix.reload.update!(content: "The importer lost the last row; it now reads to the end.")
    kc_place!(fix, 0.0)
    run_pass(with: relabel)
    expect(prompts.size).to eq(2)
  end

  describe "when no real search is possible" do
    it "leaves a fix with no embedding unchecked" do
      fix.update_columns(embedded_at: nil)

      expect(run_pass.data["digest"]).to include("1 fix still to check")
      expect([ prompts, checked?(fix) ]).to eq([ [], false ])
    end

    it "leaves a fix unchecked while an older issue has no embedding, and not for a newer one's" do
      newer = fact!(importer, "The importer drops the first row.", "issue", "file import", days: 0)
      newer.update_columns(embedded_at: nil)
      issue.update_columns(embedded_at: nil)
      run_pass
      expect([ prompts, checked?(fix) ]).to eq([ [], false ])

      kc_place!(issue, 0.0)
      run_pass
      expect([ links.size, checked?(fix) ]).to eq([ 1, true ])
    end

    it "leaves every fix unchecked with vector search off" do
      allow(EmbeddingService).to receive(:vector_enabled?).and_return(false)
      run_pass

      expect([ prompts, checked?(fix) ]).to eq([ [], false ])
    end
  end

  describe "the write" do
    let(:step) do
      match = TopicLabelMatch.new(project_id: app.id, cloud_capable: false)
      described_class.new(KnowledgeConsolidation::Labeller.new(app, match), pairing: TopicLabels::Pairing.build)
    end
    let(:judged) { with_llm_provider(provider) { step.judge(step.fixes.sole, step.candidates(step.fixes.sole)) } }

    def write! = step.write!(fix, judged, complete: true)

    it "writes nothing when the fix was edited or retired since the judge read it" do
      judged
      MemoryObservation.find(fix.id).update!(content: "The importer reads rows.")
      expect([ write!, links ]).to eq([ false, [] ])

      MemoryObservation.find(fix.id).update!(content: fix.content)
      MemoryObservation.find(fix.id).mark_obsolete!
      expect([ write!, links ]).to eq([ false, [] ])
    end

    it "links no issue edited or retired since; an edited one keeps the fix unchecked" do
      judged
      MemoryObservation.find(issue.id).update!(content: "The importer drops the first row.")
      expect([ write!, links ]).to eq([ false, [] ])

      MemoryObservation.find(issue.id).update!(content: issue.content)
      MemoryObservation.find(issue.id).mark_obsolete!
      expect([ write!, links ]).to eq([ true, [] ])
    end

    it "keeps a row the pair got since" do
      judged
      FactResolution.create!(issue_observation: issue, fix_observation: fix, source: "agent")

      expect([ write!, links ]).to eq([ true, [ [ issue.id, fix.id, "agent" ] ] ])
      expect(step.counts["links"]).to eq(0)
    end

    it "calls the judge outside any transaction of its own" do
      depth = ActiveRecord::Base.connection.open_transactions
      seen = []
      allow(Llm::Router).to receive(:client).and_wrap_original do |original, *args, **options|
        seen << ActiveRecord::Base.connection.open_transactions
        original.call(*args, **options)
      end
      run_pass

      expect(seen).to eq([ depth ])
    end
  end

  # R4-3d, answer 51: the judge's chain ends in Ollama.
  describe "a local judge" do
    before do
      app.update!(cloud_allowed: true)
      run_pass(calls: 1) # the entities' labels
      TopicLabel.update_all(decided_by: "knowledge_consolidation:1") # and no new theme to ask about
    end

    it "isn't asked while local labelling is off, and the fix waits for a cloud answer" do
      kc_enable!(local_llm: false)
      stub = kc_bridge!

      report = run_pass

      expect(stub.requests.map { |request| judge?(request.json["prompt"]) }).to eq([ true ])
      expect([ prompts, links, checked?(fix) ]).to eq([ [], [], false ])
      expect(report.data["digest"]).to include("1 fix still to check").and exclude("not linked")
    end

    it "is asked with it on" do
      kc_bridge!
      run_pass

      expect([ prompts.size, links.size, checked?(fix) ]).to eq([ 1, 1, true ])
    end

    it "leaves the step out when it is alone in the chain, and the digest says so, unless local labelling is on" do
      kc_enable!(local_llm: false)
      stub = kc_bridge!(judge: "ollama")

      report = run_pass

      expect([ stub.requests, prompts, links, checked?(fix) ]).to eq([ [], [], [], false ])
      expect(report.data).to include("calls" => 0, "stopped" => nil)
      expect(report.data["digest"]).to include("fixes not linked (the judge chain names no cloud provider)")

      kc_enable!
      expect(run_pass.data["digest"]).to exclude("not linked")
      expect(links.size).to eq(1)
    end
  end

  describe "the budget" do
    it "waits for a project with facts still pending" do
      pending = fs_observe!(service, "Invoices are numbered per year.")
      silent = FakeProvider.new(result: { ok: true, text: "{}", error: nil, latency_ms: 1.0 })
      run_pass(with: silent)
      expect(silent.calls.map { |call| judge?(call.prompt.to_s) }).to eq([ false, false ])
      expect(checked?(fix)).to be(false)

      kc_kind!(pending, "rule")
      run_pass
      expect(links.size).to eq(1)
    end

    it "waits for a fact the anonymizer refuses only until its attempts are used up" do
      app.update!(cloud_allowed: true)
      fs_observe!(service, "The log shows ⟦ENT_3f9a⟧ twice.")

      2.times { run_pass(with: answering(cloud: true)) }
      expect([ prompts, links ]).to eq([ [], [] ])
      run_pass(with: answering(cloud: true))
      expect([ prompts.size, links.size ]).to eq([ 1, 1 ])
    end

    it "spends the calls after every project's labelling, and none when that used them up" do
      kit = fs_project!("SynthKit")
      fs_observe!(fs_member!(kit, "SynthKitStore"), "The store keeps a ledger.")
      order = []
      tracking = FakeProvider.new do |prompt, **|
        order << (judge?(prompt.to_s) ? :judge : :label)
        provider.generate(prompt, style: "concise")
      end

      expect(run_pass(with: tracking, calls: 3).data).to include("calls" => 3, "stopped" => "call cap")
      expect(order).to eq(%i[label label label])
      expect(checked?(fix)).to be(false)

      order.clear
      expect(run_pass(with: tracking).data).to include("calls" => 1, "stopped" => nil)
      expect(order).to eq(%i[judge])
    end

    it "counts one call per batch of 8, and at the cap keeps what was judged and leaves the fix unchecked" do
      batch = FactSupersede::Judge::BATCH_SIZE
      batch.times { |index| fact!(importer, "The importer loses row #{index}.", "issue", "file import", days: 8) }
      run_pass(calls: 1) # the entities' labels

      report = run_pass(calls: 1)
      expect(report.data).to include("calls" => 1, "stopped" => "call cap")
      expect([ links.size, checked?(fix) ]).to eq([ batch, false ])

      report = run_pass
      expect(report.data["calls"]).to eq(1)
      expect([ links.size, checked?(fix) ]).to eq([ batch + 1, true ])
    end

    it "stops between calls when a stop is requested, and reports its progress" do
      fact!(service, "The importer lost a row; it now keeps it.", "fix", "file import", days: 0)
      run_pass(calls: 1)
      allow(CooperativeStop).to receive(:requested?) { prompts.any? }
      progress = []

      report = StepProgress.with(->(**report) { progress << report }) { run_pass }

      expect([ prompts.size, links.size, report.data["stopped"] ]).to eq([ 1, 1, "stop requested" ])
      expect(progress).to eq([ { done: 1, total: 2, label: "Fixed-by links" } ])
      expect(report.data["digest"]).to include("1 fix still to check")
    end

    it "ends after 3 batches in a row with no answer, writing nothing" do
      4.times { |index| fact!(service, "The importer lost row #{index}; it now keeps it.", "fix", "file import", days: 0) }
      run_pass(calls: 1)
      silent = FakeProvider.new(result: down)

      report = run_pass(with: silent)

      expect(silent.calls.size).to eq(3)
      expect(report.data["stopped"]).to eq("LLM unavailable")
      expect([ links, ConsolidationFact.where.not(resolutions_checked_at: nil).count ]).to eq([ [], 0 ])
      expect(report.data["digest"]).to include("5 fixes still to check")
    end

    it "makes no call while the judge has no provider, and says what waits" do
      run_pass(calls: 1)
      allow(Llm::Router).to receive(:usable?).with(:judge, cloud_only: false).and_return(false)

      report = run_pass
      expect(report.data).to include("calls" => 0, "stopped" => nil)
      expect(report.data["digest"]).to include("1 fix still to check")
      expect(checked?(fix)).to be(false)
    end

    it "counts no call the cloud gate refused, and goes on" do
      3.times { |index| fact!(service, "The importer lost row #{index}; it now keeps it.", "fix", "file import", days: 0) }
      run_pass(calls: 1)

      report = run_pass(with: answering(cloud: true))

      expect(prompts).to be_empty
      expect(report.data).to include("calls" => 0, "stopped" => nil)
      expect(report.data["counts"]).to include("refused" => 4, "fixes_unchecked" => 4)
    end
  end

  describe "Undo" do
    def undo! = ChangeSetUndo.call(pass_set.uuid, actor: "operator:synth@127.0.0.1")

    it "removes the pass's links, and the fix isn't checked again until its text changes" do
      run_pass
      expect(undo!).to be_ok
      expect(links).to be_empty

      run_pass
      expect([ prompts.size, links ]).to eq([ 1, [] ])

      fix.reload.update!(content: "The importer lost the last row; it now reads to the end.")
      kc_place!(fix, 0.0) && kc_kind!(fix, "fix").update!(resolutions_checked_at: nil)
      run_pass
      expect(links.size).to eq(1)
    end

    it "skips a link replaced by a stronger row since, and undoes the rest" do
      other = fact!(importer, "The importer skips a row.", "issue", "file import", days: 8)
      run_pass
      expect(links.size).to eq(2)
      FactResolution.find_by!(issue_observation: issue).destroy!
      FactResolution.create!(issue_observation: issue, fix_observation: fix, source: "agent")

      result = undo!

      expect(result).to be_ok
      expect(result.message).to include("changed since")
      expect(links).to eq([ [ issue.id, fix.id, "agent" ] ])
      expect(FactResolution.where(issue_observation: other)).to be_empty
    end
  end

  it "counts the project's common themes once for the whole step" do
    kc_place!(issue, 0.15)
    3.times { |index| fact!(service, "The importer lost row #{index}; it now keeps it.", "fix", "file import", days: 0) }
    18.times { |index| fact!(service, "The ledger has row #{index}.", "rule", "ledger", days: 3, distance: 0.6) }
    allow(TopicLabelCount).to receive(:call)
    counts = 0
    listener = ->(*, payload) { counts += 1 if payload[:sql].match?(/COUNT\(DISTINCT .*topic_assignments.*GROUP BY/) }

    ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { run_pass }

    expect(links.size).to eq(4)
    expect(counts).to eq(1)
  end
end
