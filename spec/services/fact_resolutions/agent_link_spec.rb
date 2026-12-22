# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3b (plan item 5, `fixes`): the facts an agent's new fact resolves, through GraphWriteService.
RSpec.describe FactResolutions::AgentLink do
  let(:app) { fs_project!("SynthApp") }
  let(:booking) { fs_member!(app, "SynthBooking") }
  let(:prefs) { MemoryEntity.create!(name: "User Preferences", entity_type: "Preference") }
  let!(:issue) { fs_observe!(booking, "The clash check ignores the assessor.") }

  before { kc_enable! }

  def operation(fixes, entity: booking, text: "Synthetic fix #{SecureRandom.hex(4)}.")
    { type: "create_observation", entity_id: entity.id, text_content: text, fixes: fixes }
  end

  def write(*operations, **options) = GraphWriteService.call(operations: operations, **options)

  # @return [Hash] the one fact's result
  def link(fixes, entity: booking) = write(operation(fixes, entity: entity))[:results].sole[:result]

  def links = FactResolution.pluck(:issue_observation_id, :fix_observation_id, :source)

  it "links each id once with the agent's origin, lists them, and writes nothing else" do
    root_fact = fs_observe!(app, "SynthApp loses the clash report.")
    result = link([ issue.id, root_fact.id, issue.id ])

    expect(result).to include(fixes_linked: [ issue.id, root_fact.id ]).and exclude(:fixes_dropped, :topics)
    expect(links).to contain_exactly([ issue.id, result[:observation_id], "agent" ], [ root_fact.id, result[:observation_id], "agent" ])
    expect(ConsolidationFact.count).to eq(0)
  end

  it "lets a project's fact fix a global one, and a global fact a global one" do
    global = fs_observe!(prefs, "Dates are shown the wrong way round.")
    expect(link([ global.id ])).to include(fixes_linked: [ global.id ])
    expect(link([ global.id ], entity: prefs)).to include(fixes_linked: [ global.id ])
  end

  it "reads the project the entity has at the end of the call" do
    result = write({ type: "create_relation", from_entity_id: "SynthNotes", to_entity_id: app.id, relation_type: "part_of" },
                   { type: "create_entity", name: "SynthNotes", entity_type: "Component" },
                   { type: "create_observation", entity_id: "SynthNotes", text_content: "Notes name the assessor.", fixes: [ issue.id ] })
    expect(result[:results].last[:result]).to include(fixes_linked: [ issue.id ])
  end

  describe "refuses the whole call, naming the ids," do
    def refused(fixes, message, entity: booking)
      entity
      counts = -> { [ MemoryEntity, MemoryObservation, FactResolution ].map(&:count) }
      before = counts.call
      expect { write({ type: "create_entity", name: "SynthOther", entity_type: "Component" }, operation(fixes, entity: entity)) }
        .to raise_error(McpGraphMemErrors::OperationFailed) { |error|
          expect(error).to have_attributes(category: "validation", message: message, next_move: match(/\ANothing was written\. /))
        }
      expect(counts.call).to eq(before)
    end

    it "for an unknown id, a retired fact and another project's" do
      retired = fs_observe!(booking, "The clash check is slow.").tap { |fact| fact.update!(status: "obsolete", obsoleted_at: Time.current) }
      other = fs_observe!(fs_project!("SynthKit"), "The kit loses rows.")
      refused([ issue.id, 0, retired.id, other.id ],
              "create_observation[1]: fixes names facts this one can't resolve: 0 (no such fact), #{retired.id} (no longer active), #{other.id} (in another project).")
    end

    it "for a project's fact from a global entity's new fact" do
      refused([ issue.id ], "create_observation[1]: fixes names facts this one can't resolve: #{issue.id} (in a project, and this fact is global).", entity: prefs)
    end

    it "for more than 5 distinct ids" do
      issues = Array.new(5) { |index| fs_observe!(booking, "Synthetic issue #{index}.").id }
      expect(link(issues + issues)[:fixes_linked]).to eq(issues)
      refused([ *issues, issue.id ], "create_observation[1]: fixes takes at most 5 facts; received 6: #{[ *issues, issue.id ].join(', ')}.")
    end

    it "for a value that isn't a list of integers" do
      [ issue.id, [ issue.id.to_s ], { "id" => issue.id }, [ nil ] ].each do |fixes|
        expect { write(operation(fixes)) }.to raise_error(GraphMem::InvalidArgumentsError, "create_observation[0]: fixes must be a list of integers (fact ids).")
      end
      expect(MemoryObservation.count).to eq(1)
    end
  end

  it "takes an empty list as none, and leaves a skipped duplicate without a link" do
    expect(link([])).to exclude(:fixes_linked, :fixes_dropped)
    write(operation([ issue.id ], text: issue.content), on_duplicate: "skip")
    expect(links).to eq([])
  end

  it "writes the fact and checks no id while the flag is off" do
    AppSettings.knowledge_consolidation_enabled = false
    result = write(operation([ issue.id, 0, issue.id ]).merge(topics: [ "release" ]))
    reason = "links are off on this server"

    expect(result[:results].sole[:result]).to include(fixes_dropped: [ { id: issue.id, reason: reason }, { id: 0, reason: reason } ]).and exclude(:fixes_linked)
    expect(result[:next_move]).to start_with("Some `topics` were dropped").and end_with(" Some `fixes` were dropped (see `fixes_dropped`); the facts are saved.")
    expect(MemoryObservation.count).to eq(2)
    expect(links).to eq([])
  end

  it "takes fixes on the observations array and on one operation written on its own" do
    GraphWriteTool.new.call_with_schema_validation!(observations: [ { entity_id: booking.id, text_content: "Synthetic fix one.", fixes: [ issue.id ] } ])
    single = GraphWriteService.execute_one("create_observation", operation([ issue.id ]).except(:type))
    expect(single).to include(fixes_linked: [ issue.id ]).and exclude(:next_move)
    expect(links.pluck(2)).to eq(%w[agent agent])
  end

  it "is undone with the write, each link with an audit row in its set" do
    link([ issue.id ])
    set = ChangeSet.where(kind: "graph.write").last
    expect(set.audit_logs.where(auditable_type: "FactResolution", action: "create").count).to eq(1)

    expect(ChangeSetUndo.call(set.uuid, actor: "operator:synth@127.0.0.1")).to be_ok
    expect(links).to eq([])
    expect(MemoryObservation.pluck(:id)).to eq([ issue.id ])
  end
end
