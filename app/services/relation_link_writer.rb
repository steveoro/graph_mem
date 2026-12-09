# frozen_string_literal: true

# Writes the mention rule's edges (Dream State R3-3a, plan item 5), once per run, in RelationDiscoveryFinishJob
# after the counting and the adoption: never inside the run's row lock, and with no network call.
#
# 1. **Self-correction first** (RelationLinkReverts): the reverts of the last 90 days suppress their pairs and
#    may suspend verbs, every run, whether or not the switch is on.
# 2. With `relation_links_auto_apply` on, **one pass over the run's candidate edges** (the report's
#    `candidates`) whose verb is confirmed in that shape: the edge runs the mapping's way (`direction` "to":
#    mentioned → holder). A verb whose type RelationVocabulary.refused? is skipped (answer 31, defence in
#    depth). **One edge per pair per run**: a pair whose uses give two different edges gets no edge but one
#    review row, a `relationship_proposal` with `rule: "mention"` and every mapping in `evidence`.
# 3. **Write-time checks** (each skip counted): both entities and the fact (active) still there, no edge
#    between the two (either direction, any type, active or ended), the pair not suppressed. **Caps**:
#    PER_VERB per (verb, shape), PER_ENTITY per mentioned entity, `relation_links_per_run` in all; what a cap
#    leaves, the next run finds again.
# 4. **One change set** (`dream.relation_links`, actor `compaction:<run id>`, the audit undo), each edge a
#    MemoryRelation.create! with `properties: { source:, verb:, shape:, observation_id:, run_id: }`, and its
#    summary the digest ("37 relation links: add 21, fix 9, block by 7"). No membership lock: never part_of.
#
# What it did is stamped in the run's report (`links`); a stamped run is never written again.
#
#   RelationLinkWriter.call(run)
#   # => { "reverts" => {...}, "auto_apply" => true, "written" => { "add|knowledge_code" => 3 }, "exceptions" => 1,
#   #      "skips" => { "linked" => 2 }, "capped" => { "entity" => 1 }, "change_set" => "…uuid…" }
class RelationLinkWriter
  KIND = RelationLinkReverts::KIND
  SOURCE = "relation_discovery"
  PER_VERB = 25
  PER_ENTITY = 10
  REPORT_TYPE = RelationshipDiscoveryStrategy::MentionLinks::SUPPRESSION_REPORT_TYPE

  Edge = Data.define(:from_id, :to_id, :type, :direction, :verb, :shape, :holder_id, :mentioned_id, :observation_id) do
    def pair_key = RelationshipDiscoveryStrategy::MentionLinks.pair_key(holder_id, mentioned_id)
    def key = "#{verb}|#{shape}"
  end

  # @param run [CompactionRun]
  # @return [Hash, nil] what the pass did; nil when the run's counting isn't finished or the pass already ran
  def self.call(run) = new(run).call

  # @param written [Hash{String => Integer}] edges per "verb|shape"
  # @return [String] "37 relation links: add 21, fix 9, block by 7"
  def self.summary(written)
    by_verb = written.each_with_object(Hash.new(0)) { |(key, count), sums| sums[key.split("|").first] += count }
    parts = by_verb.sort_by { |verb, count| [ -count, verb ] }.map { |verb, count| "#{verb} #{count}" }
    total = written.values.sum
    "#{total} relation link#{'s' unless total == 1}: #{parts.join(', ')}"
  end

  def initialize(run)
    @run = run
    @actor = "compaction:#{run.id}"
    @skips = Hash.new(0)
    @capped = Hash.new(0)
  end

  def call
    data = RelationDiscoveryRun.report_for(@run)&.data
    return unless data && data["finished_at"].present? && !data.key?("links")

    links = { "reverts" => Current.set(actor: @actor) { RelationLinkReverts.call } }
    links["auto_apply"] = AppSettings.review_flag?(:relation_links_auto_apply)
    if links["auto_apply"]
      edges, conflicts = plan(data["candidates"].to_a)
      load_state(edges + conflicts.flatten)
      links.merge!(write(check(edges)), "exceptions" => queue(conflicts).size)
    end
    links.merge!("skips" => @skips, "capped" => @capped)
    RelationDiscoveryRun.links!(@run, links)
    links
  end

  private

  # @return [Array(Array<Edge>, Array<Array<Edge>>)] one edge per pair, and the pairs whose edges differ
  def plan(candidates)
    verbs = RelationVerb.where(status: "confirmed").index_by { |row| [ row.verb, row.shape ] }
    mapped = candidates.filter_map do |holder_id, mentioned_id, observation_id, verb, shape|
      row = verbs[[ verb, shape ]] or next
      next skip("refused_type") if RelationVocabulary.refused?(row.relation_type)

      from, to = row.direction == "to" ? [ mentioned_id, holder_id ] : [ holder_id, mentioned_id ]
      Edge.new(from_id: from, to_id: to, type: row.relation_type, direction: row.direction, verb: verb, shape: shape,
               holder_id: holder_id, mentioned_id: mentioned_id, observation_id: observation_id)
    end
    pairs = mapped.sort_by { |edge| [ edge.observation_id, edge.mentioned_id ] }.group_by(&:pair_key).values
    single, conflicts = pairs.partition { |uses| uses.uniq { |edge| [ edge.from_id, edge.to_id, edge.type ] }.size == 1 }
    [ single.map(&:first), conflicts ]
  end

  # The write-time state of every pair the pass may touch: live entities and active facts, the linked pairs
  # (either direction, any type, active or ended) and the suppressed ones.
  def load_state(edges)
    ids = edges.flat_map { |edge| [ edge.holder_id, edge.mentioned_id ] }.uniq
    @alive = MemoryEntity.where(id: ids).pluck(:id).to_set
    @facts = MemoryObservation.active.where(id: edges.map(&:observation_id)).pluck(:id).to_set
    @linked = MemoryRelation.where(from_entity_id: ids, to_entity_id: ids).pluck(:from_entity_id, :to_entity_id)
                            .to_set { |pair| RelationshipDiscoveryStrategy::MentionLinks.pair_key(pair) }
    @suppressed = MaintenanceReportSuppression.in_force.where(report_type: REPORT_TYPE, signature: edges.map(&:pair_key)).pluck(:signature).to_set
  end

  # @return [Boolean] true when the edge can't be written now (its reason counted among the skips)
  def stale?(edge)
    reason = if !(@alive.include?(edge.holder_id) && @alive.include?(edge.mentioned_id) && @facts.include?(edge.observation_id))
      "gone"
    elsif @linked.include?(edge.pair_key)
      "linked"
    elsif @suppressed.include?(edge.pair_key)
      "suppressed"
    end
    skip(reason) if reason
    reason.present?
  end

  # @return [Array<Edge>] the edges that pass the write-time checks, within the caps
  def check(edges)
    per_verb = Hash.new(0)
    per_entity = Hash.new(0)
    limit = AppSettings.review_number(:relation_links_per_run)
    edges.select do |edge|
      next if stale?(edge)
      next cap("verb") if per_verb[edge.key] >= PER_VERB
      next cap("entity") if per_entity[edge.mentioned_id] >= PER_ENTITY
      next cap("run") if per_verb.values.sum >= limit

      per_verb[edge.key] += 1
      per_entity[edge.mentioned_id] += 1
    end
  end

  # @return [Hash] `written` per "verb|shape" and the change set's uuid
  def write(edges)
    written = Hash.new(0)
    return { "written" => written } if edges.empty?

    set = Current.set(actor: @actor) do
      ActiveRecord::Base.transaction do
        ChangeSet.record(kind: KIND, actor: @actor) do |context|
          edges.each { |edge| written[edge.key] += 1 if create(edge) }
          context.id && ChangeSet.find(context.id).tap { |row| row.update_columns(summary: self.class.summary(written)) }
        end
      end
    end
    { "written" => written, "change_set" => set&.uuid }
  end

  def create(edge)
    MemoryRelation.transaction(requires_new: true) do
      MemoryRelation.create!(from_entity_id: edge.from_id, to_entity_id: edge.to_id, relation_type: edge.type,
                             properties: { source: SOURCE, verb: edge.verb, shape: edge.shape, observation_id: edge.observation_id, run_id: @run.id })
    end
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, RelationSemantics::ValidationError
    skip("invalid")
  end

  # The pairs whose facts give two different confirmed edges: one review row each (a suppressed or pending
  # pair key is skipped by the seeding).
  # @return [Array<MaintenanceReportRow>]
  def queue(conflicts)
    items = conflicts.filter_map do |uses|
      edges = uses.select { |edge| @facts.include?(edge.observation_id) }.uniq { |edge| [ edge.from_id, edge.to_id, edge.type ] }
      exception_item(edges) unless edges.size < 2 || stale?(edges.first)
    end
    CompactionReviewService.seed_report(report_type: REPORT_TYPE, source: "compaction_run", source_ref: @run.id, items: items)
  end

  def exception_item(edges)
    names = MemoryEntity.where(id: edges.flat_map { |edge| [ edge.from_id, edge.to_id ] }).pluck(:id, :name).to_h
    return if names.size < 2

    first = edges.first
    readings = edges.map { |edge| "'#{edge.verb}' (#{names[edge.from_id]} #{edge.type} #{names[edge.to_id]})" }
    { id: SecureRandom.uuid, kind: "relationship_proposal", rule: "mention", from_entity_id: first.from_id, to_entity_id: first.to_id,
      from_name: names[first.from_id], to_name: names[first.to_id], relation_type: first.type, confidence_band: "medium", score: 0,
      supporting_observation_ids: edges.map(&:observation_id).uniq,
      explanation: "Confirmed verbs give different relations for this pair: #{readings.join(' and ')}. Pick one, or dismiss to leave the pair unlinked.",
      evidence: { mappings: edges.map { |edge| mapping(edge) } } }
  end

  def mapping(edge)
    { verb: edge.verb, shape: edge.shape, relation_type: edge.type, direction: edge.direction, from_entity_id: edge.from_id,
      to_entity_id: edge.to_id, observation_id: edge.observation_id }
  end

  def skip(key)
    @skips[key] += 1
    nil
  end

  def cap(key)
    @capped[key] += 1
    nil
  end
end
