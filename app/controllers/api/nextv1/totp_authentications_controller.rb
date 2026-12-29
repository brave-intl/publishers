# typed: ignore

class Api::Nextv1::TotpAuthenticationsController < Api::Nextv1::BaseController
  include PublishersHelper
  include PendingActions

  before_action :require_pending_action
  include TotpAttemptLimiting

  # POST /api/nextv1/totp_authentications
  # Verify TOTP code and execute pending step-up action
  def create
    pending_action = saved_pending_action
    publisher = pending_action.publisher
    totp_registration = publisher.totp_registration

    unless totp_registration
      render(json: {error: "totp_not_enabled"}, status: 400) && return
    end

    return totp_locked_out! if totp_locked_out?(publisher)

    verified_at_timestamp = totp_registration.totp.verify(
      params[:totp_password],
      drift_ahead: 60,
      drift_behind: 60,
      after: totp_registration.last_logged_in_at,
      at: Time.now - 30
    )

    if verified_at_timestamp
      reset_totp_failures!(publisher)
      totp_registration.update!(last_logged_in_at: Time.at(verified_at_timestamp))
      pending_action.execute! self
    elsif record_totp_failure!(publisher)
      totp_locked_out!
    else
      render(json: {error: "invalid_totp"}, status: 401)
    end
  end

  private

  # Drops the pending action so further guesses require starting again (still locked until the window ends).
  def totp_locked_out!
    session.delete(:pending_action)
    render(json: {error: "too_many_attempts"}, status: :too_many_requests)
  end

  def totp_rate_limited!
    render(json: {error: "rate_limited"}, status: :too_many_requests)
  end

  def require_pending_action
    unless session[:pending_action]
      render(json: {error: "no_pending_action"}, status: 400)
    end
  end
end
