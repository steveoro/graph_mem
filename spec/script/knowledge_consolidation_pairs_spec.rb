# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("script/knowledge_consolidation/cli").to_s

# R4-0's review pairs (plan items 6 and 7): a row whose payload carries no distance gets it, and its
# band, from the two facts' stored vectors, in one query over every such row; nil when either fact has
# no vector yet (the zero-vector placeholder, `embedded_at` NULL). Synthetic 768-dim vectors are
# written to the real column, as the vector search specs do.
RSpec.describe KnowledgeConsolidationMeasure::Pairs, :with_test_embeddings do
  let(:entity) { MemoryEntity.create!(name: "SynthApp Notes", entity_type: "Component") }
  let(:facts) { Array.new(4) { |index| fs_observe!(entity, "synth pairing note #{index}") } }

  # A unit vector on axis 0 tilted towards axis 1, at `distance` (cosine) from axis 0.
  def vector(distance)
    cosine = 1.0 - distance
    Array.new(768, 0.0).tap do |values|
      values[0] = cosine
      values[1] = Math.sqrt(1 - (cosine**2))
    end
  end

  def store_vector!(fact, values)
    connection = ActiveRecord::Base.connection
    connection.execute("UPDATE memory_observations SET embedding = VEC_FromText(#{connection.quote("[#{values.join(',')}]")}), " \
                       "embedded_at = UTC_TIMESTAMP(6) WHERE id = #{Integer(fact.id)}")
  end

  def row(kind, payload)
    MaintenanceReportRow.create!(report_type: "compaction_review", row_uuid: SecureRandom.uuid, kind: kind, status: "active",
                                 signature: "#{kind}|#{SecureRandom.hex(4)}", payload: payload.merge("kind" => kind), created_at: 2.days.ago)
  end

  def supersede(source, outdated, signals = {})
    row("fact_supersede", { "fact_observation_id" => source.id, "observation_id" => outdated.id, "signals" => signals })
  end

  def contradiction(first, second, distance = nil)
    row("contradiction", { "observation_id_1" => first.id, "observation_id_2" => second.id, "distance" => distance }.compact)
  end

  # The pairs' [distance, band], by row, and the distance queries the fill sent.
  def filled
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("VEC_DISTANCE_COSINE") }
    pairs = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { described_class.load(now: Time.current).fill_distances }
    [ pairs.pairs.to_h { |pair| [ pair.id, [ pair.distance, pair.band ] ] }, queries.size ]
  end

  it "fills in the distance and the band of every row without one in one query, and nil when a fact has no vector" do
    source, near, far, bare = facts
    { source => 0.0, near => 0.1, far => 0.3 }.each { |fact, distance| store_vector!(fact, vector(distance)) }
    rows = [ supersede(source, near), supersede(source, near), contradiction(far, source), supersede(source, bare), contradiction(source, near, 0.42),
             supersede(source, far, { "distance" => 0.05 }) ]

    distances, queries = filled

    expect(rows.map { |row| distances.fetch(row.id) }).to eq([ [ 0.1, "near" ], [ 0.1, "near" ], [ 0.3, "far" ], [ nil, "none" ], [ 0.42, "far" ],
                                                               [ 0.05, "near" ] ])
    expect(queries).to eq(1)
  end

  it "sends no query when every row carries its distance, or without the vector columns" do
    source, near = facts
    store_vector!(source, vector(0.0))
    store_vector!(near, vector(0.1))
    given = contradiction(source, near, 0.2)

    expect(filled).to eq([ { given.id => [ 0.2, "far" ] }, 0 ])

    bare = supersede(source, near)
    allow(EmbeddingService).to receive(:vector_enabled?).and_return(false)
    expect(filled).to eq([ { given.id => [ 0.2, "far" ], bare.id => [ nil, "none" ] }, 0 ])
  end
end
