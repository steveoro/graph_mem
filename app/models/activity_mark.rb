# frozen_string_literal: true

# When the operator UI and the REST API were last used (Dream State R3-3b, the idle trigger of
# ScheduledRunCatchUpJob): one row per source, "ui" or "api", with its latest time. The stamp is
# written by ApplicationController's before_action, at most once a minute per process and source;
# polls don't stamp (answer 18 of docs/plans/done/relation-discovery-plan.md). MCP activity isn't stamped
# here: it is the latest tool_invocations row (one per tool call).
#
#   ActivityMark.stamp!("ui")        # => true (written), or false (this process stamped it < 1 min ago)
#   ActivityMark.latest_activity_at  # => the later of the latest stamp and the latest MCP tool call, or nil
class ActivityMark < ApplicationRecord
  SOURCES = %w[ui api].freeze
  # A process writes a source's stamp at most this often.
  EVERY = 1.minute

  validates :source, inclusion: { in: SOURCES }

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
    # @return [Time, nil] nil when nothing was ever recorded
    def latest_activity_at
      uncached { [ ToolInvocation.maximum(:created_at), maximum(:active_at) ].compact.max }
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
