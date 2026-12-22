# frozen_string_literal: true

require "rails_helper"

# Dream State R4-2 (plan item 2): the kind a fact reads as, from its perspective, its stated links and its state row.
RSpec.describe KnowledgeConsolidation::Kinds do
  let(:service) { fs_member!(fs_project!("SynthApp"), "SynthService") }
  let(:observation) { fs_observe!(service, "The import skipped the last row; it now reads to the end.") }

  def read = described_class.read([ observation.reload ])[observation.id]

  it "reads the kind the pass stored, until the text changes" do
    expect(read).to be_nil
    kc_kind!(observation, "decision")
    expect(read).to eq("decision")

    observation.update!(content: "The import reads every row.")
    expect(read).to be_nil
  end

  it "reads the fix side of an agent's or the operator's link as a fix, not of the pass's" do
    kc_kind!(observation, "decision")
    issue = fs_observe!(service, "The import skips the last row.")
    link = FactResolution.create!(issue_observation: issue, fix_observation: observation, source: "pass")
    expect(read).to eq("decision")

    link.destroy!
    FactResolution.create!(issue_observation: issue, fix_observation: observation, source: "agent")
    expect(read).to eq("fix")
    expect(described_class.read([ issue ])).to eq({})
  end

  it "reads an experience fact as a work log, a stated fix included" do
    kc_kind!(observation, "fix")
    observation.update!(perspective: "experience")

    expect(read).to eq("work_log")
  end
end
