# typed: ignore

# Limits TOTP guessing during sign-in. The verify window (now-30s ±60s) accepts about five codes, so without
# limits a code falls to roughly 2e5 guesses. Two layers, both stored in Rails.cache (Redis in production):
# - a per-IP Rails rate_limit on create, and
# - a per-publisher failure counter: after MAX_FAILED_ATTEMPTS wrong codes within LOCKOUT_PERIOD the publisher
#   is locked out of TOTP until the window expires, and the pending sign-in (pending_action) is dropped.
# The counter is keyed by publisher, so restarting sign-in or changing IP does not reset it; a correct code does.
module TotpAttemptLimiting
  extend ActiveSupport::Concern

  MAX_FAILED_ATTEMPTS = 5
  LOCKOUT_PERIOD = 15.minutes
  RATE_LIMIT = 10
  RATE_LIMIT_PERIOD = 1.minute

  included do
    rate_limit to: RATE_LIMIT, within: RATE_LIMIT_PERIOD, only: :create, with: -> { totp_rate_limited! }
  end

  private

  def totp_locked_out?(publisher)
    Rails.cache.read(totp_failures_key(publisher), raw: true).to_i >= MAX_FAILED_ATTEMPTS
  end

  # Returns true when this failure reaches the lockout threshold.
  def record_totp_failure!(publisher)
    # The expiry is set when the counter is created, so the window runs from the first failure.
    Rails.cache.increment(totp_failures_key(publisher), 1, expires_in: LOCKOUT_PERIOD).to_i >= MAX_FAILED_ATTEMPTS
  end

  def reset_totp_failures!(publisher)
    Rails.cache.delete(totp_failures_key(publisher))
  end

  def totp_failures_key(publisher)
    "totp_failed_attempts:#{publisher.id}"
  end
end
