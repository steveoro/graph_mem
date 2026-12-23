# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3d (plan answer 50, item 4 "Aliases"): whether a new theme means a label the vocabulary has.
RSpec.describe KnowledgeConsolidation::Aliases do
  let(:app) { fs_project!("SynthApp").tap { |root| root.update!(cloud_allowed: true) } }
  let(:answers) { {} }
  let(:provider) { answering }
  let(:actor) { "knowledge_consolidation:51" }
  let(:step) { step_for(app) }

  before do
    TopicLabelSeed.ensure!
    kc_enable!(local_llm: false)
  end

  # A cloud model that answers each word asked as `answers` says (null when it doesn't), or with `text`.
  def answering(text = nil)
    FakeProvider.new(cloud: true) do |prompt, **|
      { ok: true, text: text || lists(prompt).last.index_with { |word| answers[word] }.to_json, error: nil, latency_ms: 1.0 }
    end
  end

  # @return [Array(Array<String>, Array<String>)] the labels and the words a prompt lists
  def lists(prompt) = prompt.to_s.split("Labels:\n").last.split("New words:\n").map { |part| part.scan(/^- (.+)$/).flatten }

  # A theme one fact of the project carries. The fact is on the root and classified, so a pass has nothing to label.
  def word!(label, project: app, **attributes)
    fact = fs_observe!(project, "A synthetic statement about #{label}.")
    kc_kind!(fact, "rule")
    row = kc_assign!(fact, label, source: "pass").topic_label
    row.update!(own_project_ids: (row.own_projects | [ project.id ]).sort, **attributes)
    row
  end

  def step_for(root, cloud: true) = described_class.new(root, TopicLabelMatch.new(project_id: root.id, cloud_capable: cloud), actor: actor)
  def ask(text) = with_llm_provider(answering(text)) { step.write!(step.pending, step.ask(step.pending)) }
  def run_pass(with: provider, calls: 60) = with_llm_provider(with) { KnowledgeConsolidation::Pass.new(calls: calls).call }
  def seed(key) = TopicLabel.find_by!(key: key)

  describe "the prompt" do
    it "asks for the same topic only, the labels and the words as data, in the project's scope" do
      word!("permissions check")
      prompt = step.prompt(step.pending)

      labels = (TopicLabelSeed::ASPECTS + TopicLabelSeed::THEMES).sort
      expect(prompt.to_s).to eq("#{described_class::INTRO}#{labels.map { |label| "- #{label}\n" }.join}New words:\n- permissions check\n")
      expect(prompt.segments.select { |segment| segment.kind == :data }.map(&:text)).to eq([ *labels, "permissions check" ])
      expect(prompt.scope.project_ids).to eq([ app.id ])
      with_llm_provider(provider) { step.ask(step.pending) }
      expect(provider.calls.sole.options).to eq(num_predict: 2048, format: "json", timeout: 420)
    end

    it "lists a label or a word only when the project's prompts may, under the cloud rule" do
      kit = fs_project!("SynthKit")
      fs_member!(app, "SynthLedger")
      word!("billing run", status: "adopted")
      word!("kit internals", project: kit, status: "adopted")
      word!("synthledger sync", status: "adopted")
      word!("invoice number")
      word!("kit codename", project: kit)
      word!("synthledger export")

      labels, words = lists(step.prompt(step.pending))
      expect(labels).to include("billing run", "testing", "authorization").and exclude("kit internals", "synthledger sync")
      expect(words).to eq([ "invoice number" ])
    end

    it "takes only undecided counting themes no pass asked about" do
      word!("one", decided_at: Time.current)
      word!("two", decided_by: actor)
      word!("three", status: "adopted")
      word!("four", status: "ignored")
      word!("five", status: "variant", variant_of: seed("cache"))
      open = word!("six", source: "agent")

      expect(step.pending).to eq([ open ])
    end
  end

  describe "the answer" do
    let!(:permissions) { word!("permissions check") }
    let!(:billing) { word!("billing run") }

    it "makes a yes the label's alias, an aspect's too, and leaves a none counting, each with the pass's mark" do
      other = word!("doc pages")

      expect(ask({ "Permissions  checks" => "Authorizations", "billing run" => nil, "doc pages" => "documentation" }.to_json)).to be(true)
      expect(permissions.reload).to have_attributes(status: "variant", variant_of: seed("authorization"), decided_by: actor, decided_at: nil)
      expect(other.reload).to have_attributes(status: "variant", variant_of: seed("documentation"), label_group: "theme")
      expect(billing.reload).to have_attributes(status: "counting", variant_of_id: nil, decided_by: actor, decided_at: nil)
      expect([ permissions, billing ].map(&:found_by_pass?)).to eq([ true, false ])
      expect(step).to have_attributes(made: [ "permissions check: authorization", "doc pages: documentation" ], answered: 3)
      expect(step_for(app).pending).to be_empty
    end

    it "is no answer for a word left out, given in two forms, or given anything but null or a label of the list" do
      rows = -> { TopicLabel.order(:id).map(&:attributes) }
      expect do
        [ {}, { "billing run" => "docs", "permissions check" => "access rules" }, { "billing run" => "null", "permissions check" => [ "authorization" ] },
          { "billing run" => nil, "billing runs" => nil, "cache" => "search" } ].each { |answer| expect(ask(answer.to_json)).to be(true) }
      end.not_to(change(&rows))
      expect(step.answered).to eq(0)
    end

    it "isn't used when it has another shape, or a key twice" do
      [ "none of them", "[]", '"cache"', '{"billing run": null, "billing run": "cache"}' ].each { |text| expect(ask(text)).to be(false) }
      expect(TopicLabel.where.not(decided_by: nil)).to be_empty
    end

    it "writes nothing over what the operator decided while the call ran, on the word or on its label" do
      late = word!("late word")
      words = step.pending
      TopicLabelDecision.rename(TopicLabel.find(billing.id), "invoice run")
      TopicLabelDecision.merge(TopicLabel.find(seed("authorization").id), seed("security"))
      TopicLabelDecision.ignore(TopicLabel.find(late.id))
      decided = TopicLabel.order(:id).map(&:attributes)

      expect(step.write!(words, { "permissions check" => "authorization", "billing run" => "cache", "late word" => nil }.to_json)).to be(true)
      expect(TopicLabel.order(:id).map(&:attributes)).to eq(decided)
      expect(step).to have_attributes(made: [], answered: 0)
    end
  end

  describe "in a pass" do
    it "asks once per word, after the labelling and before the links, and names the aliases in the digest only" do
      word!("permissions check")
      word!("billing run")
      answers["permissions check"] = "authorization"
      fs_observe!(fs_member!(app, "SynthBilling"), "Invoices are numbered per year.")
      order = []
      allow(KnowledgeConsolidation::Resolutions).to receive(:new).and_wrap_original { |original, *args, **options| order << :links && original.call(*args, **options) }
      labelling = kc_provider { { aspects: [ "implementation" ], kind: "rule" } }
      tracking = FakeProvider.new(cloud: true) do |prompt, **|
        order << (prompt.include?("New words:") ? :aliases : :labels)
        (order.last == :aliases ? provider : labelling).generate(prompt, style: "concise")
      end

      report = run_pass(with: tracking)

      expect(order).to eq(%i[labels labels aliases links])
      expect(report.data).to include("calls" => 3, "counts" => include("aliases" => 1, "words_pending" => 0))
      expect(report.data["projects"].sole).to include("aliases" => 1, "words_pending" => 0)
      expect(report.data["summary"]).to eq("Consolidation: 1 facts and 1 entities labelled in SynthApp")
      expect(KnowledgeConsolidationDigest.line[:summary]).to include("; 1 alias found (permissions check: authorization)").and exclude("still to ask")
      expect(seed("permissions check").decided_by).to eq("knowledge_consolidation:#{report.id}")

      expect(run_pass(with: tracking).data).to include("calls" => 0)
    end

    it "names three aliases at most, then counts" do
      %w[one two three four five].each { |word| answers[word!(word).label] = "cache" }

      expect(run_pass.data["digest"]).to include("5 aliases found (one: cache, two: cache, three: cache and 2 more)")
    end

    it "gives the summaries the label an alias made in the same pass reads as" do
      16.times { |index| kc_kind!(fs_observe!(app, "Synthetic rule number #{index}."), "rule") }
      5.times { word!("permissions check") }
      answers["permissions check"] = "authorization"
      summing = FakeProvider.new(cloud: true) do |prompt, **|
        prompt.include?("New words:") ? provider.generate(prompt, style: "concise") : { ok: true, text: { summary: "Who may do what." }.to_json, error: nil, latency_ms: 1.0 }
      end

      expect(run_pass(with: summing).data).to include("calls" => 2)
      expect(TopicSummary.sole.topic_label).to eq(seed("authorization"))
    end

    it "never asks again about a word whose alias the operator took back" do
      word = word!("permissions check")
      answers["permissions check"] = "authorization"
      run_pass
      Current.set(actor: "operator:synth@127.0.0.1") { TopicLabelDecision.restore(word.reload) }

      expect(word.reload).to have_attributes(status: "counting", decided_by: "operator:synth@127.0.0.1", decided_at: be_present, found_by_pass?: false)
      expect(run_pass.data).to include("calls" => 0)
      expect(word.reload.status).to eq("counting")
    end

    it "asks one call of 50 words per project and pass, and none past the call cap" do
      52.times { |index| word!("topic w#{index}x") }
      word!("kit topic", project: fs_project!("SynthKit").tap { |root| root.update!(cloud_allowed: true) })

      report = run_pass(calls: 1)
      expect(lists(provider.calls.sole.prompt).last.size).to eq(50)
      expect(report.data).to include("calls" => 1, "stopped" => "call cap", "counts" => include("aliases" => 0, "words_pending" => 3))
      expect(report.data["digest"]).to include("3 new words still to ask about")

      expect(run_pass.data).to include("calls" => 2, "stopped" => nil, "counts" => include("words_pending" => 0))
    end

    it "asks about a word two projects use in the first one only" do
      word!("billing run")
      word!("billing run", project: fs_project!("SynthKit").tap { |root| root.update!(cloud_allowed: true) })

      expect(run_pass.data).to include("calls" => 1)
    end

    it "leaves the words unmarked after a refusal, a failure or an answer of another shape" do
      word!("billing run")
      expect(run_pass(with: answering("no JSON")).data["counts"]).to include("failed_batches" => 1, "words_pending" => 1)
      down = FakeProvider.new(cloud: true, result: { ok: false, text: "", error: "connection refused", latency_ms: 1.0 })
      expect(run_pass(with: down).data["counts"]).to include("failed_batches" => 1, "words_pending" => 1)
      word!("⟦ENT_3f9a⟧ rows")
      expect(run_pass.data).to include("calls" => 0, "counts" => include("refused" => 1, "words_pending" => 2))

      expect(TopicLabel.where.not(decided_by: nil)).to be_empty
    end

    # The kickoff's numbers: a local model called nearly every word an alias.
    it "never asks a local model, with local labelling on or off" do
      word!("billing run")
      local = FakeProvider.new(result: { ok: true, text: { "billing run" => "cache" }.to_json, error: nil, latency_ms: 1.0 })
      [ true, false ].each do |on|
        kc_enable!(local_llm: on)
        AppSettings.llm_chain_consolidation = "ollama"
        expect(run_pass(with: local).data).to include("calls" => 0, "counts" => exclude("words_pending"))
        kc_bridge!
        expect(run_pass(with: local).data).to include("calls" => 1, "counts" => include("failed_batches" => 1, "words_pending" => 1))
      end
      expect(local.calls).to be_empty

      kc_enable!
      app.update!(cloud_allowed: false)
      expect(run_pass(with: local).data["calls"]).to eq(0)
    end
  end
end
