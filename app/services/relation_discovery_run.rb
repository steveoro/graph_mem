# frozen_string_literal: true

# What a dream-state run's mention rule counted (Dream State R3-2, plan item 2): one internal
# MaintenanceReport per run (`relation_discovery_run`, MaintenanceReport::INTERNAL_REPORT_TYPES, so
# `get_maintenance_reports`' enum doesn't change), found by the run's id, added to after each holder,
# and written into `relation_verbs` when phase 5 ends, by RelationDiscoveryFinishJob (outside the run's
# row lock). Counts are the run's own, never summed across
# runs; `dream_state_status` gains no stat. Since R3-3a it also keeps each use as a candidate edge
# (`candidates`: holder, mentioned entity, fact, verb, shape) and what RelationLinkWriter did with them
# (`links`, written once). Its data:
#
#   { "source" => "compaction_run", "source_ref" => 12, "started_at" => "…", "finished_at" => "…",
#     "holders" => 31, "skips" => { "skipped_related" => 40, "none" => 9, … },
#     "verbs" => { "add|knowledge_code" => { "uses" => 5, "pairs" => 4, "holders" => 3, "passive" => 1,
#                                            "types" => { "Step > Service" => 5 }, "examples" => [41, 57, 90] } },
#     "candidates" => [[7, 9, 41, "add", "knowledge_code"], …], "links" => { "written" => { "add|knowledge_code" => 4 }, … } }
class RelationDiscoveryRun
  REPORT_TYPE = "relation_discovery_run"
  SOURCE = "compaction_run"
  MAX_EXAMPLES = 3
  # A candidate edge, as stored in the report.
  CANDIDATE_FIELDS = %i[holder_id mentioned_id observation_id verb shape].freeze
  # One of a verb's example facts and the entity it names (`mentioned` nil when the newest run's candidates
  # don't hold it, or it is gone); the fact's own entity is `fact.memory_entity`.
  Example = Data.define(:fact, :mentioned)

  class << self
    # Adds one holder's counts to the run's report.
    #
    # @param run [CompactionRun]
    # @param result [RelationshipDiscoveryStrategy::MentionLinks::Result]
    # @return [void]
    def record(run, result)
      return if result.uses.empty? && result.skips.empty?

      update(run) do |data|
        data["holders"] += 1 if result.uses.any?
        result.skips.each { |key, count| data["skips"][key] = data["skips"].fetch(key, 0) + count }
        result.uses.group_by { |use| "#{use.verb}|#{use.shape}" }.each { |key, uses| add(data["verbs"][key] ||= empty_verb, uses) }
        data["candidates"] = data["candidates"].to_a + result.uses.map { |use| use.to_h.values_at(*CANDIDATE_FIELDS) }
      end
    end

    # Stamps what the run's link pass did (RelationLinkWriter): a report with `links` is never written again.
    #
    # @param run [CompactionRun]
    # @param links [Hash] the pass's counts
    # @return [void]
    def links!(run, links)
      update(run) { |data| data["links"] = links }
    end

    # Ends the run's counting: stamps the report, seeds the vocabulary if needed, writes each (verb,
    # shape)'s counts into `relation_verbs` (zero for a row this run didn't count; a learned row still
    # counting with no use is deleted) and decides the candidates (RelationVerbAdoption).
    #
    # @param run [CompactionRun]
    # @return [Hash] RelationVerbAdoption's counts
    def finish(run)
      data = update(run) { |report| report["finished_at"] = Time.current.iso8601 }
      RelationVerbSeed.ensure!
      write_counts(data["verbs"])
      RelationVerbAdoption.call
    end

    # @param run [CompactionRun]
    # @return [MaintenanceReport, nil]
    def report_for(run)
      MaintenanceReport.by_type(REPORT_TYPE).where("JSON_VALUE(data, '$.source_ref') = ?", run.id.to_s).first
    end

    # @return [MaintenanceReport, nil] the newest finished report
    def latest = MaintenanceReport.by_type(REPORT_TYPE).recent.find { |report| report.data["finished_at"].present? }

    # One of the verb's example facts with the entity it names, for Change… (1.100.2): the examples come from
    # the newest finished run, so its candidate edges say which entity each one names. The first example
    # whose named entity is still there wins, else the first fact still there.
    #
    #   RelationDiscoveryRun.example_for(verb) # => #<data Example fact=#<MemoryObservation …>, mentioned=#<MemoryEntity …>>
    #
    # @param verb [RelationVerb]
    # @return [Example, nil] nil when none of its example facts is left
    def example_for(verb)
      ids = Array(verb.example_observation_ids).map(&:to_i)
      facts = MemoryObservation.where(id: ids).includes(:memory_entity).index_by(&:id)
      return if facts.empty?

      named = Array(latest&.data&.fetch("candidates", nil)).each_with_object({}) do |(_, mentioned_id, observation_id, key, shape), found|
        found[observation_id.to_i] ||= mentioned_id.to_i if key == verb.verb && shape == verb.shape
      end
      entities = MemoryEntity.where(id: named.values_at(*ids).compact).index_by(&:id)
      id = ids.find { |candidate| facts[candidate] && entities[named[candidate]] } || ids.find { |candidate| facts[candidate] }
      Example.new(fact: facts[id], mentioned: entities[named[id]])
    end

    private

    def update(run)
      report = report_for(run) || MaintenanceReport.create!(report_type: REPORT_TYPE, data: initial_data(run))
      data = report.data.deep_dup
      yield data
      report.update!(data: data)
      data
    end

    def initial_data(run)
      { "source" => SOURCE, "source_ref" => run.id, "started_at" => Time.current.iso8601, "finished_at" => nil, "holders" => 0,
        "skips" => {}, "verbs" => {}, "candidates" => [] }
    end

    def empty_verb = { "uses" => 0, "pairs" => 0, "holders" => 0, "passive" => 0, "types" => {}, "examples" => [] }

    # One holder's uses of one (verb, shape): a holder is visited once per run, so its distinct
    # mentioned entities are its pairs and it counts once among the holders.
    def add(entry, uses)
      entry["uses"] += uses.size
      entry["pairs"] += uses.map(&:mentioned_id).uniq.size
      entry["holders"] += 1
      entry["passive"] += uses.count(&:passive)
      uses.each { |use| entry["types"][use.type_pair] = entry["types"].fetch(use.type_pair, 0) + 1 }
      entry["examples"] = (entry["examples"] + uses.map(&:observation_id)).uniq.first(MAX_EXAMPLES)
    end

    def write_counts(verbs)
      now = Time.current
      rows = RelationVerb.all.index_by { |row| "#{row.verb}|#{row.shape}" }
      RelationVerb.transaction do
        rows.except(*verbs.keys).each_value do |row|
          next row.destroy! if row.source == "learned" && row.status == "counting"

          row.update!(uses: 0, pairs: 0, holders: 0, passive_uses: 0, type_pairs: {}, example_observation_ids: [], counted_at: now)
        end
        verbs.each do |key, entry|
          verb, shape = key.split("|", 2)
          (rows[key] || RelationVerb.new(verb: verb, shape: shape))
            .update!(uses: entry["uses"], pairs: entry["pairs"], holders: entry["holders"], passive_uses: entry["passive"],
                     type_pairs: entry["types"], example_observation_ids: entry["examples"], counted_at: now)
        end
      end
    end
  end
end
