# frozen_string_literal: true

require "rails_helper"

# Dream State R3-1 (plan item 6): after a scan that created entities, the project's older facts are
# marked pending, so FactKeywordsJob finds the new entities they name.
RSpec.describe ProjectScanner, "keyword paths after a scan" do
  include LlmSpecHelpers
  include ActiveJob::TestHelper

  let(:root) { Dir.mktmpdir("keyword-refresh-scan") }
  let(:items) { [] }
  let(:provider) do
    FakeProvider.new { |*| { ok: true, done_reason: "stop", prompt_tokens: 10, error: nil, latency_ms: 1.0,
                             text: { project: { name: "Gadget Project" }, architecture: items }.to_json } }
  end
  let(:project) { MemoryEntity.create!(name: "Gadget Project", entity_type: "Project") }
  let(:step) { fs_member!(project, "SynthStep", "Step") }
  let!(:older) { MemoryObservation.create!(memory_entity: step, content: "Added SynthWidget to render the frames.") }

  before do
    File.write(File.join(root, "README.md"), "# Gadget Project\n\nSynthWidget renders gadget frames.\n")
    FactKeywords.compute!([ older ])
    FactKeywordsJob.reset_request! # the setup's fact asked for a run a moment ago
  end

  after do
    FileUtils.rm_rf(root)
    AppSettings.where(var: "fact_keywords_enabled").delete_all
  end

  def item(name, type, *observations, relations: []) = { entity: { name: name, type: type }, observations: observations, relations: relations }

  def scan(**options)
    with_llm_provider(provider) { described_class.new(project_root: root, project_name: "Gadget Project", **options).call }
  end

  it "marks the older facts pending, leaves the scan's own computed, and the job finds the new mention" do
    items.push(item("SynthWidget", "Class", "SynthWidget renders gadget frames."))
    expect(older.reload.keywords).to eq([ "Gadget Project", "SynthStep" ])

    scan

    own = MemoryEntity.find_by!(name: "SynthWidget").memory_observations.sole
    expect(older.reload.keywords_at).to be_nil
    expect(own.keywords).to eq([ "Gadget Project", "SynthWidget" ])
    expect(own.keywords_at).to be_present
    FactKeywordsJob.perform_now
    expect(older.reload.keywords).to eq([ "Gadget Project", "SynthStep", "SynthWidget" ])
  end

  it "requests FactKeywordsJob itself, even when the scan wrote no fact" do
    items.push(item("SynthWidget", "Class", relations: [ { to: "Gadget Project", type: "part_of" } ]))

    expect { scan }.to have_enqueued_job(FactKeywordsJob)
    expect(older.reload.keywords_at).to be_nil
  end

  it "marks nothing when the scan created no entity" do
    items.push(item("SynthWidget", "Class", "SynthWidget renders gadget frames."))
    scan
    FactKeywordsJob.perform_now
    stamped = older.reload.keywords_at
    FactKeywordsJob.reset_request!

    expect { scan(mode: "rescan") }.not_to have_enqueued_job(FactKeywordsJob)
    expect(older.reload.keywords_at).to eq(stamped)
  end

  it "marks nothing on a dry run, or with fact keywords off" do
    items.push(item("SynthWidget", "Class", "SynthWidget renders gadget frames."))

    scan(dry_run: true)
    expect(older.reload.keywords_at).to be_present

    AppSettings.fact_keywords_enabled = false
    scan
    expect(MemoryEntity.find_by(name: "SynthWidget")).to be_present
    expect(older.reload.keywords_at).to be_present
  end
end
