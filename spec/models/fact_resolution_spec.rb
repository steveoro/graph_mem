# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1a (approval item A9): the "fixed by" link's table, empty until R4-2, with its rules in place.
RSpec.describe FactResolution do
  let(:root) { fs_project!("SynthApp") }
  let(:billing) { fs_member!(root, "SynthBilling") }
  let!(:issue) { fs_observe!(billing, "Invoices skip a number after a failed charge.") }
  let!(:fix) { fs_observe!(billing, "Numbering moved after the charge, so a failed one takes no number.") }
  let(:actor) { "knowledge_consolidation:spec" }

  def record_set(&block)
    Current.set(actor: actor) { ChangeSet.record(kind: "dream.consolidation", actor: actor) { |context| block.call && context.id } }
    ChangeSet.order(:id).last
  end

  it "refuses a self-link in the model and, written past it, by the CHECK" do
    expect(described_class.new(issue_observation: issue, fix_observation: issue, source: "pass")).not_to be_valid
    expect do
      described_class.connection.execute(
        "INSERT INTO fact_resolutions (issue_observation_id, fix_observation_id, source, created_at) VALUES (#{issue.id}, #{issue.id}, 'pass', NOW())"
      )
    end.to raise_error(ActiveRecord::StatementInvalid, /fact_resolutions_not_self/)
  end

  it "holds one row per pair" do
    described_class.create!(issue_observation: issue, fix_observation: fix, source: "pass")
    expect(described_class.new(issue_observation: issue, fix_observation: fix, source: "agent")).not_to be_valid
    expect do
      described_class.connection.execute(
        "INSERT INTO fact_resolutions (issue_observation_id, fix_observation_id, source, created_at) VALUES (#{issue.id}, #{fix.id}, 'agent', NOW())"
      )
    end.to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "takes pass, agent and operator as its source and nothing else" do
    others = Array.new(3) { |index| fs_observe!(billing, "Synth fix number #{index}.") }
    %w[pass agent operator].zip(others).each do |source, other|
      expect(described_class.create!(issue_observation: issue, fix_observation: other, source: source)).to be_persisted
    end
    expect(described_class.new(issue_observation: fix, fix_observation: issue, source: "import")).not_to be_valid
    expect do
      described_class.connection.execute(
        "INSERT INTO fact_resolutions (issue_observation_id, fix_observation_id, source, created_at) VALUES (#{fix.id}, #{issue.id}, 'import', NOW())"
      )
    end.to raise_error(ActiveRecord::StatementInvalid, /fact_resolutions_source/)
  end

  it "goes with either fact" do
    first = described_class.create!(issue_observation: issue, fix_observation: fix, source: "pass")
    other = fs_observe!(billing, "A second fix for the numbering.")
    second = described_class.create!(issue_observation: issue, fix_observation: other, source: "agent")

    MemoryObservation.where(id: fix.id).delete_all
    expect(described_class.exists?(first.id)).to be(false)
    MemoryObservation.where(id: issue.id).delete_all
    expect(described_class.exists?(second.id)).to be(false)
  end

  it "writes an audit row into the open change set on create and on delete" do
    link = nil
    created = record_set { link = described_class.create!(issue_observation: issue, fix_observation: fix, source: "pass") }
    deleted = record_set { link.destroy! }

    expect(created.audit_logs.pluck(:auditable_type, :action)).to eq([ [ "FactResolution", "create" ] ])
    expect(deleted.audit_logs.pluck(:auditable_type, :action)).to eq([ [ "FactResolution", "delete" ] ])
  end

  describe "Undo (ChangeSetUndo::AuditInverse)" do
    it "removes a link its set created" do
      set = record_set { described_class.create!(issue_observation: issue, fix_observation: fix, source: "pass") }

      expect(ChangeSetUndo.call(set.uuid, actor: actor)).to be_ok
      expect(described_class.count).to eq(0)
    end

    it "skips a link removed since without refusing the set" do
      link = nil
      other = fs_observe!(billing, "A second fix for the numbering.")
      second = nil
      # Graph rows are written before the set opens, so it holds only the links.
      set = record_set do
        link = described_class.create!(issue_observation: issue, fix_observation: fix, source: "pass")
        second = described_class.create!(issue_observation: issue, fix_observation: other, source: "pass")
      end
      link.destroy!

      result = ChangeSetUndo.call(set.uuid, actor: actor)
      expect(result).to be_ok
      expect(result.message).to include("1 fact resolution changed since")
      expect(described_class.exists?(second.id)).to be(false)
    end

    it "re-creates a deleted link with its id, unless its pair is held again" do
      link = described_class.create!(issue_observation: issue, fix_observation: fix, source: "pass")
      set = record_set { link.destroy! }
      expect(ChangeSetUndo.call(set.uuid, actor: actor)).to be_ok
      expect(described_class.find(link.id)).to have_attributes(issue_observation_id: issue.id, fix_observation_id: fix.id, source: "pass")

      again = record_set { described_class.find(link.id).destroy! }
      described_class.create!(issue_observation: issue, fix_observation: fix, source: "agent")
      result = ChangeSetUndo.call(again.uuid, actor: actor)
      expect(result).to be_ok
      expect(described_class.where(issue_observation: issue).pluck(:source)).to eq([ "agent" ])
    end
  end
end
