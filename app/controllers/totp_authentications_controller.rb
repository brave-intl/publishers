# typed: ignore

class TotpAuthenticationsController < ApplicationController
  include PubTwoFactorAuth
  include Logout
  include TwoFactorRegistration
  include PendingActions
  include TotpAttemptLimiting

  def create
    pending_action = saved_pending_action
    publisher = pending_action.publisher
    totp_registration = publisher.totp_registration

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
      flash[:alert] = t("shared.invalid_totp")
      redirect_to two_factor_authentications_path(request_totp: true)
    end
  end

  private

  # Drops the pending sign-in so further guesses require starting sign-in again (still locked until the window ends).
  def totp_locked_out!
    session.delete(:pending_action)
    flash[:alert] = t("shared.totp_locked_out")
    redirect_to root_path
  end

  def totp_rate_limited!
    flash[:alert] = t("shared.totp_rate_limited")
    redirect_to two_factor_authentications_path(request_totp: true)
  end
end
