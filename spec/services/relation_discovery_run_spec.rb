# frozen_string_literal: true

require "rails_helper"

# Dream State R3-2, plan item 2: phase 5 counts into the run's internal report as it goes, and into
# relation_verbs when it ends (RelationDiscoveryFinishJob, outside the run's row lock); counting writes
# no edge and queues no review row.
RSpec.describe RelationDiscoveryRun do
  include ActiveJob::TestHelper

  let!(:project) { fs_project!("Synth Project") }
  let!(:service) { fs_member!(project, "SynthService", "Service") }
  let!(:cache) { fs_member!(project, "SynthCache", "Service") }
  let(:steps) { Array.new(3) { |index| fs_member!(project, "SynthStep#{index}", "Step") } }
  let(:run) { CompactionRun.create!(status: "running", phase: "relationship_discovery", stats: {}, started_at: Time.current) }

  # Phase 5 over `entities`, then its end: the finish job the phase enqueues, performed.
  def compact(entities)
    compactor = DreamStateCompactor.new(run: run)
    entities.each { |entity| compactor.send(:process_relationship_discovery, entity.id) }
    compactor.send(:advance_phase!, "relationship_discovery")
    perform_enqueued_jobs(only: RelationDiscoveryFinishJob)
  end

  it "counts a dream-state run's mentions into its report and the verbs, with no edge and no review row" do
    steps.each_with_index do |step, index|
      fs_observe!(step, "Added SynthService and SynthCache.")
      fs_observe!(step, "Wired SynthService at boot.") if index.zero?
    end
    relations = MemoryRelation.count

    expect { compact([ *steps, service ]) }.not_to change(MaintenanceReportRow, :count)

    expect(MemoryRelation.count).to eq(relations)
    expect(MaintenanceReport.where(report_type: "compaction_review")).to be_empty
    data = described_class.report_for(run).data
    expect(data).to include("source" => "compaction_run", "source_ref" => run.id, "holders" => 3)
    expect(data["finished_at"]).to be_present
    expect(data["verbs"]["add|knowledge_code"]).to include("uses" => 6, "pairs" => 6, "holders" => 3, "passive" => 0,
                                                           "types" => { "Step > Service" => 6 })
    expect(data["verbs"]["add|knowledge_code"]["examples"].size).to eq(3)
    expect(RelationVerb.find_by(verb: "add", shape: "knowledge_code")).to have_attributes(source: "seed", status: "confirmed", uses: 6, holders: 3)
    expect(RelationVerb.find_by(verb: "wire", shape: "knowledge_code")).to have_attributes(source: "learned", status: "counting", uses: 1)
    expect(RelationVerb.where(source: "seed").count).to eq(48)
    expect(run.reload.stats.keys).not_to include(a_string_matching(/verb|mention/))
    expect(MaintenanceReport::REPORT_TYPES).not_to include(described_class::REPORT_TYPE)
  end

  it "never counts a negated use under its verb, nor its holder (PR #236 review)" do
    fs_observe!(steps[0], "Never touched SynthService here.")
    fs_observe!(steps[1], "Didn't touch SynthCache.")
    fs_observe!(steps[2], "Touched SynthService for the lookups.")

    compact(steps)

    data = described_class.report_for(run).data
    expect(data["skips"]).to include("negated" => 2)
    expect(data["holders"]).to eq(1)
    expect(data["verbs"].keys).to eq([ "touch|knowledge_code" ])
    expect(data["verbs"]["touch|knowledge_code"]).to include("uses" => 1, "holders" => 1, "pairs" => 1)
    expect(RelationVerb.find_by(verb: "touch", shape: "knowledge_code")).to have_attributes(uses: 1, holders: 1)
    expect(RelationVerb.where(verb: %w[never not negated])).to be_empty
  end

  describe "through DreamStateCompactor#process_batch!", :with_test_embeddings do
    let(:discovery_run) { CompactionRun.create!(status: "running", phase: "relationship_discovery", stats: {}, started_at: Time.current) }
    let(:embedded) { [] }

    before do
      # "wire" is learned and reaches the bar, so finishing suggests a mapping: embedding calls.
      steps.each { |step| fs_observe!(step, "Wired SynthService at boot.") }
      allow(EmbeddingService.instance).to receive(:embed_with_retries) do |text, **|
        embedded << text
        [ 1.0, 0.0 ]
      end
      # The facts above request a FactKeywordsJob through after_commit, unless this process asked less than
      # FactKeywordsJob::REQUEST_DELAY ago (an earlier example): the setup's jobs aren't under test, so the
      # examples start with none, whatever ran before.
      clear_enqueued_jobs
    end

    # As DreamStateCompactionJob does: a new compactor per batch, each under the run's row lock.
    def run_batches
      50.times do
        return if discovery_run.with_lock { DreamStateCompactor.new(run: discovery_run.reload).process_batch! } == :completed
      end
      raise "the run didn't complete"
    end

    it "completes the run and enqueues the finish job once, after the batch commits, with no embedding call or verb write in it" do
      embedded.clear

      discovery_run.with_lock do
        until (result = DreamStateCompactor.new(run: discovery_run.reload).process_batch!) == :completed
          expect(result).to eq(:continued)
        end
        expect(enqueued_jobs).to be_empty # not before the batch's transaction commits
      end

      expect(discovery_run.reload.status).to eq("completed")
      expect(enqueued_jobs.map { |job| [ job["job_class"], job["arguments"] ] }).to eq([ [ "RelationDiscoveryFinishJob", [ discovery_run.id ] ] ])
      expect(embedded).to be_empty
      expect(RelationVerb.count).to eq(0)
      expect(described_class.report_for(discovery_run).data).to include("finished_at" => nil, "holders" => 3)

      perform_enqueued_jobs

      expect(described_class.report_for(discovery_run).data["finished_at"]).to be_present
      expect(RelationVerb.find_by(verb: "wire", shape: "knowledge_code")).to have_attributes(status: "candidate", uses: 3, holders: 3)
      expect(RelationVerb.where(source: "seed").count).to eq(48)
      expect(embedded).to include("wire code")
    end

    it "completes the run whatever the finish job meets" do
      allow(RelationVerbAdoption).to receive(:call).and_raise(StandardError, "synthetic adoption failure")

      run_batches
      perform_enqueued_jobs

      expect(discovery_run.reload.status).to eq("completed")
      expect(RelationVerb.count).to eq(0)
    end
  end

  it "recounts each run: a verb a run didn't see reads zero, and a learned counting one goes" do
    seen = RelationVerb.create!(verb: "add", shape: "knowledge_code", status: "confirmed", source: "seed", relation_type: "implements",
                                direction: "to", uses: 9, holders: 4, example_observation_ids: [ 1 ])
    stale = RelationVerb.create!(verb: "graze", shape: "knowledge_code", uses: 2, holders: 1)
    waiting = RelationVerb.create!(verb: "probe", shape: "knowledge_code", status: "candidate", uses: 5, holders: 3)
    run.save!

    described_class.finish(run)

    expect(seen.reload).to have_attributes(uses: 0, holders: 0, example_observation_ids: [], status: "confirmed")
    expect(RelationVerb.exists?(stale.id)).to be(false)
    expect(waiting.reload).to have_attributes(uses: 0, status: "counting")
    expect(described_class.latest.data["source_ref"]).to eq(run.id)
  end

  # 1.100.2, Change…: an example fact with the entity it names, from the newest finished run's candidate edges.
  it "finds one of a verb's example facts with the entity it names, preferring one whose entity is still there" do
    gone = fs_observe!(steps[0], "Added SynthGone.")
    named = fs_observe!(steps[1], "Added SynthService.")
    verb = RelationVerb.create!(verb: "add", shape: "knowledge_code", example_observation_ids: [ gone.id, named.id ])
    MaintenanceReport.create!(report_type: described_class::REPORT_TYPE,
                              data: { "source_ref" => run.id, "finished_at" => Time.current.iso8601,
                                      "candidates" => [ [ steps[0].id, 0, gone.id, "add", "knowledge_code" ],
                                                        [ steps[1].id, cache.id, named.id, "fix", "knowledge_code" ],
                                                        [ steps[1].id, service.id, named.id, "add", "knowledge_code" ] ] })

    expect(described_class.example_for(verb)).to have_attributes(fact: named, mentioned: service)
    named.destroy!
    expect(described_class.example_for(verb)).to have_attributes(fact: gone, mentioned: nil)
    expect(described_class.example_for(RelationVerb.new(verb: "add", shape: "issue_code", example_observation_ids: [ named.id ]))).to be_nil
  end
end
