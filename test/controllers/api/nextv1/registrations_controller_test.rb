# typed: false
# frozen_string_literal: true

require "test_helper"
require "shared/mailer_test_helper"
require "webmock/minitest"
require "test_helpers/csrf_getter"

class Api::Nextv1::RegistrationsControllerTest < ActionDispatch::IntegrationTest
  include ActionMailer::TestHelper
  include Devise::Test::IntegrationHelpers
  include CsrfGetter
  include MockRewardsResponses

  before do
    ActionMailer::Base.deliveries.clear
    stub_rewards_parameters
    @csrf_token = get_csrf_token
  end

  describe "#create" do
    let(:create_email) { "alice@verified.org" }
    let(:subject) {
      post(api_nextv1_registrations_path,
        params: {email: create_email, terms_of_service: true},
        headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
    }

    describe "when the email already exists" do
      it "sends an email" do
        assert_enqueued_emails(1) { subject }
      end
    end

    describe "when the email is not present" do
      let(:create_email) { nil }

      before do
        subject
      end

      it "tells the user there was an error" do
        assert_equal(400, response.status)
      end
    end

    describe "when the email is new" do
      let(:create_email) { "brand_new@example.com" }

      it "sends a verification email" do
        # Internal and verify link
        perform_enqueued_jobs { subject }
        email = ActionMailer::Base.deliveries.find { |m| m.to.first == create_email }
        assert email.subject, I18n.t("publisher_mailer.verify_email.subject")
      end
    end
  end

  describe "#update" do
    let(:update_email) { "ALiCE@Verified.org" }
    let(:subject) { patch(api_nextv1_registrations_path, params: {email: update_email}, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token}) }

    describe "when the email is not case sensitive" do
      it "allows the user to still log in" do
        assert_enqueued_emails(1) { subject }
      end
    end
  end

  describe "rate limiting" do
    let(:victim) { publishers(:verified) }

    def request_login_link(email, ip: "203.0.113.10")
      patch(api_nextv1_registrations_path, params: {email: email},
        headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token, "REMOTE_ADDR" => ip})
    end

    def request_sign_up(email, ip: "203.0.113.10")
      post(api_nextv1_registrations_path, params: {email: email, terms_of_service: true},
        headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token, "REMOTE_ADDR" => ip})
    end

    def current_token
      UserAuthenticationToken.find_by(user_id: victim.id)&.authentication_token
    end

    it "stops emailing an address after the per-email limit, without rotating its login token" do
      limit = Api::Nextv1::RegistrationsController::ADDRESS_EMAIL_LIMIT
      assert_enqueued_emails(limit) do
        limit.times do
          request_login_link(victim.email)
          assert_response :ok
        end
      end
      token = current_token

      assert_no_enqueued_emails { request_login_link(victim.email) }

      assert_response :too_many_requests
      assert_equal I18n.t("shared.email_rate_limited"), response.parsed_body["errors"]
      assert_equal token, current_token, "a blocked request must not invalidate the victim's latest link"
    end

    it "applies the per-email limit across client IPs, sign-up and log-in, and email casing" do
      variants = [
        ->(ip) { request_login_link(victim.email, ip: ip) },
        ->(ip) { request_sign_up(victim.email.upcase, ip: ip) },
        ->(ip) { request_login_link(" #{victim.email} ", ip: ip) }
      ]
      Api::Nextv1::RegistrationsController::ADDRESS_EMAIL_LIMIT.times do |i|
        variants[i % variants.size].call("203.0.113.#{i + 1}")
        assert_response :ok
      end

      assert_no_enqueued_emails { request_sign_up(victim.email, ip: "203.0.113.200") }
      assert_response :too_many_requests
    end

    it "limits a single client IP across many email addresses" do
      Api::Nextv1::RegistrationsController::IP_EMAIL_LIMIT.times do |i|
        request_login_link("nobody#{i}@example.com")
        assert_response :ok
      end

      request_login_link("one-more@example.com")
      assert_response :too_many_requests

      request_login_link("one-more@example.com", ip: "203.0.113.99")
      assert_response :ok
    end
  end
end
