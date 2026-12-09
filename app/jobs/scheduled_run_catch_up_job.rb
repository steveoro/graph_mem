# frozen_string_literal: true

# The scheduled run's starter: the idle trigger (Dream State R3-3b, item 8 of
# docs/plans/done/relation-discovery-plan.md; the boot catch-up of 1.86.0 before). Every 5 minutes
# (config/recurring.yml, production) it starts "Run all scheduled jobs now" (ScheduledRunJob, trigger
# "idle") when nothing has used graph_mem for a while, stops that run when someone comes back, and
# resumes it at its step after the next idle period. No run starts at a fixed time any more.
#
# Every tick first records itself (ActivityMark "starter") at the time Solid Queue's scheduler enqueued
# it, which stays on time while busy workers hold the tick back, and stops while the host sleeps. A tick
# enqueued more than WAKE_AFTER after the previous one means the host slept (a suspended host keeps its
# Solid Queue processes, so their start times stay from before the sleep) or was off: it records a wake
# (ActivityMark "wake"), which counts as a boot (Graphy #238). The wake is never activity: it only moves
# the boot grace and the start of the idle period, as a supervisor's start does.
#
# It does nothing more (a debug line says why) unless the setting scheduled_run_catch_up_enabled is on
# (System › Settings, default on). A run that is going yields at once (below), boot grace or not; for
# anything else the machine must have been awake at least BOOT_GRACE: since the oldest live Solid Queue
# supervisor started, or since the last wake, whichever is later. Then, by the state of the latest run:
#
# - **None, or finished:** a new run starts when the machine is idle (see #idle_blocker) and
#   - no scheduled run started since the latest activity (one run per idle period), and
#   - none started within scheduled_run_min_gap_hours (6), counted from a run's first start; only the
#     scheduled run's starts count (answer 24), so an operator's compaction run never blocks one.
# - **Running, with a job behind it:** a run the starter started or resumed (details["yields"]) is
#   asked to stop between steps when activity arrived since it last started
#   (`ScheduledRunJob.stop!(for_activity: true)`; the compaction step pauses through its own pause).
#   Any other run is left alone.
# - **Paused:** a run paused for activity (details["paused_for"]) is resumed at its step once the
#   machine is idle again; a resume isn't a new start, so neither the gap nor the one-run-per-period
#   rule applies. A run the operator paused stays paused and blocks new starts until the operator
#   resumes or cancels it.
# - **Cut off** (a power cut or a shutdown: the row is running and no Solid Queue job is left): a run
#   that yields is paused for activity, so it resumes the way it started, after the next idle period;
#   any other run is resumed at once at its step, as before. A run cut off while stopping only
#   finishes its stop (paused), keeping why it stopped.
#
# **Idle** means no activity for scheduled_run_idle_minutes (60), counted from the latest activity, the
# supervisor's start or the last wake, whichever is latest, so a machine just booted or woken isn't
# idle. Activity is an MCP tool call (the latest tool_invocations row) or an operator-UI or REST request
# (ActivityMark); polls aren't. **The 24-hour fallback** (answer 17): while no scheduled run has finished for FALLBACK_AFTER,
# FALLBACK_IDLE is enough, for a start or a resume.
#
#   ScheduledRunCatchUpJob.perform_now # => the new or resumed OperationProgress, or nil
class ScheduledRunCatchUpJob < ApplicationJob
  queue_as :default

  # How long the machine must have been up (the oldest live supervisor's start, or the last wake) before
  # anything is resumed or started.
  BOOT_GRACE = 20.minutes
  # A gap this long between two ticks' enqueue times is a wake (the ticks are enqueued every 5 minutes):
  # three ticks missed, and above SolidQueue.process_alive_threshold (5 minutes by default), after which
  # Solid Queue itself counts a silent process as gone. A tick that busy workers perform late isn't one:
  # the gap is measured when the scheduler enqueued it.
  WAKE_AFTER = 15.minutes
  # The 24-hour fallback (answer 17): while no scheduled run has finished for this long, the idle
  # period needed is FALLBACK_IDLE (or the idle setting, when shorter).
  FALLBACK_AFTER = 24.hours
  FALLBACK_IDLE = 15.minutes
  LOG_TAG = "[ScheduledRunCatchUp]"

  # Starts, yields, resumes or leaves the scheduled run, by its state (see the class comment).
  #
  # @return [OperationProgress, nil] the new or resumed run; nil when nothing started or resumed
  #   (a stop requested for activity included)
  def perform
    note_tick
    return log_skip("setting off") unless AppSettings.scheduled_run_catch_up_enabled?

    row = ScheduledRunJob.current
    state = ScheduledRunJob.state(row)
    # A going run yields on the first tick after activity, even within a boot or wake's grace (Graphy #238).
    return yield_to_activity(row) if state == :running && ScheduledRunJob.live_job?(row)

    reason = boot_blocker
    return log_skip(reason) if reason

    case state
    when :idle then start_when_idle
    when :paused then resume_when_idle(row)
    when :stopping then ScheduledRunJob.live_job?(row) ? log_skip("a scheduled run is stopping") : finish_stop(row)
    else interrupted(row)
    end
  end

  private

  # The boot grace, for a start, a resume and a cut-off run (never for a yield).
  #
  # @return [String, nil] why nothing is started or resumed now, nil when the run's state decides
  def boot_blocker
    return "no live supervisor" if booted_at.nil?
    return "awake #{minutes_since(awake_since)} min (< #{BOOT_GRACE.in_minutes.to_i})" if awake_since > BOOT_GRACE.ago

    nil
  end

  # Records this tick at its enqueue time (#tick_at), and a wake when the previous tick was enqueued more
  # than WAKE_AFTER before it (the first tick ever records no wake).
  def note_tick
    at = tick_at
    previous = ActivityMark.starter_mark("starter")
    ActivityMark.starter_mark!("starter", at)
    return unless previous && at - previous > WAKE_AFTER

    ActivityMark.starter_mark!("wake", at)
    @woke_at = at
    Rails.logger.info("#{LOG_TAG} no tick enqueued for #{((at - previous) / 60).floor} min " \
                      "(> #{WAKE_AFTER.in_minutes.to_i}): a wake, counted as a boot")
  end

  # When Solid Queue's scheduler enqueued this tick (ActiveJob's enqueued_at: a Time once deserialized, an
  # ISO 8601 string in older job data); now for a tick performed directly (perform_now) or an unreadable one.
  #
  # @return [ActiveSupport::TimeWithZone]
  def tick_at
    at = enqueued_at.is_a?(String) ? Time.zone.parse(enqueued_at) : enqueued_at
    at&.in_time_zone || Time.current
  rescue ArgumentError
    Time.current
  end

  def start_when_idle
    reason = idle_blocker || start_blocker
    return log_skip(reason) if reason

    row = ScheduledRunJob.start!(trigger: ScheduledRunJob::TRIGGER_IDLE)
    Rails.logger.info("#{LOG_TAG} started scheduled run #{row.operation_id}: #{idle_reason}, last start #{ago(last_start_at)}") if row
    row
  end

  def resume_when_idle(row)
    return log_skip("a scheduled run is paused (not for activity: the operator resumes it)") unless paused_for_activity?(row)

    reason = idle_blocker
    return log_skip("a scheduled run is paused for activity: #{reason}") if reason
    return nil unless ScheduledRunJob.resume!(row, yields: true)

    Rails.logger.info("#{LOG_TAG} resumed run #{row.operation_id} at step #{step_number(row)} of #{row.total_count}: #{idle_reason}")
    row
  end

  # Asks a yielding run to stop between steps when activity arrived since it last started.
  def yield_to_activity(row)
    return log_skip("a scheduled run is running") unless row.details.to_h["yields"]

    since = running_since(row)
    return log_skip("a scheduled run is running, no activity since #{since.iso8601}") unless activity_at && activity_at > since
    return nil unless ScheduledRunJob.stop!(row, live: true, for_activity: true) == :requested

    Rails.logger.info("#{LOG_TAG} asked run #{row.operation_id} to stop for activity at #{activity_at.iso8601} " \
                      "(running since #{since.iso8601}); it resumes after the next idle period")
    nil
  end

  # A running run with no job left: one that yields is paused for activity (resumed when idle, maybe
  # now), any other resumed at once at its stored step.
  def interrupted(row)
    if row.details.to_h["yields"]
      return nil unless ScheduledRunJob.stop!(row, live: false, for_activity: true) == :paused

      Rails.logger.info("#{LOG_TAG} paused interrupted run #{row.operation_id} for activity; it resumes after the next idle period")
      return resume_when_idle(row.reload)
    end
    return nil unless ScheduledRunJob.stop!(row, live: false) == :paused && ScheduledRunJob.resume!(row)

    Rails.logger.info("#{LOG_TAG} resumed an interrupted run at step #{step_number(row.reload)} of #{row.total_count} " \
                      "(#{row.operation_id}): supervisor up #{minutes_since(booted_at)} min, no job was running it")
    row
  end

  # Finishes the stop of an orphaned stopping run (stop! with no live job pauses it) and leaves it
  # paused; why it was stopping (the operator, or activity) stays in its details.
  def finish_stop(row)
    for_activity = paused_for_activity?(row)
    return nil unless ScheduledRunJob.stop!(row, live: false, for_activity: for_activity) == :paused

    Rails.logger.info("#{LOG_TAG} paused a run that was stopping when its job was lost (#{row.operation_id}); " \
                      "#{for_activity ? 'it resumes after the next idle period' : 'not resumed'}")
    nil
  end

  # @return [String, nil] why the machine isn't idle yet
  def idle_blocker
    return nil if idle_since <= needed_idle.ago

    "idle #{minutes_since(idle_since)} min (< #{needed_idle.in_minutes.to_i}#{' (fallback)' if fallback?}) since #{idle_since.iso8601}"
  end

  # @return [String, nil] why a new run can't start: one per idle period, and the minimum gap
  def start_blocker
    return nil if last_start_at.nil?
    return "a scheduled run started at #{last_start_at.iso8601}, after the latest activity" if activity_at.nil? || last_start_at >= activity_at

    gap = AppSettings.scheduled_run_number(:scheduled_run_min_gap_hours).hours
    "the last scheduled run started #{minutes_since(last_start_at)} min ago (< #{gap.in_hours.to_i} h)" if last_start_at > gap.ago
  end

  # The idle period a start or a resume needs: the setting, or FALLBACK_IDLE while no run has finished
  # for FALLBACK_AFTER.
  #
  # @return [ActiveSupport::Duration]
  def needed_idle
    @needed_idle ||= begin
      idle = AppSettings.scheduled_run_number(:scheduled_run_idle_minutes).minutes
      fallback? ? [ idle, FALLBACK_IDLE ].min : idle
    end
  end

  # @return [Boolean] true while no scheduled run has finished (completed) for FALLBACK_AFTER
  def fallback?
    return @fallback if defined?(@fallback)

    last_finish = OperationProgress.where(operation_type: ScheduledRunJob::OPERATION_TYPE, status: "completed").maximum(:finished_at)
    @fallback = last_finish.nil? || last_finish < FALLBACK_AFTER.ago
  end

  # @return [Time] when the idle period began: the latest activity, the supervisor's start or the last
  #   wake, whichever is latest. The wake is not activity: it never counts as a new idle period's activity.
  def idle_since = [ activity_at, awake_since ].compact.max

  # @return [Time] since when the machine has been up: the supervisor's start or the last wake
  def awake_since = [ booted_at, woke_at ].compact.max

  # @return [Time, nil] the last wake the starter detected (see #note_tick)
  def woke_at
    return @woke_at if defined?(@woke_at)

    @woke_at = ActivityMark.starter_mark("wake")
  end

  def idle_reason
    "idle #{minutes_since(idle_since)} min (>= #{needed_idle.in_minutes.to_i}#{', 24-hour fallback' if fallback?}), " \
      "latest activity #{ago(activity_at)}, supervisor up #{minutes_since(booted_at)} min, last wake #{ago(woke_at)}"
  end

  # @return [Time, nil] the latest MCP tool call, operator-UI or REST request
  def activity_at
    return @activity_at if defined?(@activity_at)

    @activity_at = ActivityMark.latest_activity_at
  end

  # @return [Time] when the run last started or was resumed
  def running_since(row)
    resumed = row.details.to_h["resumed_at"]
    (resumed && Time.zone.parse(resumed)) || row.started_at
  end

  def paused_for_activity?(row) = row.details.to_h["paused_for"] == ScheduledRunJob::PAUSED_FOR_ACTIVITY

  def step_number(row) = row.details.to_h["index"].to_i + 1

  # The oldest live supervisor's start. A supervisor is "live" while it still beats
  # (SolidQueue.process_alive_threshold); one left by a power cut is ignored until pruned. The
  # kind is "Supervisor(fork)" or "Supervisor(async)". SolidQueue::Process lives in the queue
  # database (config.solid_queue.connects_to) and is read like the SolidQueue::Job lookups of
  # ScheduledRunJob.
  #
  # @return [Time, nil]
  def booted_at
    return @booted_at if defined?(@booted_at)

    @booted_at = SolidQueue::Process.where("kind LIKE ?", "Supervisor%")
                                    .where(last_heartbeat_at: SolidQueue.process_alive_threshold.ago..).minimum(:created_at)
  end

  # @return [Time, nil] when the latest scheduled run first started, whatever its outcome (a resume
  #   keeps a run's started_at)
  def last_start_at
    return @last_start_at if defined?(@last_start_at)

    @last_start_at = OperationProgress.where(operation_type: ScheduledRunJob::OPERATION_TYPE).maximum(:started_at)
  end

  def log_skip(reason)
    Rails.logger.debug { "#{LOG_TAG} skipped: #{reason}" }
    nil
  end

  def minutes_since(time) = ((Time.current - time) / 60).floor

  def ago(time) = time ? "#{minutes_since(time)} min ago" : "never"
end
