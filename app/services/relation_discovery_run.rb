# frozen_string_literal: true

# What a dream-state run's mention rule counted (Dream State R3-2, plan item 2): one internal
# MaintenanceReport per run (`relation_discovery_run`, MaintenanceReport::INTERNAL_REPORT_TYPES, so
# `get_maintenance_reports`' enum doesn't change), found by the run's id, added to after each holder,
# and written into `relation_verbs` when phase 5 ends, by RelationDiscoveryFinishJob (outside the run's
# row lock). Counts are the run's own, never summed across
# runs; `dream_state_status` gains no stat. Its data:
#
#   { "source" => "compaction_run", "source_ref" => 12, "started_at" => "…", "finished_at" => "…",
#     "holders" => 31, "skips" => { "skipped_related" => 40, "none" => 9, … },
#     "verbs" => { "add|knowledge_code" => { "uses" => 5, "pairs" => 4, "holders" => 3, "passive" => 1,
#                                            "types" => { "Step > Service" => 5 }, "examples" => [41, 57, 90] } } }
class RelationDiscoveryRun
  REPORT_TYPE = "relation_discovery_run"
  SOURCE = "compaction_run"
  MAX_EXAMPLES = 3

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
      end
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
        "skips" => {}, "verbs" => {} }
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
