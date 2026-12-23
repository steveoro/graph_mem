# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3a, plan item 6: the summaries of a long list's labels, and the pass's step 4.
RSpec.describe KnowledgeConsolidation::Summarizer do
  let(:app) { fs_project!("SynthApp") }
  let(:hub) { fs_member!(app, "SynthApp Conventions", "BestPractice") }
  let(:release) { TopicLabel.find_by!(key: "release") }
  let(:provider) { FakeProvider.new(result: { ok: true, text: { summary: "  Each release bumps\nthe minor version. " }.to_json, error: nil, latency_ms: 1.0 }) }

  before do
    TopicLabelSeed.ensure!
    kc_enable!
  end

  def step = described_class.new(app, TopicLabelMatch.new(project_id: app.id, cloud_capable: false))

  def run_step(with: provider)
    with_llm_provider(with) do
      current = step
      current.prune!
      # As the pass does: a refusal isn't an answer to write.
      current.pending.map { |group| (text = current.ask(group)).is_a?(String) && current.write!(group, text) }
    end
  end

  # Every fact classified, so a pass has nothing to label.
  def fact!(content, *labels, entity: hub)
    fs_observe!(entity, content).tap do |fact|
      labels.each { |label| kc_assign!(fact, label, source: "pass") }
      kc_kind!(fact, "rule")
    end
  end

  # 21 facts: `count` release ones, four testing ones and the rest unlabelled.
  def long_list!(count = 6)
    Array.new(count) { |index| fact!("Release rule number #{index}.", "release") } +
      Array.new(4) { |index| fact!("Testing rule number #{index}.", "testing") } +
      Array.new(17 - count) { |index| fact!("Synthetic rule number #{index}.") }
  end

  def answer(text) = FakeProvider.new(result: { ok: true, text: text, error: nil, latency_ms: 1.0 })

  it "writes one summary per label on five facts of an entity with more than 20, the names and facts as data" do
    long_list!
    6.times { |index| fact!("Layout release rule number #{index}.", "release", entity: fs_member!(app, "SynthLayout #{index}")) }

    expect(run_step).to eq([ true ])
    expect(TopicSummary.sole).to have_attributes(memory_entity: hub, topic_label: release, summary: "Each release bumps the minor version.")
    prompt = step.prompt(step.send(:groups).sole)
    data = prompt.segments.select { |segment| segment.kind == :data }.map(&:text)
    expect(data).to eq([ "SynthApp Conventions", "release", *Array.new(6) { |index| "Release rule number #{index}." } ])
    expect(prompt.scope.project_ids).to eq([ app.id ])
    expect(provider.calls.sole.options).to eq(num_predict: 512, format: "json", timeout: 420)
  end

  it "asks again only once a fact's text or the group changed, and replaces the row" do
    facts = long_list!
    run_step
    expect(run_step).to eq([])

    facts.first.update!(content: "The first release rule, reworded.")
    expect(run_step(with: answer({ summary: "Reworded." }.to_json))).to eq([ true ])
    expect(TopicSummary.sole.summary).to eq("Reworded.")
    fact!("Another release rule.", "release")
    expect(run_step).to eq([ true ])
  end

  it "deletes a row whose group fell under five facts, or whose entity has 20 or fewer, and no other project's" do
    facts = long_list!(5)
    run_step
    shop = TopicSummary.create!(memory_entity: fs_project!("SynthShop"), topic_label: release, summary: "Kept.", facts_digest: "0", summarized_at: Time.current)
    TopicAssignment.find_by!(memory_observation: facts.first).destroy!
    run_step
    expect(TopicSummary.all).to eq([ shop ])

    kc_assign!(facts.first, "release", source: "operator")
    expect(run_step).to eq([ true ])
    facts.last.mark_obsolete!
    expect(run_step).to eq([])
    expect(TopicSummary.all).to eq([ shop ])
  end

  it "drops an answer of another shape or over 450 characters, and keeps the summary written before" do
    facts = long_list!
    run_step
    facts.first.update!(content: "The first release rule, reworded.")

    [ "no JSON", "[]", { text: "x" }.to_json, { summary: 5 }.to_json, { summary: " " }.to_json, { summary: "x" * 451 }.to_json ].each do |text|
      expect(run_step(with: answer(text))).to eq([ false ])
    end
    expect(TopicSummary.sole.summary).to eq("Each release bumps the minor version.")
    expect(run_step(with: answer({ summary: "x" * 450 }.to_json))).to eq([ true ])
  end

  it "cuts the facts of a big group shorter, so each is in the prompt" do
    60.times { |index| fact!("Rule #{index}: #{'a release step, ' * 40}", "release") }

    data = step.prompt(step.pending.sole).segments.select { |segment| segment.kind == :data }.map(&:text)
    expect(data.size).to eq(62)
    expect(data.drop(2)).to all(satisfy { |text| text.length <= 266 })
  end

  it "never gives a cloud-capable project's prompt a canonical label another, cloud-off project owns" do
    own = TopicLabel.create!(label: "zeta codename", label_group: "theme", status: "adopted", source: "learned", own_project_ids: [ fs_project!("SynthKit").id ])
    TopicLabel.create!(label: "synth wave", label_group: "theme", status: "variant", source: "learned", own_project_ids: [ app.id ], variant_of: own)
    21.times { |index| fact!("Synth wave rule number #{index}.", "synth wave") }
    app.update!(cloud_allowed: true)
    group = described_class.new(app, TopicLabelMatch.new(project_id: app.id, cloud_capable: true)).pending.sole

    expect(group.label.label).to eq("synth wave")
    with_llm_provider(provider) { expect(step.write!(group, step.ask(group))).to be(true) }
    expect(provider.calls.sole.prompt.to_s).not_to include("zeta")
    expect(TopicSummary.texts([ hub.id ], TopicLabels::Effective.new)).to eq([ hub.id, own.id ] => "Each release bumps the minor version.")
  end

  # A text that reads like one of the anonymizer's tokens refuses the whole prompt, at every pass.
  describe "a group with a fact the anonymizer refuses" do
    let(:provider) { FakeProvider.new(cloud: true, result: { ok: true, text: { summary: "Each release bumps the minor version." }.to_json, error: nil, latency_ms: 1.0 }) }
    let(:masked) { "The release log shows ⟦ENT_3f9a⟧ twice." }

    before do
      kc_enable!(local_llm: false)
      app.update!(cloud_allowed: true)
    end

    it "is summarized without it in one call, and asked again only once the group changes" do
      facts = long_list!
      refused = fact!(masked, "release")

      expect(run_step).to eq([ true ])
      expect(TopicSummary.sole).to have_attributes(topic_label: release, summary: "Each release bumps the minor version.")
      sent = provider.calls.sole.prompt
      expect(sent).to include(*facts.first(6).map(&:content))
      expect(sent).not_to include("3f9a")

      expect(run_step).to eq([])
      refused.update!(content: "The release log shows a name twice.")
      expect(run_step).to eq([ true ])
      expect(provider.calls.last.prompt).to include("The release log shows a name twice.")
    end

    it "leaves out one whose token is past the cut of a big group too: fewer facts are cut less" do
      40.times { |index| fact!("Rule #{index}: #{'a release step, ' * 40}", "release") }
      # 42 facts are cut at 380 characters, 41 at 390: this one's token starts at 384.
      fact!("#{'x' * 360} #{masked}", "release")
      fact!(masked, "release")

      expect(run_step).to eq([ true ])
      expect(provider.calls.sole.prompt).not_to include("3f9a", "xxx")
    end

    it "sends nothing when every fact is refused, or the prompt is without any fact" do
      long_list!(0)
      6.times { |index| fact!("#{masked} Case #{index}.", "release") }
      expect(run_step).to eq([ false ])

      MemoryObservation.where("content LIKE ?", "%Case%").find_each { |fact| fact.update!(content: "Release case #{fact.id}.") }
      hub.update!(name: "SynthApp ⟦ENT_3f9a⟧")
      expect(Llm::CloudCall).to receive(:anonymizer_refuses?).once.and_call_original
      expect(run_step).to eq([ false ])
      expect([ provider.calls, TopicSummary.count ]).to eq([ [], 0 ])
    end
  end

  describe "the pass's step 4" do
    def run_pass(with: provider, calls: 60) = with_llm_provider(with) { KnowledgeConsolidation::Pass.new(calls: calls).call }

    # The entities classified too: the pass's only calls are the summaries'.
    before do
      long_list!
      5.times { |index| fact!("Backup rule number #{index}.", "backup") }
      state = { content_sha: KnowledgeConsolidation.entity_sha(hub.name, hub.entity_type, hub.description), classified_at: Time.current }
      ConsolidationEntity.create!(memory_entity: hub, **state)
    end

    it "writes them after the links, within the calls left, and says how many" do
      report = run_pass(calls: 1)
      expect(report.data).to include("calls" => 1, "stopped" => "call cap", "summary" => "Consolidation: 0 facts and 0 entities labelled in SynthApp, 1 summary")
      expect(report.data["digest"]).to include("1 summary still to write")
      expect(report.data["projects"].sole).to include("summaries" => 1, "summaries_pending" => 1)

      expect(run_pass.data).to include("calls" => 1, "stopped" => nil)
      expect(TopicSummary.count).to eq(2)
      expect(run_pass.data).to include("calls" => 0, "summary" => "Consolidation: 0 facts and 0 entities labelled in SynthApp")
      expect(ChangeSet.where(kind: "dream.consolidation")).to be_empty
    end

    # R4-3d, answer 51.
    it "asks no local model after a failed cloud call, unless local labelling is on" do
      app.update!(cloud_allowed: true)
      kc_bridge!
      kc_enable!(local_llm: false)
      expect(run_pass.data).to include("calls" => 2, "counts" => include("failed_batches" => 2, "summaries_pending" => 2))
      expect([ provider.calls, TopicSummary.count ]).to eq([ [], 0 ])

      kc_enable!
      run_pass
      expect(TopicSummary.count).to eq(2)
    end

    it "counts no refusal for a group summarized without the fact the anonymizer refuses" do
      kc_enable!(local_llm: false)
      app.update!(cloud_allowed: true)
      fact!("The release log shows ⟦ENT_3f9a⟧ twice.", "release")

      cloud = FakeProvider.new(cloud: true, result: { ok: true, text: { summary: "Short." }.to_json, error: nil, latency_ms: 1.0 })
      expect(run_pass(with: cloud).data).to include("calls" => 2, "counts" => include("summaries" => 2, "summaries_pending" => 0).and(exclude("refused")))
    end

    it "counts an answer it can't use like an empty batch, and sends nothing the cloud gate refuses" do
      expect(run_pass(with: answer("no JSON")).data["counts"]).to include("failed_batches" => 2, "summaries" => 0, "summaries_pending" => 2)

      allow(KnowledgeConsolidation).to receive(:ask).and_return(:refused)
      expect(run_pass.data).to include("calls" => 0, "counts" => include("refused" => 2))
      expect(TopicSummary.count).to eq(0)
    end
  end
end
