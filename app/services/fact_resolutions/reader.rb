# frozen_string_literal: true

module FactResolutions
  # What `get_entities` and `search` add to each fact they return (Dream State R4-3a,
  # docs/plans/done/knowledge-consolidation-plan.md item 5): its `kind`, and its "fixed by" links, `fixed_by` on an issue
  # and `fixes` on a fix. A link whose other fact is no longer active is left out, and a field with nothing in it is
  # absent, so a fact with no kind and no link reads as before R4. The links take two queries, one per direction, and
  # the kinds one more, whatever the number of facts. It doesn't look at knowledge_consolidation_enabled: what was
  # written stays readable.
  #
  #   FactResolutions::Reader.call([ issue, fix ])
  #   # => { 1747 => { kind: "issue", fixed_by: [ { id: 2700, entity: "SynthBooking controller", created_at: "2026-01-28" } ] },
  #   #      2700 => { kind: "fix", fixes: [ 1747 ] } }
  module Reader
    # The most fixes an issue lists, the newest first.
    FIXED_BY_ROWS = 5

    module_function

    # @param facts [Array<MemoryObservation>] every fact one call returns
    # @param every_kind [Boolean] the call asked for `kinds`: also show the kind of a work log no pass has seen
    # @return [Hash{Integer => Hash}] by fact id, the fields that have a value; a fact with none is absent
    def call(facts, every_kind: false)
      return {} if facts.empty?

      ids = facts.map(&:id)
      fixed_by = fixed_by(ids)
      links = fix_side(ids)
      stated = links.filter_map { |fix_id, _issue_id, source, _status| fix_id if source != "pass" }.to_set
      kinds = KnowledgeConsolidation::Kinds.read(facts, fixes: stated, known_only: !every_kind)
      fixes = links.select { |*, status| status == MemoryObservation::ACTIVE_STATUS }.group_by(&:first).transform_values { |rows| rows.map(&:second) }
      ids.uniq.index_with { |id| { kind: kinds[id], fixed_by: fixed_by[id], fixes: fixes[id] }.compact }.reject { |_id, fields| fields.empty? }
    end

    # @return [Hash{Integer => Array<Hash>}] each issue's active fixes, the newest FIXED_BY_ROWS
    def fixed_by(ids)
      rows = FactResolution.joins(fix_observation: :memory_entity).merge(MemoryObservation.active).where(issue_observation_id: ids)
                           .order("memory_observations.created_at DESC, memory_observations.id DESC")
                           .pluck(:issue_observation_id, "memory_observations.id", "memory_entities.name", "memory_observations.created_at")
      rows.group_by(&:first).transform_values do |list|
        list.first(FIXED_BY_ROWS).map { |_issue_id, id, entity, created_at| { id: id, entity: entity, created_at: created_at.to_date.iso8601 } }
      end
    end

    # @return [Array<Array>] `[fix id, issue id, link source, issue status]` of every link the facts are the fix of,
    #   an inactive issue's included: a stated one still makes the fact a fix (KnowledgeConsolidation::Kinds)
    def fix_side(ids)
      FactResolution.joins(:issue_observation).where(fix_observation_id: ids).order(:issue_observation_id)
                    .pluck(:fix_observation_id, :issue_observation_id, "fact_resolutions.source", "memory_observations.status")
    end
    private_class_method :fixed_by, :fix_side
  end
end
