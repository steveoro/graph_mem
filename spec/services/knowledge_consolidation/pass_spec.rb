# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1a: one pass over the projects, its limits, the cloud rule, its change set and its Undo.
RSpec.describe KnowledgeConsolidation::Pass do
  let(:app) { fs_project!("SynthApp") }
  let(:billing) { fs_member!(app, "SynthBilling") }
  let(:rule) { ->(_id, _text) { { aspects: [ "implementation" ], themes: [ "billing run" ], kind: "how_it_works" } } }
  let(:provider) { kc_provider(&rule) }

  before { kc_enable! }

  def run_pass(with: provider, calls: KnowledgeConsolidation::CALLS_PER_RUN)
    with_llm_provider(with) { described_class.new(calls: calls).call }
  end

  def facts!(entity, count) = Array.new(count) { |index| fs_observe!(entity, "#{entity.name} statement number #{index}.") }

  it "labels a project's facts, then its entities, and reports what it did" do
    fact = fs_observe!(billing, "Invoices are numbered per year.")

    report = run_pass

    expect(kc_labels(fact)).to eq([ "billing run", "implementation" ])
    expect(kc_labels(billing)).to eq([ "implementation" ])
    expect(report).to have_attributes(report_type: "knowledge_consolidation_run")
    expect(report.data).to include("calls" => 2, "stopped" => nil, "skipped" => [],
                                   "summary" => "Consolidation: 1 facts and 1 entities labelled in SynthApp, 1 new themes")
    expect(provider.calls.map(&:options)).to all(eq(num_predict: 2048, format: "json", timeout: 420))
  end

  describe "the cloud rule" do
    let(:kit) { fs_project!("SynthKit") }

    before do
      app.update!(cloud_allowed: true)
      fs_observe!(billing, "Invoices are numbered per year.")
      fs_observe!(fs_member!(kit, "SynthKitStore"), "The store keeps a ledger.")
    end

    it "skips a project not allowed to the cloud and names it, unless local labelling is on" do
      kc_enable!(local_llm: false)
      report = run_pass(with: kc_provider(cloud: true, &rule))

      expect(report.data["skipped"]).to eq([ "SynthKit: not labelled (cloud off)" ])
      expect(report.data["digest"]).to include("SynthKit: not labelled (cloud off)")
      expect(TopicAssignment.where(memory_observation_id: MemoryObservation.where(memory_entity_id: kit.id).select(:id))).to be_empty

      kc_enable!(local_llm: true)
      expect(run_pass(with: kc_provider(&rule)).data["skipped"]).to eq([])
      expect(ConsolidationFact.count).to eq(2)
    end

    it "skips every project when the chain names no cloud provider and local labelling is off" do
      kc_enable!(local_llm: false)

      expect(run_pass.data["skipped"]).to contain_exactly("SynthApp: not labelled (cloud off)", "SynthKit: not labelled (cloud off)")
      expect(provider.calls).to be_empty
    end

    it "scopes each batch to its project alone" do
      kit.update!(cloud_allowed: true)
      scopes = []
      allow(Llm::Router).to receive(:generate).and_wrap_original do |original, task, prompt, **options|
        scopes << prompt.scope.project_ids
        original.call(task, prompt, **options)
      end

      run_pass(with: kc_provider(cloud: true, &rule))

      # Its facts, its entities and its new theme (R4-3d).
      expect(scopes).to match_array([ [ app.id ], [ kit.id ] ] * 3)
    end
  end

  # R4-3d, answer 51: a chain that ends in Ollama, and a cloud call that fails or is refused.
  describe "a local model's answers" do
    let(:rule) { ->(_id, _text) { { aspects: [ "implementation" ], themes: [ "factory" ], kind: "how_it_works" } } }
    let!(:fact) { fs_observe!(billing, "Invoices are numbered per year.") }

    before { app.update!(cloud_allowed: true) }

    it "are never asked for while local labelling is off: the call failed and its facts wait, with no attempt" do
      kc_enable!(local_llm: false)
      stub = kc_bridge!

      report = run_pass

      expect(provider.calls).to be_empty
      expect(stub.requests.size).to eq(2)
      expect(report.data).to include("calls" => 2, "counts" => include("failed_batches" => 2, "pending" => 2))
      expect([ ConsolidationFact.count, TopicAssignment.count ]).to eq([ 0, 0 ])
    end

    it "don't hide a refused cloud call while it is off" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) # the budget's counters
      kc_enable!(local_llm: false)
      AppSettings.llm_budget_consolidation_calls = 1
      kc_bridge! { |request| [ 200, { ok: true, text: kc_answer(request.json["prompt"], &rule).to_json, failure_class: nil } ] }

      expect(run_pass.data).to include("calls" => 1, "counts" => include("refused" => 1, "facts" => 1))
      expect(provider.calls).to be_empty
      expect(kc_labels(fact)).to eq([ "factory", "implementation" ])
    end

    it "are stored as before with it on" do
      kc_bridge!

      expect(run_pass.data).to include("calls" => 2, "counts" => include("facts" => 1, "entities" => 1))
      expect(provider.calls.size).to eq(2)
      expect(kc_labels(fact)).to eq([ "factory", "implementation" ])
    end
  end

  it "labels only the projects the setting names" do
    fs_observe!(billing, "Invoices are numbered per year.")
    fs_observe!(fs_member!(fs_project!("SynthKit"), "SynthKitStore"), "The store keeps a ledger.")
    kc_enable!(projects: " synthkit ")

    report = run_pass

    expect(report.data["projects"].map { |project| project["name"] }).to eq([ "SynthKit" ])
    expect(ConsolidationFact.joins(:memory_observation).where(memory_observations: { memory_entity_id: billing.id })).to be_empty
  end

  it "stops at the call cap and leaves the rest pending" do
    facts!(billing, 45)

    report = run_pass(calls: 2)

    expect(provider.calls.size).to eq(2)
    expect(report.data).to include("stopped" => "call cap")
    expect(ConsolidationFact.count).to eq(40)
  end

  it "stops between calls when a stop is requested" do
    facts!(billing, 45)
    allow(CooperativeStop).to receive(:requested?) { provider.calls.any? }

    report = run_pass

    expect(provider.calls.size).to eq(1)
    expect(ConsolidationFact.count).to eq(20)
    expect(report.data["stopped"]).to eq("stop requested")
    expect(report.data["growth"]).to be_nil
  end

  # R4-1b, step 5: the vocabulary's count runs last, with no LLM call, and the digest names what it adopted.
  it "counts the vocabulary last and names its adoptions in the digest" do
    shop = fs_project!("SynthShop")
    holders = [ billing, fs_member!(app, "SynthLedger"), fs_member!(shop, "SynthCart") ]
    Array.new(10) { |index| kc_assign!(fs_observe!(holders[index % 3], "Retries number #{index}."), "retry policy", source: "agent") }
    kc_enable!(projects: "SynthApp")

    report = run_pass

    expect(provider.calls.size).to eq(2)
    expect(report.data["growth"]).to include("adopted" => [ "retry policy" ], "folded" => [])
    expect(report.data["digest"]).to include("themes adopted: 1, folded: 0")
    expect(TopicLabel.find_by!(key: "retry policy")).to have_attributes(status: "adopted", uses: 10, holders: 3, projects: 2)
  end

  it "ends after 3 batches in a row with no answer, writing nothing" do
    facts!(billing, 90)
    down = FakeProvider.new(result: { ok: false, text: "", error: "connection refused", latency_ms: 1.0 })

    report = run_pass(with: down)

    expect(down.calls.size).to eq(3)
    expect(report.data["stopped"]).to eq("LLM unavailable")
    expect(report.data["digest"]).to include("LLM unavailable, 91 pending")
    expect([ TopicAssignment.count, ConsolidationFact.count, ConsolidationEntity.count, ChangeSet.count ]).to eq([ 0, 0, 0, 0 ])
  end

  it "says the LLM is unavailable when the third batch with no answer is the pass's last" do
    facts!(billing, 59)
    down = FakeProvider.new(result: { ok: false, text: "", error: "connection refused", latency_ms: 1.0 })

    report = run_pass(with: down)

    expect(down.calls.size).to eq(3)
    expect(report.data["stopped"]).to eq("LLM unavailable")
    expect(report.data["digest"]).to include("LLM unavailable")
  end

  it "counts an attempt for each fact of a batch whose answer has nothing usable" do
    facts!(billing, 3)

    run_pass(with: FakeProvider.new(result: { ok: true, text: "I can't label these.", error: nil, latency_ms: 1.0 }))

    expect(ConsolidationFact.pluck(:attempts)).to eq([ 1, 1, 1 ])
    expect(ConsolidationEntity.pluck(:attempts)).to eq([ 1 ])
  end

  # R4-3d: a text that reads like one of the anonymizer's tokens refuses the whole prompt.
  describe "a batch the anonymizer refuses" do
    let(:rule) { ->(_id, _text) { { aspects: [ "implementation" ], themes: [ "factory" ], kind: "how_it_works" } } }
    let(:provider) { kc_provider(cloud: true, &rule) }
    let(:masked) { "The log shows ⟦ENT_3f9a⟧ twice." }

    before do
      kc_enable!(local_llm: false)
      app.update!(cloud_allowed: true)
    end

    def state(fact) = ConsolidationFact.find_by(memory_observation_id: fact.id)

    it "is halved until the refused fact is alone: the others are labelled, it gets an attempt, and three stamp it" do
      others = facts!(billing, 4)
      refused = fs_observe!(billing, masked)
      others += facts!(billing, 3)

      report = run_pass

      expect(others.map { |fact| kc_labels(fact) }).to all(eq([ "factory", "implementation" ]))
      expect(state(refused)).to have_attributes(attempts: 1, classified_at: nil)
      # 8 facts: a half of 4, a quarter of 2 and the fact beside the refused one, then the entities.
      expect(report.data).to include("calls" => 4, "stopped" => nil, "counts" => include("facts" => 7, "refused" => 1, "pending" => 1))
      expect(provider.calls.map(&:prompt)).to all(exclude("The log shows")) # the refused text; a random mask may be 3f9a too

      expect(run_pass.data).to include("calls" => 0, "counts" => include("refused" => 1))
      run_pass
      expect(state(refused)).to have_attributes(attempts: 3, classified_at: be_present, kind: nil)
      expect(run_pass.data["counts"]).to include("pending" => 0).and exclude("refused")
    end

    it "of one fact, or of entities, costs no call and gives the refused one its attempt" do
      refused = fs_observe!(billing, masked)
      ledger = fs_member!(app, "SynthLedger").tap { |entity| entity.update!(description: masked) }

      expect(run_pass.data).to include("calls" => 1, "counts" => include("refused" => 2, "entities" => 1))
      expect(state(refused)).to have_attributes(attempts: 1, classified_at: nil)
      expect(ConsolidationEntity.find_by!(memory_entity: ledger)).to have_attributes(attempts: 1, classified_at: nil)
      expect(kc_labels(billing)).to eq([ "implementation" ])
    end

    it "records nothing when the prompt is refused without any item too" do
      facts!(billing, 3)
      TopicLabel.create!(label: "⟦sync⟧ window", label_group: "theme", status: "adopted", source: "learned", own_project_ids: [ app.id ])

      expect(run_pass.data).to include("calls" => 1, "counts" => include("refused" => 1, "entities" => 1, "pending" => 3))
      expect(ConsolidationFact.count).to eq(0)
    end

    it "stops between its halves at the call cap, or when a stop is requested" do
      facts!(billing, 3)
      fs_observe!(billing, masked)

      expect(run_pass(calls: 1).data).to include("calls" => 1, "stopped" => "call cap")
      expect(ConsolidationFact.pluck(:attempts)).to eq([ 0, 0 ])

      allow(CooperativeStop).to receive(:requested?) { provider.calls.size > 1 }
      expect(run_pass.data).to include("calls" => 1, "stopped" => "stop requested")
      expect(ConsolidationFact.pluck(:attempts)).to eq([ 0, 0, 0 ])
    end

    it "isn't split when the cloud gate refuses it" do
      kc_enable!
      app.update!(cloud_allowed: false)
      facts!(billing, 3)

      expect(run_pass.data).to include("calls" => 0, "counts" => include("refused" => 2, "pending" => 4))
      expect(ConsolidationFact.count).to eq(0)
    end
  end

  describe "the change set and its Undo" do
    let!(:facts) { facts!(billing, 3) }

    def pass_set = ChangeSet.find_by!(kind: "dream.consolidation")

    it "records one dream.consolidation set with an audit row per assignment, which Undo removes" do
      report = run_pass
      set = pass_set

      expect(set).to have_attributes(actor: "knowledge_consolidation:#{report.id}", undo_strategy: "audit", summary: report.data["summary"])
      expect(set.audit_logs.where(auditable_type: "TopicAssignment", action: "create").count).to eq(TopicAssignment.count)
      expect(TopicAssignment.count).to eq(7)

      expect(ChangeSetUndo.call(set.uuid, actor: "operator:synth@127.0.0.1")).to be_ok
      expect(TopicAssignment.count).to eq(0)
    end

    it "restores the pass labels a later pass replaced" do
      run_pass
      facts.first.update!(content: "Invoices are numbered per series.")
      run_pass(with: kc_provider { |_id, _text| { aspects: [ "data model" ], kind: "decision" } })
      second = ChangeSet.where(kind: "dream.consolidation").order(:id).last

      expect(kc_labels(facts.first)).to eq([ "data model" ])
      expect(ChangeSetUndo.call(second.uuid, actor: "operator:synth@127.0.0.1")).to be_ok
      expect(kc_labels(facts.first)).to eq([ "billing run", "implementation" ])
    end

    it "is not blocked by an assignment removed since, skips one given again since, and undoes the rest" do
      run_pass
      removed = TopicAssignment.find_by!(memory_observation: facts.first, topic_label: TopicLabel.find_by!(key: "billing run"))
      removed.destroy!
      given = TopicAssignment.find_by!(memory_observation: facts.second, topic_label: TopicLabel.find_by!(key: "billing run"))
      given.destroy!
      TopicAssignment.create!(topic_label_id: given.topic_label_id, memory_observation: facts.second, source: "operator")

      result = ChangeSetUndo.call(pass_set.uuid, actor: "operator:synth@127.0.0.1")

      expect(result).to be_ok
      expect(result.message).to include("topic assignments changed since")
      expect(TopicAssignment.pluck(:source)).to eq([ "operator" ])
    end

    it "asks nothing again after an Undo, and Relabel asks again, keeping the operator's and agents' labels" do
      run_pass
      ChangeSetUndo.call(pass_set.uuid, actor: "operator:synth@127.0.0.1")
      kc_assign!(facts.first, "ledger", source: "operator")
      kc_assign!(facts.second, "audit trail", source: "agent")

      again = kc_provider(&rule)
      run_pass(with: again)
      expect(again.calls).to be_empty

      expect(KnowledgeConsolidation.relabel!(app)).to eq(facts: 3, entities: 1)
      run_pass(with: again)
      expect(again.calls.size).to eq(2)
      expect(kc_labels(facts.first)).to eq([ "billing run", "implementation", "ledger" ])
      expect(kc_labels(facts.second)).to eq([ "audit trail", "billing run", "implementation" ])
    end
  end
end
