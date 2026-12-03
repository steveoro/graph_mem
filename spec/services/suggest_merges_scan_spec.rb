# frozen_string_literal: true

require "rails_helper"

# SuggestMergesScan (step 3 of docs/plans/mariadb-vector-search-plan.md, 1.98.0): suggest_merges' scan for
# the MCP tool and the REST copy. The id batches, the settings read once per call, the time budget and
# its line, the pairs and their filters, on a few hand-placed vectors. The ann path on the clustered
# fixture: spec/db/suggest_merges_ann_spec.rb.
RSpec.describe SuggestMergesScan do
  include_context "zero-vector placeholders"

  after { AppSettings.where(var: %w[suggest_merges_mode suggest_merges_time_budget_seconds]).delete_all }

  # Unit vectors in the plane of the first two dimensions, at +angle+ degrees: the cosine distance of two
  # is 1 - cos(their angle difference).
  def entity_at(name, angle, type: "Task")
    radians = angle * Math::PI / 180
    assign_test_embedding!(MemoryEntity.create!(name: name, entity_type: type), Math.cos(radians), Math.sin(radians))
  end

  def pairs(result) = result.suggestions.map { |pair| [ pair[:entity_a][:entity_id], pair[:entity_b][:entity_id] ] }

  # A clock that advances one second each time it is read.
  def ticking_clock
    now = 0
    -> { now += 1 }
  end

  let!(:first) { entity_at("SynthEntity1", 0) }
  let!(:near) { entity_at("SynthEntity2", 10) }      # 0.0152 from first
  let!(:close) { entity_at("SynthEntity3", 30) }     # 0.134 from first, 0.0603 from near
  let!(:far) { entity_at("SynthEntity4", 90) }       # 1.0 from first
  let!(:other_type) { entity_at("SynthEntity5", 5, type: "Component") }

  it "pairs each entity with its nearest higher-id entities of its type, within the threshold" do
    result = described_class.new(threshold: 0.3, limit: 20).call

    expect(pairs(result)).to eq([ [ first.id, near.id ], [ first.id, close.id ], [ near.id, close.id ] ])
    expect(result.suggestions.first).to eq(
      entity_a: { entity_id: first.id, name: "SynthEntity1", entity_type: "Task" },
      entity_b: { entity_id: near.id, name: "SynthEntity2", entity_type: "Task" },
      cosine_distance: (1 - Math.cos(10 * Math::PI / 180)).round(4), recommendation: "high_confidence_merge"
    )
    expect(result.suggestions.map { |pair| pair[:recommendation] }).to eq(%w[high_confidence_merge high_confidence_merge high_confidence_merge])
    expect(result).to have_attributes(checked: 5, total: nil, stopped: false, mode: :exact, note: nil)
  end

  it "pairs across types when same_type is off (the REST copy), and scans only entity_type when given" do
    expect(pairs(described_class.new(threshold: 0.3, limit: 20, same_type: false).call))
      .to eq([ [ first.id, other_type.id ], [ first.id, near.id ], [ first.id, close.id ], [ near.id, other_type.id ],
               [ near.id, close.id ], [ close.id, other_type.id ] ])
    expect(pairs(described_class.new(threshold: 0.3, limit: 20, entity_type: "Component").call)).to eq([])
  end

  it "keeps at most 3 candidates per entity, nearest first, and stops at the limit" do
    extra = [ 2, 4, 6 ].map { |angle| entity_at("SynthEntityExtra#{angle}", angle) }

    result = described_class.new(threshold: 0.3, limit: 20).call
    expect(result.suggestions.select { |pair| pair[:entity_a][:entity_id] == first.id }.map { |pair| pair[:entity_b][:entity_id] })
      .to eq([ extra[0].id, extra[1].id, extra[2].id ])
    expect(described_class.new(threshold: 0.3, limit: 2).call.suggestions.size).to eq(2)
  end

  it "skips a pair a review suppression covers" do
    allow(CompactionReviewService).to receive(:suppressed?).and_call_original
    allow(CompactionReviewService).to receive(:suppressed?)
      .with("entity_merge", hash_including(entity_b: hash_including(entity_id: near.id))).and_return(true)

    expect(pairs(described_class.new(threshold: 0.3, limit: 20).call)).to eq([ [ first.id, close.id ], [ near.id, close.id ] ])
  end

  it "walks the entities in id batches, reading ids, names and types, and each vector on its own" do
    stub_const("#{described_class}::BATCH_SIZE", 2)
    statements = []
    callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?("memory_entities") }

    result = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { described_class.new(threshold: 0.3, limit: 20).call }

    expect(pairs(result)).to eq([ [ first.id, near.id ], [ first.id, close.id ], [ near.id, close.id ] ])
    batches = statements.grep(/ORDER BY `memory_entities`.`id` ASC LIMIT 2/)
    expect(batches.size).to eq(3)
    expect(batches).to all(start_with("SELECT `memory_entities`.`id`, `memory_entities`.`name`, `memory_entities`.`entity_type` FROM"))
    vectors = statements.grep(/\ASELECT `memory_entities`.`embedding`/)
    expect(vectors.size).to eq(5)
    distances = statements - batches - vectors
    expect(distances.size).to eq(5)
    expect(distances).to all(include("(SELECT `memory_entities`.`id`, `memory_entities`.`name`, `memory_entities`.`entity_type`, VEC_DISTANCE_COSINE("))
    expect(statements.grep(/memory_entities`?\.\* FROM `?memory_entities\b/)).to be_empty
  end

  describe "the settings" do
    it "reads the mode and the budget once per call" do
      allow(AppSettings).to receive(:suggest_merges_ann?).and_call_original
      allow(AppSettings).to receive(:suggest_merges_budget_seconds).and_call_original

      described_class.new(threshold: 0.3, limit: 20).call

      expect(AppSettings).to have_received(:suggest_merges_ann?).once
      expect(AppSettings).to have_received(:suggest_merges_budget_seconds).once
    end

    it "runs the ann path when suggest_merges_mode is ann and the VECTOR KEY exists, exact otherwise" do
      AppSettings.suggest_merges_mode = "ann"
      expect(described_class.new(threshold: 0.3, limit: 20).call.mode).to eq(:ann)

      allow(VectorQuery).to receive(:index_ready?).with(:memory_entities).and_return(false)
      expect(described_class.new(threshold: 0.3, limit: 20).call.mode).to eq(:exact)

      AppSettings.suggest_merges_mode = "exact"
      allow(VectorQuery).to receive(:index_ready?).and_call_original
      expect(described_class.new(threshold: 0.3, limit: 20).call.mode).to eq(:exact)
    end
  end

  describe "the time budget" do
    it "stops when it runs out, and says how many entities it checked" do
      # The clock is read once for the deadline, then before each entity: 1 + 5 s leaves 4 entities.
      result = described_class.new(threshold: 0.3, limit: 20, budget_seconds: 5, clock: ticking_clock).call

      expect(result).to have_attributes(checked: 4, total: 5, stopped: true)
      expect(result.note).to eq("Scan stopped after the time budget: 4 of 5 entities checked.")
      expect(pairs(result)).to eq([ [ first.id, near.id ], [ first.id, close.id ], [ near.id, close.id ] ])
    end

    it "counts only the entities of entity_type in the line" do
      result = described_class.new(threshold: 0.3, limit: 20, entity_type: "Task", budget_seconds: 2, clock: ticking_clock).call

      expect(result.note).to eq("Scan stopped after the time budget: 1 of 4 entities checked.")
    end

    it "reads suggest_merges_time_budget_seconds when no budget is given" do
      AppSettings.suggest_merges_time_budget_seconds = 3

      expect(described_class.new(threshold: 0.3, limit: 20, clock: ticking_clock).call.checked).to eq(2)
    end

    it "doesn't report a stop when the limit comes first, or the scan ends in time" do
      expect(described_class.new(threshold: 0.3, limit: 1, budget_seconds: 2, clock: ticking_clock).call)
        .to have_attributes(stopped: false, note: nil, checked: 1)
      expect(described_class.new(threshold: 0.3, limit: 20, budget_seconds: 6, clock: ticking_clock).call)
        .to have_attributes(stopped: false, checked: 5)
    end
  end

  it "never anchors on an unembedded entity or pairs with one" do
    pending_entity = unembedded { MemoryEntity.create!(name: "SynthEntity6", entity_type: "Task") }

    result = described_class.new(threshold: 0.3, limit: 20).call

    expect(pairs(result).flatten).not_to include(pending_entity.id)
    expect(result.checked).to eq(5)
  end
end
