# frozen_string_literal: true

require "rails_helper"

# Dream State R3-2: the end of a run's counting, in a job of its own, outside the run's row lock; since R3-3a
# the relation links follow it.
RSpec.describe RelationDiscoveryFinishJob do
  let!(:project) { fs_project!("Synth Project") }
  let!(:service) { fs_member!(project, "SynthService", "Service") }
  let(:steps) { Array.new(3) { |index| fs_member!(project, "SynthStep#{index}", "Step") } }
  let(:run) { CompactionRun.create!(status: "completed", phase: "relationship_discovery", stats: {}, started_at: Time.current) }

  # The counts phase 5 left in the run's report, as its batches write them.
  def counted
    links = RelationshipDiscoveryStrategy::MentionLinks.new
    scope = ProjectSubtree.resolve(project.id).entity_ids
    steps.each do |step|
      fs_observe!(step, "Wired SynthService at boot.")
      RelationDiscoveryRun.record(run, links.call(step.id, scope_entity_ids: scope))
    end
  end

  it "writes the seed, the counts and the candidates, and stamps the report" do
    counted

    described_class.perform_now(run.id)

    expect(RelationDiscoveryRun.report_for(run).data["finished_at"]).to be_present
    expect(RelationVerb.find_by(verb: "wire", shape: "knowledge_code")).to have_attributes(status: "candidate", uses: 3, holders: 3)
    expect(RelationVerb.where(source: "seed").count).to eq(48)
    expect(RelationVocabulary.learned).to have_key("modifies")
  end

  it "logs a failure, commits nothing of it, and leaves the run as it was" do
    counted
    allow(RelationVerbAdoption).to receive(:call).and_raise(StandardError, "synthetic adoption failure")
    allow(Rails.logger).to receive(:error).and_call_original

    expect { described_class.perform_now(run.id) }.not_to raise_error

    expect(Rails.logger).to have_received(:error).with("[DreamState] run #{run.id}: counting the verbs failed: synthetic adoption failure")
    expect(RelationVerb.count).to eq(0)
    expect(RelationTypeMapping.count).to eq(0)
    expect(RelationDiscoveryRun.report_for(run).data["finished_at"]).to be_nil
    expect(run.reload).to have_attributes(status: "completed")
  end

  it "then writes the links (R3-3a), and logs their failure without undoing the counting" do
    counted
    allow(RelationLinkReverts).to receive(:call).and_raise(StandardError, "synthetic links failure")
    allow(Rails.logger).to receive(:error).and_call_original

    expect { described_class.perform_now(run.id) }.not_to raise_error

    expect(Rails.logger).to have_received(:error).with("[DreamState] run #{run.id}: writing the relation links failed: synthetic links failure")
    expect(RelationDiscoveryRun.report_for(run).data).to include("finished_at" => be_present)
    expect(RelationDiscoveryRun.report_for(run).data).not_to have_key("links")
    allow(RelationLinkReverts).to receive(:call).and_call_original

    described_class.perform_now(run.id)

    expect(RelationDiscoveryRun.report_for(run).data["links"]).to include("auto_apply" => false, "reverts" => include("applied" => 0))
  end

  it "does nothing for a report already finished, nor for a run that is gone" do
    counted
    described_class.perform_now(run.id)
    RelationVerb.find_by(verb: "wire", shape: "knowledge_code").update!(uses: 7)
    expect(RelationVerbAdoption).not_to receive(:call)

    described_class.perform_now(run.id)
    described_class.perform_now(0)

    expect(RelationVerb.find_by(verb: "wire", shape: "knowledge_code").uses).to eq(7)
  end

  it "is enqueued only once the enqueuing transaction commits" do
    expect(described_class.enqueue_after_transaction_commit).to be(true)
  end
end
