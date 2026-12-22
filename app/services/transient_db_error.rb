# frozen_string_literal: true

# Classifies the MariaDB errors that mean "another writer got there first" rather than a bug.
#
#   TransientDbError.retryable?(error) # a fresh transaction can succeed (deadlock, ER_CHECKREAD)
#   TransientDbError.busy?(error)      # answer "busy, retry shortly" (adds lock-wait timeouts)
#   TransientDbError.with_fresh_transaction { ActiveRecord::Base.transaction { write! } }
module TransientDbError
  ATTEMPTS = 3
  RETRY_DELAY = 0.05
  # MariaDB ER_CHECKREAD: a locking read found a row changed since the transaction's read view
  # (snapshot isolation). The same statement fails again in the same transaction.
  CHECKREAD_ERRNO = 1020

  module_function

  # @param error [Exception]
  # @return [Boolean]
  def checkread?(error)
    cause = error.cause
    cause.respond_to?(:error_number) && cause.error_number == CHECKREAD_ERRNO
  end

  # @param error [Exception]
  # @return [Boolean] true when retrying in a new transaction can succeed
  def retryable?(error)
    error.is_a?(ActiveRecord::Deadlocked) || checkread?(error)
  end

  # Runs the block, and again when another writer got there first, since a new transaction sees what
  # that one committed. The block opens the transaction itself and starts from nothing each time.
  #
  # @param attempts [Integer]
  # @return [Object] the block's value
  # @raise [ActiveRecord::StatementInvalid] the last error, after `attempts` or inside a caller's
  #   transaction (which the error ended)
  def with_fresh_transaction(attempts: ATTEMPTS)
    tries = 0
    begin
      tries += 1
      yield
    rescue ActiveRecord::StatementInvalid => e
      raise unless retryable?(e) && tries < attempts && !ActiveRecord::Base.current_transaction.open?

      sleep(RETRY_DELAY * tries)
      retry
    end
  end

  # @param error [Exception]
  # @return [Boolean] true when the caller should be told to retry shortly
  def busy?(error)
    retryable?(error) || error.is_a?(ActiveRecord::LockWaitTimeout)
  end
end
