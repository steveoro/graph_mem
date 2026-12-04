# frozen_string_literal: true

# Step 6b of docs/plans/done/mariadb-vector-search-plan.md (PR H): with the FULLTEXT switch off, search (summary
# and subgraph modes) and summarize's entity lookup must give exactly what they gave before the channel
# existed. This is a small synthetic graph, committed (InnoDB FULLTEXT only sees committed rows, so the
# channel would find these names if it ran), and the calls whose whole output is compared with
# spec/fixtures/search/fulltext_off_golden.json, captured from the code before PR H.
#
# Step 6c (PR I) extends it for the facts' FULLTEXT channel: four "Gold" entities whose facts hold words no
# name holds (and none of the words of PR H's queries, so PR H's entries are unchanged), one fact obsolete, and
# the calls after "summarize service order", aimed at those facts, captured from the code before PR I.
#
# Ids differ on every run, so the snapshot names records instead: an entity by "E:<name>", a fact by
# "O:<content>", a relation by "R:<from> <type> <to>". The clock is frozen at NOW.
#
#   seed_fulltext_identity_set!
#   stub_fulltext_identity_vectors!
#   fulltext_identity_snapshot # => { "hybrid synth order service" => [...], "subgraph ..." => {...}, ... }
#   cleanup_fulltext_identity_set!
module FulltextIdentitySet
  include ActiveSupport::Testing::TimeHelpers

  NOW = Time.utc(2026, 11, 16, 12)
  GOLDEN_PATH = Rails.root.join("spec/fixtures/search/fulltext_off_golden.json")
  PROJECT = "Synth Gold Project"
  # name, type, aliases, member of PROJECT
  ENTITIES = [
    [ "Synth Order Service", "Service", "order-svc, Billing Gateway", true ],
    [ "Synth Service for Orders", "Component", nil, true ],
    [ "SynthOrderLedger", "Model", "ledger", false ],
    [ "synth_order_cache", "Component", "Order Cache", true ],
    [ "Synth Inventory Service", "Service", nil, false ],
    [ "Synth Payment Gateway", "Service", "SynthPay", false ],
    [ "Synth Ordering Guide", "BestPractice", nil, false ],
    [ "Synth Report Builder", "Feature", nil, false ],
    # PR I: answers only their facts hold.
    [ "Gold Courier Hub", "Component", nil, false ],
    [ "Gold Lease Keeper", "Feature", nil, false ],
    [ "Gold Night Relay", "Workflow", nil, false ],
    [ "GoldTicketBoard", "Tool", nil, false ]
  ].freeze
  # entity, content, valid_from (nil: undated)
  OBSERVATIONS = [
    [ "Synth Order Service", "Synth order service accepts orders over the queue.", "2026-10-05" ],
    [ "Synth Order Service", "Synth order service retries a failed payment twice.", nil ],
    [ "Synth Service for Orders", "Routes synth orders to the right service.", "2026-10-20" ],
    [ "synth_order_cache", "Caches synth order totals for an hour.", "2026-09-01" ],
    [ "Synth Inventory Service", "Synth inventory service reserves stock for an order.", "2026-10-11" ],
    [ "Synth Report Builder", "Builds the monthly synth order report.", "2026-10-28" ],
    [ "Gold Courier Hub", "Delivers parcel manifests to the warehouse dock every night.", "2026-10-08" ],
    [ "Gold Courier Hub", "Courier hub rejects a manifest without a dock code.", nil ],
    [ "Gold Lease Keeper", "Renews the tenant lease before the deadline.", "2026-10-15" ],
    [ "Gold Night Relay", "Relays warehouse alerts to the night shift mailbox.", "2026-10-22" ],
    [ "GoldTicketBoard", "Tracks the ParcelManifestImporter backlog in tickets.", nil ]
  ].freeze
  # entity, content: facts made obsolete at NOW (PR I: a FULLTEXT match on them must not count)
  OBSOLETE_OBSERVATIONS = [
    [ "Gold Lease Keeper", "Archived parcel manifests for the warehouse dock." ]
  ].freeze
  # from, type, to
  RELATIONS = [
    [ "Synth Order Service", "depends_on", "Synth Inventory Service" ],
    [ "Synth Order Service", "calls", "Synth Payment Gateway" ],
    [ "synth_order_cache", "relates_to", "Synth Order Service" ],
    [ "SynthOrderLedger", "relates_to", "Synth Order Service" ]
  ].freeze
  WINDOW = { occurred_after: "2026-10-01", occurred_before: "2026-10-31" }.freeze

  # Creates the set, committed, at NOW (call inside travel_to). Inline embeddings are off: no vector.
  #
  # @return [Hash{String => MemoryEntity}] by name
  def seed_fulltext_identity_set!
    allow(FactKeywordsJob).to receive(:request!).and_return(false)
    EmbeddingService.suppress_inline_embeddings do
      project = MemoryEntity.create!(name: PROJECT, entity_type: "Project")
      @fulltext_identity = { PROJECT => project }
      ENTITIES.each do |name, type, aliases, member|
        @fulltext_identity[name] = MemoryEntity.create!(name: name, entity_type: type, aliases: aliases,
                                                        project_id: (project.id if member))
      end
      OBSERVATIONS.each do |name, content, valid_from|
        @fulltext_identity[name].memory_observations.create!(content: content, valid_from: valid_from)
      end
      OBSOLETE_OBSERVATIONS.each do |name, content|
        @fulltext_identity[name].memory_observations.create!(content: content, status: MemoryObservation::OBSOLETE_STATUS, obsoleted_at: NOW)
      end
      RELATIONS.each do |from, type, to|
        MemoryRelation.create!(from_entity: @fulltext_identity[from], to_entity: @fulltext_identity[to], relation_type: type)
      end
    end
    @fulltext_identity
  end

  # Removes the set (its facts and relations go with it), and the audit rows it left.
  def cleanup_fulltext_identity_set!
    names = [ PROJECT, *ENTITIES.map(&:first) ]
    ids = MemoryEntity.where(name: names).pluck(:id)
    observation_ids = MemoryObservation.where(memory_entity_id: ids).pluck(:id)
    relation_ids = MemoryRelation.where(from_entity_id: ids).or(MemoryRelation.where(to_entity_id: ids)).pluck(:id)
    MemoryEntity.where(id: ids).where.not(project_id: nil).destroy_all
    MemoryEntity.where(id: ids).destroy_all
    CommittedRows.delete_audit_rows!(entity_ids: ids, observation_ids: observation_ids, relation_ids: relation_ids)
  end

  # The vector channels need an embedding service the specs don't have: fixed answers instead.
  def stub_fulltext_identity_vectors!
    entities = @fulltext_identity
    allow_any_instance_of(VectorSearchStrategy).to receive(:search).and_return(
      [ [ "Synth Report Builder", 0.21 ], [ "Synth Inventory Service", 0.34 ], [ "Synth Order Service", 0.4 ] ]
        .map { |name, distance| VectorSearchStrategy::SearchResult.new(entity: entities[name], distance: distance) }
    )
    allow_any_instance_of(VectorSearchStrategy).to receive(:search_observations)
      .and_return([ "Synth Report Builder", "Synth Payment Gateway", "Synth Order Service" ].map { |name| entities[name].id })
  end

  # Every call the golden covers, by label, normalized.
  #
  # @return [Hash{String => Object}]
  def fulltext_identity_snapshot
    window = TemporalWindow.new(**WINDOW)
    snapshot = {}
    [ "synth order service", "service order", "ord serv", "billing gateway", "order cache", "SynthOrderLedger" ].each do |query|
      snapshot["hybrid #{query}"] = hybrid_rows(HybridSearchStrategy.new.search(query, limit: 20))
    end
    snapshot["hybrid window synth order"] = hybrid_rows(HybridSearchStrategy.new.search("synth order", limit: 20, temporal_window: window))
    snapshot["hybrid text only order"] = hybrid_rows(HybridSearchStrategy.new.search("order", limit: 20, semantic: false))
    [ "synth order service", "service order synth", "gateway" ].each do |query|
      snapshot["summary #{query}"] = normalize_identity(GraphSearch.call(query: query, context_scope: nil))
    end
    snapshot["summary filtered"] = normalize_identity(GraphSearch.call(query: "synth order service", context_scope: nil,
                                                                       entity_types: [ "Service" ], search_in_aliases: false))
    snapshot["summary window"] = normalize_identity(GraphSearch.call(query: "synth order", context_scope: nil, **WINDOW))
    [ "synth order service", "service order synth", "ord serv", "order" ].each do |query|
      snapshot["subgraph #{query}"] = normalize_identity(GraphSearch.call(query: query, context_scope: nil, include: %w[observations relations]))
    end
    snapshot["subgraph window"] = normalize_identity(GraphSearch.call(query: "synth order", context_scope: nil, include: %w[relations], **WINDOW))
    snapshot["subgraph names only"] = normalize_identity(GraphSearch.call(query: "order", context_scope: nil, include: %w[relations],
                                                                          search_in_observations: false, per_page: 5, page: 2))
    [ "synth order service", "service order" ].each do |query|
      snapshot["summarize #{query}"] = normalize_identity(SummarizerService.call(query: query))
    end
    fact_snapshot(snapshot, window)
    JSON.parse(JSON.generate(snapshot))
  end

  # A value as the golden compares it: the facts of a subgraph entity and the relations of a subgraph come
  # from queries with no ORDER BY, so their order is the plan's (it changed between runs of one test database
  # on the same code: the index MariaDB picks for the facts' preload decides it); sorted by label here.
  #
  # @param value [Object] a snapshot entry, as parsed from JSON
  # @return [Object] the same, those lists sorted
  def golden_comparable(value)
    case value
    when Hash
      value.to_h do |key, item|
        item = golden_comparable(item)
        item = item.sort_by { |row| row["observation_id"].to_s } if key == "observations" && item.is_a?(Array) && item.all?(Hash)
        item = item.sort_by { |row| row["relation_id"].to_s } if key == "relations" && item.is_a?(Array) && item.all?(Hash)
        [ key, item ]
      end
    when Array then value.map { |item| golden_comparable(item) }
    else value
    end
  end

  private

  # PR I: the calls aimed at the Gold entities' facts (phrases, word order, word prefixes, a CamelCase word, an
  # obsolete fact's words), in every mode.
  def fact_snapshot(snapshot, window)
    [ "parcel manifests", "manifest parcel warehouse", "ware dock" ].each do |query|
      snapshot["hybrid fact #{query}"] = hybrid_rows(HybridSearchStrategy.new.search(query, limit: 20))
    end
    snapshot["hybrid fact window warehouse"] = hybrid_rows(HybridSearchStrategy.new.search("warehouse", limit: 20, temporal_window: window))
    snapshot["hybrid fact text only tenant lease"] = hybrid_rows(HybridSearchStrategy.new.search("tenant lease", limit: 20, semantic: false))
    [ "parcel manifest", "dock warehouse" ].each do |query|
      snapshot["summary fact #{query}"] = normalize_identity(GraphSearch.call(query: query, context_scope: nil))
    end
    snapshot["summary fact facts only"] = normalize_identity(GraphSearch.call(query: "warehouse dock", context_scope: nil, search_in_name: false,
                                                                             search_in_type: false, search_in_aliases: false))
    [ "parcel manifests", "manifests parcel", "ware dock", "importer manifest" ].each do |query|
      snapshot["subgraph fact #{query}"] = normalize_identity(GraphSearch.call(query: query, context_scope: nil, include: %w[observations relations]))
    end
    snapshot["subgraph fact facts only"] = normalize_identity(GraphSearch.call(query: "dock manifest", context_scope: nil, include: %w[observations],
                                                                              search_in_name: false, search_in_aliases: false))
    snapshot["subgraph fact window"] = normalize_identity(GraphSearch.call(query: "warehouse", context_scope: nil, include: %w[observations], **WINDOW))
    snapshot["summarize fact warehouse parcel"] = normalize_identity(SummarizerService.call(query: "warehouse parcel"))
  end

  def hybrid_rows(results)
    results.map { |result| [ result.entity.name, result.score, result.matched_fields ] }
  end

  def identity_labels
    @identity_labels ||= begin
      entities = @fulltext_identity.values.to_h { |entity| [ entity.id, "E:#{entity.name}" ] }
      observations = MemoryObservation.where(memory_entity_id: entities.keys).pluck(:id, :content).to_h { |id, content| [ id, "O:#{content}" ] }
      relations = MemoryRelation.where(from_entity_id: entities.keys).pluck(:id, :from_entity_id, :relation_type, :to_entity_id)
                                .to_h { |id, from, type, to| [ id, "R:#{entities[from]} #{type} #{entities[to]}" ] }
      { entity: entities, observation: observations, relation: relations }
    end
  end

  ENTITY_KEYS = %w[entity_id from_entity_id to_entity_id project_id memory_entity_id start_entity_id].freeze
  OBSERVATION_KEYS = %w[observation_id superseded_by_id].freeze

  # Replaces the seeded records' ids with their labels, by key (and, for a bare `id`, by what the hash is).
  def normalize_identity(value, parent = nil)
    case value
    when Hash
      value.to_h { |key, item| [ key.to_s, normalize_identity_pair(key.to_s, item, value) ] }
    when Array
      value.map { |item| normalize_identity(item, parent) }
    when String # summarize's text cites facts as "[observation_id=12]"
      value.gsub(/observation_id=(\d+)/) { "observation_id=#{identity_labels[:observation].fetch(::Regexp.last_match(1).to_i, ::Regexp.last_match(1))}" }
    else
      value
    end
  end

  def normalize_identity_pair(key, item, hash)
    labels = identity_labels
    return item.is_a?(Array) ? item.map { |id| labels[:entity].fetch(id, id) } : item if key == "entity_ids"
    return normalize_identity(item, hash) unless item.is_a?(Integer)
    return labels[:entity].fetch(item, item) if ENTITY_KEYS.include?(key)
    return labels[:observation].fetch(item, item) if OBSERVATION_KEYS.include?(key)
    return labels[:relation].fetch(item, item) if key == "relation_id"
    return item unless key == "id"

    kind = if hash.key?(:content) || hash.key?("content") then :observation
    elsif hash.key?(:relation_type) || hash.key?("relation_type") then :relation
    else :entity
    end
    labels[kind].fetch(item, item)
  end
end

RSpec.configure do |config|
  config.include FulltextIdentitySet, :fulltext_identity
end
