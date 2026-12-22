# frozen_string_literal: true

require "rails_helper"

# Dream State R4-2 (plan item 7): the judge is told the kinds and the shared labels, as data, and may answer `resolves`
# for a fix and an older issue only.
RSpec.describe FactSupersede::Judge, "labels, kinds and resolves" do
  let(:app) { fs_project!("SynthApp") }
  let(:service) { fs_member!(app, "SynthService") }
  let!(:issue) { fs_observe!(service, "The importer drops the last row of a file.", created_at: 3.days.ago) }
  let!(:other) { fs_observe!(service, "The importer reads files of 10 MB.", created_at: 2.days.ago) }
  let!(:fix) { fs_fact!(service, "The importer dropped the last row; it now reads up to the end of the file.") }
  let(:prompts) { [] }
  let(:answer) { [] }
  let(:provider) { answering }

  before { kc_enable! }

  def answering(cloud: false)
    FakeProvider.new(cloud: cloud) do |prompt, **|
      prompts << prompt.to_s
      { ok: true, text: answer.to_json, error: nil, latency_ms: 1.0 }
    end
  end

  def candidates(*rows)
    rows.map { |row| FactSupersede::Candidate.new(observation: row, score: 0.8, distance: 0.12, scoped: true, polarity_flip: false, level: "unclear") }
  end

  def judge(*rows, with: provider) = with_llm_provider(with) { described_class.call(fix, candidates(*rows)) }

  def verdict(row, verdict) = { id: row.id, verdict: verdict, confidence: 0.9, reason: "It names the last row." }

  # @return [Array<Llm::Prompt::Segment>] of the one prompt sent
  def segments(*rows)
    sent = nil
    allow(Llm::Router).to receive(:generate).and_wrap_original do |original, task, prompt, **options|
      sent = prompt
      original.call(task, prompt, **options)
    end
    judge(*rows)
    sent.segments
  end

  it "sends main's prompt, byte for byte, when no fact of the batch has a label or a kind, and with the feature off" do
    judge(issue, other)
    AppSettings.knowledge_consolidation_enabled = false
    judge(issue, other)
    [ [ issue, "issue" ], [ fix, "fix" ] ].each { |fact, kind| kc_kind!(fact, kind) && kc_assign!(fact, "file import", source: "pass") }
    judge(issue, other)

    expect(prompts.uniq.size).to eq(1)
    expect(prompts.first).to include('"verdict": "superseded" | "still_valid" | "unrelated", ')
    expect(prompts.first).not_to match(/HINTS|resolves/)
  end

  it "gives the known kinds and the shared labels, aspects first, as one data segment before the statements" do
    TopicLabelSeed.ensure!
    [ issue, other, fix ].each { |fact| kc_assign!(fact, "file import", source: "pass") }
    [ issue, fix ].each { |fact| kc_assign!(fact, "implementation", source: "pass") }
    kc_assign!(issue, "parser", source: "agent")
    kc_kind!(issue, "issue")
    kc_kind!(fix, "fix")

    list = segments(issue, other)
    index = list.index { |segment| segment.text.start_with?("\n\nHINTS") }

    expect(list[index].kind).to eq(:trusted)
    expect(list[index + 1].kind).to eq(:data)
    expect(JSON.parse(list[index + 1].text)).to eq(
      "fact_kind" => "fix", "statements" => [ { "id" => issue.id, "kind" => "issue", "shared_labels" => [ "implementation", "file import" ] },
                                              { "id" => other.id, "shared_labels" => [ "file import" ] } ]
    )
    expect(list.select { |segment| segment.kind == :trusted }.map(&:text).join).not_to include("file import")
    expect(list.map(&:text).index { |text| text.include?("STATEMENTS:") }).to be > index + 1
  end

  it "offers resolves for an older issue when the fact is a fix, and accepts it there" do
    kc_kind!(issue, "issue")
    kc_kind!(fix, "fix")
    answer.replace([ verdict(issue, "resolves"), verdict(other, "still_valid") ])

    expect(judge(issue, other).map { |found| [ found.verdict, found.judged ] }).to eq([ [ "resolves", true ], [ "still_valid", true ] ])
    expect(prompts.sole).to include("these statements report an issue: #{issue.id}. ", '| "unrelated" | "resolves"')
  end

  it "takes resolves as an unknown verdict for any other pair: the candidate is unjudged" do
    kc_kind!(issue, "issue")
    kc_kind!(fix, "fix")
    newer = fs_observe!(service, "The importer drops the first row of a file.").tap { |row| kc_kind!(row, "issue") }
    answer.replace([ verdict(issue, "still_valid"), verdict(other, "resolves"), verdict(newer, "resolves") ])
    expect(judge(issue, other, newer).map(&:verdict)).to eq(%w[still_valid unjudged unjudged])

    kc_kind!(fix, "how_it_works")
    answer.replace([ verdict(issue, "resolves") ])
    expect(judge(issue).sole).to have_attributes(verdict: "unjudged", judged: false)
    expect(prompts.last).to include('"kind":"issue"')
    expect(prompts.last).not_to include("resolves")
  end

  describe "the cloud rule for labels" do
    let(:kit) { fs_project!("SynthKit") }

    before do
      app.update!(cloud_allowed: true)
      [ issue, fix ].each { |fact| kc_assign!(fact, "file import", source: "pass") }
      TopicLabel.find_by!(key: "file import").update!(own_project_ids: [ app.id ])
    end

    # Another project's own words, which this project's label folds into.
    def fold_into!(form)
      row = TopicLabel.create!(label: form, label_group: "theme", status: "adopted", source: "learned", own_project_ids: [ kit.id ])
      TopicLabel.find_by!(key: "file import").update!(status: "variant", variant_of: row)
    end

    it "never sends a cloud-off project's label to the cloud, and shows it to a local model" do
      fold_into!("ledger loading")

      judge(issue, with: answering(cloud: true))
      expect(prompts.sole).to include("file import")
      expect(prompts.sole).not_to include("ledger loading")

      judge(issue)
      expect(prompts.last).to include("ledger loading")
    end

    it "leaves out a label that holds a member's name of a project that uses it" do
      kit.update!(cloud_allowed: true)
      fs_member!(kit, "SynthLedger")
      fold_into!("synthledger loading")

      judge(issue, with: answering(cloud: true))

      expect(prompts.sole).not_to match(/ledger|HINTS/i)
    end
  end
end
