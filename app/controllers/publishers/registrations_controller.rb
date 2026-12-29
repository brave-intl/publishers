# typed: ignore

module Publishers
  class RegistrationsController < ApplicationController
    include PublishersHelper

    # Resending is unauthenticated and each call emails a fresh link (rotating the login token), so limit it per
    # client IP and per target publisher.
    RESEND_IP_LIMIT = 20
    RESEND_PUBLISHER_LIMIT = 5
    RESEND_LIMIT_PERIOD = 15.minutes

    before_action :require_unauthenticated_publisher
    rate_limit to: RESEND_IP_LIMIT, within: RESEND_LIMIT_PERIOD, only: :resend_authentication_email, name: "ip",
      with: -> { redirect_to(root_path, alert: t("shared.email_rate_limited")) }
    rate_limit to: RESEND_PUBLISHER_LIMIT, within: RESEND_LIMIT_PERIOD, only: :resend_authentication_email, name: "publisher",
      by: -> { params[:id].to_s }, with: -> { redirect_to(root_path, alert: t("shared.email_rate_limited")) }

    def expired_authentication_token
      @publisher = Publisher.where(id: params[:id]).first
      if @publisher.blank?
        flash[:notice] = "Problem processing your request, please try again."
        redirect_to root_path
      end
    end

    # Used by emailed_authentication_token.html.slim to send a new sign up or log in access email
    # to the publisher passed through the params
    def resend_authentication_email
      @publisher = Publisher.find(params[:id])

      if @publisher.email.blank?
        MailerServices::VerifyEmailEmailer.new(publisher: @publisher, locale: locale_from_header).perform
        @publisher_email = @publisher.pending_email
      else
        @publisher_email = @publisher.email
        MailerServices::PublisherLoginLinkEmailer.new(publisher: @publisher).perform
      end

      @publisher_email = filter_email(@publisher_email)

      flash.now[:notice] = t(".done")
      render(:emailed_authentication_token)
    end

    private

    def locale_from_header
      (request.env["HTTP_ACCEPT_LANGUAGE"].scan(/^[a-z]{2}/).first == "ja") ? :ja : :en
    rescue
      I18n.default_locale
    end

    def filter_email(email)
      # Only keep first and last characters
      range = 1...-1
      identifier, provider = email.split("@")
      identifier.tap { |x| x[range] = ("*" * x[range].length) }
      "#{identifier}@#{provider}"
    end

    # If an active session is present require users to explicitly sign out
    def require_unauthenticated_publisher
      return unless current_publisher

      redirect_to(publisher_next_step_path(current_publisher))
    end
  end
end
