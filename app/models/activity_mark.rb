# frozen_string_literal: true

# When the operator UI and the REST API were last used (Dream State R3-3b, the idle trigger of
# ScheduledRunCatchUpJob): one row per source, "ui" or "api", with its latest time. The stamp is
# written by ApplicationController's before_action, at most once a minute per process and source;
# polls don't stamp (answer 18 of docs/plans/done/relation-discovery-plan.md). MCP activity isn't stamped
# here: it is the latest tool_invocations row (one per tool call).
#
# The starter keeps two marks of its own here (Graphy #238): its last tick ("starter") and the last wake
# from sleep it detected ("wake"). They are never activity: latest_activity_at reads SOURCES only.
#
#   ActivityMark.stamp!("ui")                          # => true (written), or false (this process stamped it < 1 min ago)
#   ActivityMark.latest_activity_at                    # => the later of the latest stamp and the latest MCP tool call, or nil
#   ActivityMark.starter_mark!("starter", Time.current) # the starter's own marks (never moved back)
#   ActivityMark.starter_mark("wake")                  # => Time or nil
class ActivityMark < ApplicationRecord
  # Activity: the operator UI and the REST API.
  SOURCES = %w[ui api].freeze
  # The starter's own marks (ScheduledRunCatchUpJob): its last tick and the last wake it detected.
  STARTER_SOURCES = %w[starter wake].freeze
  # A process writes a source's stamp at most this often.
  EVERY = 1.minute

  validates :source, inclusion: { in: SOURCES + STARTER_SOURCES }

  # The last stamp this process wrote, per source (Puma's threads share it).
  @stamped_at = {}
  @stamp_lock = Mutex.new

  class << self
    # Writes the source's time, unless this process wrote it less than EVERY ago. A stamp never moves
    # a row's time back (two processes, or a clock step).
    #
    # @param source [String] "ui" or "api"
    # @param at [Time]
    # @return [Boolean] whether it was written
    # @raise [ArgumentError] for an unknown source
    def stamp!(source, at: Time.current)
      raise ArgumentError, "unknown activity source #{source.inspect}" unless SOURCES.include?(source)
      return false unless claim_stamp(source, at)

      upsert({ source: source, active_at: at }, on_duplicate: Arel.sql("active_at = GREATEST(active_at, VALUES(active_at))"))
      true
    end

    # The latest activity of any kind: a stamp, or an MCP tool call. Read past the query cache (the
    # starter runs in a job, where it is on).
    #
    # @return [Time, nil] nil when nothing was ever recorded (the starter's own marks never count)
    def latest_activity_at
      uncached { [ ToolInvocation.maximum(:created_at), where(source: SOURCES).maximum(:active_at) ].compact.max }
    end

    # Writes one of the starter's own marks (no throttle). Like a stamp, it never moves a mark's time back,
    # so ticks a backlog performs out of order keep the latest enqueue time.
    #
    # @param source [String] "starter" or "wake"
    # @param at [Time]
    # @return [void]
    # @raise [ArgumentError] for any other source
    def starter_mark!(source, at)
      raise ArgumentError, "unknown starter mark #{source.inspect}" unless STARTER_SOURCES.include?(source)

      upsert({ source: source, active_at: at }, on_duplicate: Arel.sql("active_at = GREATEST(active_at, VALUES(active_at))"))
    end

    # @param source [String] "starter" or "wake"
    # @return [Time, nil] the mark's time, read past the query cache; nil when never written
    def starter_mark(source)
      uncached { where(source: source).pick(:active_at) }
    end

    # Forgets this process's stamps (specs).
    def reset_stamps!
      @stamp_lock.synchronize { @stamped_at.clear }
    end

    private

    # @return [Boolean] true when this call may write the stamp (and records it as written)
    def claim_stamp(source, at)
      @stamp_lock.synchronize do
        last = @stamped_at[source]
        next false if last && at >= last && at < last + EVERY

        @stamped_at[source] = at
        true
      end
    end
  end
end
