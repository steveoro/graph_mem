# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3b: MariaDB refuses the write of a row that another transaction changed since this one began (error
# 1020), and the idle count and passes write the label rows an agent's `topics` touch. Real commits from two connections.
RSpec.describe TopicLabels::AgentWrite, "beside another writer" do
  self.use_transactional_tests = false

  let(:app) { MemoryEntity.create!(name: "SynthRace #{SecureRandom.hex(4)}", entity_type: "Project") }
  let(:theme) { TopicLabel.create!(label: "synth race", label_group: "theme", status: "adopted", source: "learned", own_project_ids: []) }

  around do |example|
    started_at = Time.current
    AppSettings.knowledge_consolidation_enabled = true
    example.run
  ensure
    AppSettings.where(var: "knowledge_consolidation_enabled").delete_all
    TopicAssignment.delete_all
    TopicLabel.where.not(variant_of_id: nil).delete_all
    TopicLabel.delete_all
    MemoryEntity.where("name LIKE ?", "SynthRace %").destroy_all
    AuditLog.where(created_at: started_at..).delete_all
    ChangeSet.where(created_at: started_at..).delete_all
  end

  def elsewhere(&) = Thread.new { ActiveRecord::Base.connection_pool.with_connection(&) }.join

  def write(topics)
    operations = [ { type: "create_observation", entity_id: app.id, text_content: "Synthetic rule one." },
                   { type: "create_observation", entity_id: app.id, text_content: "Synthetic rule two.", topics: topics } ]
    GraphWriteService.new(operations: operations, logger: Logger.new(nil)).call
  end

  # Runs the block on another connection at the call's first `times` readings of the vocabulary under the lock.
  def at_each_reading(times: 1, &block)
    readings = 0
    allow(TopicLabels::AgentWrite::View).to receive(:new).and_wrap_original do |original, *args|
      original.call(*args).tap { elsewhere(&block) if (readings += 1) <= times }
    end
    -> { readings }
  end

  it "finds the theme a pass committed after the write began, and writes each fact once" do
    app
    readings = at_each_reading { TopicLabel.create!(label: "synth race", label_group: "theme", status: "counting", source: "learned", own_project_ids: []) }
    result = write([ "synth race", "synth lane" ])

    expect(result[:results].last[:result][:topics].pluck(:label)).to eq([ "synth race", "synth lane" ])
    expect(readings.call).to eq(2)
    expect(TopicLabel.where(key: [ "synth race", "synth lane" ]).order(:key).pluck(:key, :source, :own_project_ids))
      .to eq([ [ "synth lane", "agent", [ app.id ] ], [ "synth race", "learned", [ app.id ] ] ])
    expect(app.memory_observations.pluck(:content)).to eq([ "Synthetic rule one.", "Synthetic rule two." ])
    expect(ChangeSet.where(kind: "graph.write").sole.audit_logs.where(auditable_type: "MemoryObservation").count).to eq(2)
  end

  it "assigns a label the count updated after the write began" do
    id = theme.id
    at_each_reading { TopicLabel.where(id: id).update_all(uses: 9) }

    expect(write([ "synth race" ])[:results].last[:result][:topics].pluck(:label)).to eq([ "synth race" ])
    expect(theme.reload).to have_attributes(uses: 9, own_project_ids: [ app.id ])
  end

  it "answers a retriable error, with nothing written, when the label keeps changing" do
    id = theme.id
    app
    at_each_reading(times: TransientDbError::ATTEMPTS) { TopicLabel.where(id: id).update_all("uses = uses + 1") }

    expect { write([ "synth race" ]) }.to raise_error(McpGraphMemErrors::OperationFailed) { |error|
      expect(error).to have_attributes(category: "concurrency", retriable: true, message: match(/nothing was written/))
    }
    expect(app.memory_observations.count).to eq(0)
  end
end
