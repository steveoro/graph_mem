# frozen_string_literal: true

# Runs garbage-collection diagnostics and returns created report summaries.
class GarbageCollectionRunner
  def self.call(operation_progress: nil)
    new(operation_progress: operation_progress).call
  end

  def initialize(operation_progress: nil)
    @operation_progress = operation_progress || OperationProgress.start!(
      operation_type: "garbage_collection",
      total_count: progress_total,
      message: "Starting garbage collection"
    )
  end

  def call
    report_orphans
    cleanup_duplicates
    prune_audit_logs
    prune_tool_invocations
    prune_operation_progresses
    prune_entity_reads
    complete_progress

    {
      reports: latest_reports,
      audit_logs_pruned: @audit_logs_pruned,
      tool_invocations_pruned: @tool_invocations_pruned,
      operation_progresses_pruned: @operation_progresses_pruned,
      entity_reads_pruned: @entity_reads_pruned
    }
  rescue StandardError => e
    @operation_progress&.fail!(e)
    OperationProgressBroadcaster.call(@operation_progress) if @operation_progress
    raise
  end

  private

  def report_orphans
    orphan_ids = MemoryEntity
      .left_joins(:memory_observations)
      .where(memory_observations: { id: nil })
      .where.not(id: MemoryRelation.select(:from_entity_id))
      .where.not(id: MemoryRelation.select(:to_entity_id))
      .pluck(:id, :name, :entity_type)

    entities = orphan_ids.map { |id, name, type| { id: id, name: name, entity_type: type } }
    update_progress(entities.size, phase: "orphans", message: "Scanned orphan candidates")

    @orphans_report = MaintenanceReport.create!(
      report_type: "orphans",
      data: { count: entities.size, entities: entities.first(100) }
    )

    Rails.logger.info "[GC] Found #{entities.size} orphan entities"
  end

  def cleanup_duplicates
    groups = MemoryObservation.active
      .select(:memory_entity_id, :content, "MIN(id) AS keep_id", "COUNT(*) AS cnt")
      .group(:memory_entity_id, :content)
      .having("COUNT(*) > 1")

    deleted_count = 0
    affected_entity_ids = []
    duplicate_groups = []

    groups.each do |group|
      delete_ids = MemoryObservation.active
        .where(memory_entity_id: group.memory_entity_id, content: group.content)
        .where.not(id: group.keep_id)
        .order(:id)
        .pluck(:id)

      if delete_ids.empty?
        update_progress(1, phase: "duplicates", message: "Processed duplicate group")
        next
      end

      begin
        Current.deletion_reason = "duplicate"
        MemoryObservation.transaction do
          repoint_links(delete_ids, group.keep_id)
          MemoryObservation.where(id: delete_ids).destroy_all
        end
      ensure
        Current.deletion_reason = nil
      end
      deleted_count += delete_ids.size
      affected_entity_ids << group.memory_entity_id

      duplicate_groups << {
        entity_id: group.memory_entity_id,
        content_preview: group.content.truncate(100),
        count: group.cnt
      }
      update_progress(1, phase: "duplicates", message: "Processed duplicate group")
    end

    repair_counters_for(affected_entity_ids.uniq)

    @duplicates_report = MaintenanceReport.create!(
      report_type: "duplicates",
      data: {
        count: deleted_count,
        group_count: duplicate_groups.size,
        observations: duplicate_groups.first(100)
      }
    )

    Rails.logger.info "[GC] Deleted #{deleted_count} duplicate observations from #{duplicate_groups.size} groups"
  end

  # 1.86.0: rows that point at a duplicate about to be deleted point at the kept copy instead (same
  # entity, same text), so the deletion's `dependent: :nullify` / ON DELETE SET NULL never leaves a
  # superseded row without superseded_by. update_all, like the nullify it replaces: these link
  # columns aren't audited on deletion either. outdated_by names a source fact: it moves only when the
  # kept copy carries the source-fact tag, else it is cleared as the deletion would have (Graphy, #173).
  #
  # @param delete_ids [Array<Integer>] the duplicates about to be deleted
  # @param keep_id [Integer] the kept copy
  def repoint_links(delete_ids, keep_id)
    MemoryObservation.where(superseded_by_id: delete_ids).update_all(superseded_by_id: keep_id, updated_at: Time.current)
    outdated_by = MemoryObservation.fact_tagged.exists?(id: keep_id) ? keep_id : nil
    MemoryObservation.where(outdated_by_id: delete_ids).update_all(outdated_by_id: outdated_by, updated_at: Time.current)
  end

  def repair_counters_for(entity_ids)
    return if entity_ids.empty?

    MemoryEntity.where(id: entity_ids).find_each do |entity|
      entity.update_column(:memory_observations_count, entity.memory_observations.count)
    end
  end

  def prune_audit_logs
    @audit_logs_pruned = AuditLog.prune!
    update_progress([ @audit_logs_pruned.to_i, 1 ].max, phase: "audit_logs", message: "Pruned audit logs")
    Rails.logger.info "[GC] Pruned #{@audit_logs_pruned} audit logs older than #{AuditLog::MAX_AGE_DAYS} days"
  end

  def prune_tool_invocations
    retention_days = AppSettings.tool_invocation_retention_days.to_i
    @tool_invocations_pruned = ToolInvocation.prune!
    update_progress(
      [ @tool_invocations_pruned.to_i, 1 ].max,
      phase: "tool_invocations",
      message: "Pruned tool invocation telemetry"
    )
    Rails.logger.info(
      "[GC] Pruned #{@tool_invocations_pruned} tool invocations " \
      "(retention: #{retention_days.zero? ? 'disabled' : "#{retention_days} days"})"
    )
  end

  def prune_operation_progresses
    @operation_progresses_pruned = OperationProgress.prune!
    update_progress([ @operation_progresses_pruned, 1 ].max, phase: "operation_progresses", message: "Pruned progress rows")
    Rails.logger.info "[GC] Pruned #{@operation_progresses_pruned} progress rows"
  end

  def prune_entity_reads
    @entity_reads_pruned = EntityRead.prune!
    update_progress([ @entity_reads_pruned, 1 ].max, phase: "entity_reads", message: "Pruned read counts")
    Rails.logger.info "[GC] Pruned #{@entity_reads_pruned} read counts older than #{EntityRead::MAX_AGE_DAYS} days"
  end

  def progress_total
    orphan_total = MemoryEntity
      .left_joins(:memory_observations)
      .where(memory_observations: { id: nil })
      .where.not(id: MemoryRelation.select(:from_entity_id))
      .where.not(id: MemoryRelation.select(:to_entity_id))
      .count
    duplicate_total = MemoryObservation.active
      .select(:memory_entity_id, :content, "COUNT(*) AS cnt")
      .group(:memory_entity_id, :content)
      .having("COUNT(*) > 1")
      .to_a
      .size
    audit_total = AuditLog.where("created_at < ?", AuditLog::MAX_AGE_DAYS.days.ago).count
    telemetry_total = ToolInvocation.expired.count
    progress_rows_total = OperationProgress.expired.count
    reads_total = EntityRead.expired.count
    orphan_total + duplicate_total + [ audit_total, telemetry_total, progress_rows_total, reads_total ].sum { |total| [ total, 1 ].max }
  end

  def update_progress(by, phase:, message:)
    @operation_progress.update_progress!(
      current: @operation_progress.current_count.to_i + by.to_i,
      total: @operation_progress.total_count,
      phase: phase,
      message: message,
      counters: progress_counters
    )
    OperationProgressBroadcaster.call(@operation_progress)
  end

  def complete_progress
    @operation_progress.complete!(
      current: @operation_progress.total_count,
      message: "Garbage collection completed",
      counters: progress_counters
    )
    OperationProgressBroadcaster.call(@operation_progress)
  end

  def latest_reports
    [ @orphans_report, @duplicates_report ].map do |report|
      {
        id: report.id,
        report_type: report.report_type,
        count: report.data["count"] || report.data[:count] || 0,
        created_at: report.created_at
      }
    end
  end

  def progress_counters
    {
      audit_logs_pruned: @audit_logs_pruned.to_i,
      tool_invocations_pruned: @tool_invocations_pruned.to_i,
      operation_progresses_pruned: @operation_progresses_pruned.to_i,
      entity_reads_pruned: @entity_reads_pruned.to_i
    }
  end
end
