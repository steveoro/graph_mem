# frozen_string_literal: true

require "rails_helper"

# Dream State R4-2 (plan item 7): with knowledge consolidation on, two facts that both have themes contradict each other
# only when they share one, and a work log is never contradicted.
RSpec.describe ContradictionDetector, "theme rule", :with_test_embeddings do
  let(:app) { fs_project!("SynthApp") }
  let(:service) { fs_member!(app, "SynthService") }
  let!(:feature) { fs_member!(app, "SynthFeature") }

  before { kc_enable! }

  # A fact with these themes; two facts of one spec are 0.12 apart unless placed otherwise.
  def observe!(content, *themes, distance: 0.0, **attributes)
    kc_place!(fs_observe!(service, content, **attributes), distance).tap { |fact| themes.each { |theme| kc_assign!(fact, theme, source: "pass") } }
  end

  def scan = described_class.scan(service.id, persist: false)

  def ids(results) = results.map { |result| [ result.observation_id_1, result.observation_id_2 ].sort }

  it "pairs two facts that share a theme and not two that share none, nor hands those to the fallback" do
    first = observe!("It calls SynthFeature on every save.", "billing")
    second = observe!("It does not call SynthFeature on every save.", "billing", distance: 0.12)
    expect(ids(scan.pairs)).to eq([ [ first.id, second.id ] ])

    TopicAssignment.where(memory_observation: second).destroy_all
    kc_assign!(second, "scheduling", source: "pass")
    expect(scan).to have_attributes(pairs: [], fallback: [])
  end

  it "doesn't hand two facts that mention no entity to the fallback judge when they share no theme" do
    observe!("Deploy by running the rake task by hand.", "deployment steps")
    second = observe!("Do not deploy by running the rake task by hand.", "task runner", distance: 0.12)
    expect(scan.fallback).to be_empty

    kc_assign!(second, "deployment steps", source: "agent")
    expect(scan.fallback.size).to eq(1)
  end

  it "pairs two near facts whatever their themes, and a fact with no theme as before" do
    first = observe!("It calls SynthFeature on every save.", "billing")
    near = observe!("It does not call SynthFeature on every save.", "scheduling", distance: 0.05)
    expect(ids(scan.pairs)).to eq([ [ first.id, near.id ] ])

    near.mark_obsolete!
    plain = observe!("It never calls SynthFeature on every save.", distance: 0.12)
    expect(ids(scan.pairs)).to eq([ [ first.id, plain.id ] ])
  end

  it "pairs a key-value change whatever the themes: the same key is the same subject" do
    first = observe!("Port: 3000", "networking")
    second = observe!("Port: 3001", "configuration file", distance: 0.12)

    expect(ids(scan.pairs)).to eq([ [ first.id, second.id ] ])
  end

  it "skips a pair with a work log on either side, by its perspective or its kind" do
    first = observe!("It calls SynthFeature on every save.", "billing")
    second = observe!("It does not call SynthFeature on every save.", "billing", distance: 0.12)
    kc_kind!(first, "work_log")
    expect(scan).to have_attributes(pairs: [], fallback: [])

    kc_kind!(first, "how_it_works")
    expect(scan.pairs.size).to eq(1)
    second.update!(perspective: "experience")
    kc_place!(second, 0.12)
    expect(scan).to have_attributes(pairs: [], fallback: [])
  end

  it "applies the newer fact's project's limit, whichever fact is scanned first" do
    first = observe!("It calls SynthFeature on every save.", "billing", created_at: 2.days.ago)
    second = observe!("It does not call SynthFeature on every save.", "billing", distance: 0.12)
    18.times { |index| kc_assign!(fs_observe!(feature, "SynthFeature statement number #{index}."), index < 6 ? "billing" : "ledger", source: "pass") }

    expect(scan.pairs).to be_empty
    AppSettings.pairing_theme_max_percent = 40
    expect(ids(scan.pairs)).to eq([ [ first.id, second.id ] ])
  end

  it "is as before with knowledge consolidation off, or without labels" do
    first = observe!("It calls SynthFeature on every save.", "billing")
    second = observe!("It does not call SynthFeature on every save.", "scheduling", distance: 0.12)
    kc_kind!(first, "work_log")
    AppSettings.knowledge_consolidation_enabled = false
    expect(ids(scan.pairs)).to eq([ [ first.id, second.id ] ])

    kc_enable!
    TopicAssignment.destroy_all
    ConsolidationFact.delete_all
    expect(ids(scan.pairs)).to eq([ [ first.id, second.id ] ])
  end

  it "counts a project's common themes once for a whole stale scan" do
    observe!("It calls SynthFeature on every save.", "billing")
    observe!("It does not call SynthFeature on every save.", "billing", distance: 0.12)
    20.times { |index| kc_assign!(fs_observe!(feature, "SynthFeature statement number #{index}."), "ledger", source: "pass") }
    allow(AppSettings).to receive(:contradiction_detection_enabled?).and_return(true)
    counts = 0
    listener = ->(*, payload) { counts += 1 if payload[:sql].include?("GROUP BY") && payload[:sql].include?("topic_assignments") }

    found = nil
    ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { found = StaleMemoryScanner.detect_contradictions }

    expect(found[:contradiction_items].size).to eq(1)
    expect(counts).to eq(1)
  end
end
