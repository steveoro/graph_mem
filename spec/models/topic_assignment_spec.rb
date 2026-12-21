# frozen_string_literal: true

require "rails_helper"

# Dream State R4-1a: an assignment follows the graph (cascade on delete, a merge carries its facts' labels) and is
# created or deleted, never updated.
RSpec.describe TopicAssignment do
  let(:root) { fs_project!("SynthApp") }
  let(:billing) { fs_member!(root, "SynthBilling") }
  let(:fact) { fs_observe!(billing, "Invoices are numbered per year, with no gaps.") }
  let(:label) { TopicLabel.create!(label: "invoice", label_group: "theme", status: "counting", source: "learned") }

  it "takes every origin, agent included, and nothing else" do
    %w[pass agent operator].each_with_index do |source, index|
      other = TopicLabel.create!(label: "synth topic #{('a'.ord + index).chr}", label_group: "theme", status: "counting", source: "learned")
      expect(described_class.create!(topic_label: other, memory_observation: fact, source: source)).to be_persisted
    end
    expect(described_class.new(topic_label: label, memory_observation: fact, source: "import")).not_to be_valid
    expect do
      described_class.connection.execute(
        "INSERT INTO topic_assignments (topic_label_id, memory_observation_id, source, created_at) VALUES (#{label.id}, #{fact.id}, 'import', NOW())"
      )
    end.to raise_error(ActiveRecord::StatementInvalid, /topic_assignments_source/)
  end

  it "labels exactly one fact or one entity, also past the model" do
    expect(described_class.new(topic_label: label, memory_observation: fact, memory_entity: billing, source: "pass")).not_to be_valid
    expect(described_class.new(topic_label: label, source: "pass")).not_to be_valid
    expect do
      described_class.connection.execute(
        "INSERT INTO topic_assignments (topic_label_id, source, created_at) VALUES (#{label.id}, 'pass', NOW())"
      )
    end.to raise_error(ActiveRecord::StatementInvalid, /topic_assignments_one_target/)
  end

  it "holds one row per (label, fact) and per (label, entity), and is never updated" do
    row = described_class.create!(topic_label: label, memory_observation: fact, source: "pass")
    expect { described_class.create!(topic_label: label, memory_observation: fact, source: "agent") }.to raise_error(ActiveRecord::RecordNotUnique)
    described_class.create!(topic_label: label, memory_entity: billing, source: "pass")
    expect { described_class.create!(topic_label: label, memory_entity: billing, source: "operator") }.to raise_error(ActiveRecord::RecordNotUnique)
    expect { row.update!(source: "operator") }.to raise_error(ActiveRecord::ReadOnlyRecord)
  end

  it "goes with its fact or its entity when either is deleted" do
    on_fact = described_class.create!(topic_label: label, memory_observation: fact, source: "pass")
    gadget = fs_member!(root, "SynthGadget")
    on_entity = described_class.create!(topic_label: label, memory_entity: gadget, source: "operator")

    MemoryObservation.where(id: fact.id).delete_all
    MemoryRelation.where(from_entity_id: gadget.id).delete_all
    MemoryEntity.where(id: gadget.id).delete_all

    expect(described_class.where(id: [ on_fact.id, on_entity.id ])).to be_empty
    expect(label.reload).to be_persisted
  end

  it "follows a merged entity's facts, and the merged entity's own labels go with it" do
    target = fs_member!(root, "SynthInvoices")
    on_fact = described_class.create!(topic_label: label, memory_observation: fact, source: "pass")
    on_entity = described_class.create!(topic_label: label, memory_entity: billing, source: "pass")

    NodeOperationsStrategy.new.merge_into(billing.id, target.id)

    expect(fact.reload.memory_entity_id).to eq(target.id)
    expect(described_class.find(on_fact.id).memory_observation_id).to eq(fact.id)
    expect(described_class.exists?(on_entity.id)).to be(false)
  end
end
