# frozen_string_literal: true

require "rails_helper"

# Dream State R3-2, plan item 1: phase 5's third rule counts the wording of facts that name another
# entity of their project, with a count for every check that fails. It never writes or queues anything.
RSpec.describe RelationshipDiscoveryStrategy::MentionLinks do
  let!(:project) { fs_project!("Synth Project") }
  let!(:step) { fs_member!(project, "SynthStep", "Step") }
  let!(:service) { fs_member!(project, "SynthService", "Service") }
  let!(:cache) { fs_member!(project, "SynthCache", "Service") }
  let!(:issue) { fs_member!(project, "SynthIssue", "Issue") }
  let!(:task) { fs_member!(project, "SynthTask", "Task") }
  let(:scope_ids) { ProjectSubtree.resolve(project.id).entity_ids | [ project.id ] }

  def call(holder) = described_class.new.call(holder.id, scope_entity_ids: scope_ids)

  it "counts a use per mentioned entity under its verb and shape, with the passive and the type pair" do
    added = fs_observe!(step, "Added SynthService to cache the lookups.")
    passive = fs_observe!(step, "SynthCache was added in this step.")
    fs_observe!(step, "Refactored SynthService to read from SynthCache.")

    result = call(step)

    expect(result.uses.map { |use| [ use.verb, use.mentioned_id, use.shape, use.passive ] }).to contain_exactly(
      [ "add", service.id, "knowledge_code", false ], [ "add", cache.id, "knowledge_code", true ], [ "refactor", service.id, "knowledge_code", false ]
    )
    expect(result.uses.find { |use| use.observation_id == added.id }.type_pair).to eq("Step > Service")
    expect(result.uses.map(&:observation_id)).to include(passive.id)
    expect(result.skips).to eq("other_subject" => 1)
  end

  it "reads the shape from the issue and knowledge classes" do
    fix = fs_member!(project, "SynthFix", "PossibleSolution")
    fs_observe!(fix, "Fixes SynthIssue at boot.")
    fs_observe!(issue, "Caused by SynthCache's expiry.")

    expect(call(fix).uses.map { |use| [ use.verb, use.shape ] }).to eq([ [ "fix", "knowledge_issue" ] ])
    expect(call(issue).uses.map { |use| [ use.verb, use.shape ] }).to eq([ [ "cause by", "issue_code" ] ])
  end

  it "counts each failed check under its own key and never writes or queues anything" do
    MemoryRelation.create!(from_entity: step, to_entity: task, relation_type: "depends_on")
    MemoryRelation.create!(from_entity: issue, to_entity: step, relation_type: "relates_to", status: MemoryRelation::ENDED_STATUS,
                           ended_at: Time.current)
    sub = fs_member!(fs_member!(step, "SynthSubStep", "Step"), "SynthSubTask", "Task")
    other = fs_member!(project, "SynthOther", "Task")
    MaintenanceReportSuppression.create!(report_type: "compaction_review", signature: described_class.pair_key(other.id, step.id))
    scope = fs_member!(project, "SynthExport::Scope", "CodeItem", aliases: "Scope")
    fs_observe!(service, "Calls SynthCache for reads.")
    fs_observe!(step, "Needs SynthTask first.")
    fs_observe!(step, "Mentioned in SynthIssue.")
    fs_observe!(step, "Split into SynthSubTask.")
    fs_observe!(step, "Waits for SynthOther.")
    fs_observe!(step, "Limit the scope of the export.")
    fs_observe!(step, "Removed SynthCache from SynthService.")
    fs_observe!(step, "Tested v2 of SynthService.")
    gone = fs_observe!(step, "Named SynthGone once.")
    rooted = fs_observe!(step, "Belongs to Synth Project.")

    expect(call(service).skips).to eq("skipped_code_pair" => 1)
    FactKeywords.ensure!(step.active_memory_observations.includes(:memory_entity).to_a)
    gone.update_columns(keywords: %w[SynthStep SynthGone])
    rooted.update_columns(keywords: [ "SynthStep", "Synth Project" ])
    expect(FactKeywords.mentions(MemoryObservation.where(content: "Limit the scope of the export.").sole.keywords, "SynthStep"))
      .to eq([ scope.name ])

    expect { @result = call(step) }.not_to change { [ MemoryRelation.count, MaintenanceReport.count ] }
    expect(@result.uses).to be_empty
    expect(@result.skips).to eq("skipped_related" => 1, "skipped_ended" => 1, "skipped_tree" => 1, "skipped_suppressed" => 1,
                                "skipped_plain_word" => 1, "skipped_removal" => 2, "none" => 1, "stale_path" => 1, "skipped_root" => 1)
    expect(MemoryRelation.where(from_entity_id: [ step.id, sub.id ], to_entity_id: [ step.id, sub.id ])).to be_empty
  end

  it "skips a Project root holder and a holder whose facts name nobody" do
    fs_observe!(project, "Added SynthService.")
    fs_observe!(task, "Plain text with no name.")

    expect(call(project)).to have_attributes(uses: [], skips: {})
    expect(call(task)).to have_attributes(uses: [], skips: {})
  end

  it "keys a pair's suppression by its two ids, lower first" do
    expect(described_class.pair_key(9, 4)).to eq("relation_link|4|9")
    expect(described_class.pair_key([ 4, 9 ])).to eq("relation_link|4|9")
  end
end
