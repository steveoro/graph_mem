# frozen_string_literal: true

require "rails_helper"

# Dream State R3-1: the knowledge types setting, read and matched with DependencyLikeTypes' list handling.
RSpec.describe DiscoveryKnowledgeTypes do
  let(:default) { "Task, Issue, PossibleSolution, Step, Feature, BestPractice, TaskList, Workflow, ProjectPlan, Error, Documentation" }

  it "defaults to answer 27's list, matched by canonical type, case-insensitively" do
    types = described_class.current

    expect(AppSettings.discovery_knowledge_types_list).to eq(default)
    expect(types.types.size).to eq(11)
    %w[Task todo Issue bug issues PossibleSolution solution Step steps Feature BestPractice TaskList tasklist Workflow
       ProjectPlan Error Documentation docs].each do |type|
      expect(types.match?(type)).to be(true), type
    end
    [ "Service", "Component", "CodeItem", "Project", "", nil ].each do |type|
      expect(types.match?(type)).to be(false), type.inspect
    end
  end

  it "reads the setting uncached; a blank list matches nothing" do
    AppSettings.discovery_knowledge_types = ""
    expect(described_class.current).to be_empty
    expect(described_class.current.match?("Task")).to be(false)

    AppSettings.discovery_knowledge_types = "SynthNote"
    expect(described_class.current.match?("synthnote")).to be(true)
    expect(DependencyLikeTypes.current.match?("synthnote")).to be(false)
  end

  it "tells a knowledge entity from a code entity or a Project" do
    task = MemoryEntity.create!(name: "SynthTask #{SecureRandom.hex(3)}", entity_type: "todo")
    service = MemoryEntity.create!(name: "SynthService #{SecureRandom.hex(3)}", entity_type: "Service")
    project = MemoryEntity.create!(name: "SynthApp #{SecureRandom.hex(3)}", entity_type: "Project")

    expect([ task, service, project, nil ].map { |entity| described_class.current.entity?(entity) }).to eq([ true, false, false, false ])
  end

  it "checks a posted list as DependencyLikeTypes does" do
    expect(described_class.check(" task ,Issue,, TASK ")).to eq([ [], "task, Issue" ])
    expect(described_class.check("Task, Project").first).to eq(%w[Project])
  end
end
