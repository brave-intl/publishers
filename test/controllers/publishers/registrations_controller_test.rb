# typed: false
# frozen_string_literal: true

require "test_helper"
require "shared/mailer_test_helper"
require "webmock/minitest"

module Publishers
  class RegistrationsControllerTest < ActionDispatch::IntegrationTest
    include ActionMailer::TestHelper
    include Devise::Test::IntegrationHelpers
    include MockRewardsResponses

    before do
      ActionMailer::Base.deliveries.clear
      stub_rewards_parameters
    end

    describe "#expired_authentication_token" do
      let(:id) { publishers(:default).id }

      it "renders properly" do
        get(expired_authentication_token_publishers_path, params: {id: id})
        assert_response :success
      end

      it "redirects on bad user" do
        get(expired_authentication_token_publishers_path, params: {id: "blahblahblacksheep"})
        assert_redirected_to root_path + "?locale=en"
      end
    end

    describe "#resend_authentication_email" do
      let(:id) { publishers(:default).id }
      let(:subject) { post(resend_authentication_email_publishers_path, params: {id: id}) }

      describe "when the email is present" do
        it "sends the email" do
          assert_enqueued_emails(1) { subject }
        end
      end

      describe "when resends exceed the per-publisher limit" do
        it "stops emailing that publisher, from any client IP" do
          limit = Publishers::RegistrationsController::RESEND_PUBLISHER_LIMIT
          limit.times { |i| post(resend_authentication_email_publishers_path, params: {id: id}, headers: {"REMOTE_ADDR" => "203.0.113.#{i + 1}"}) }

          assert_no_enqueued_emails do
            post(resend_authentication_email_publishers_path, params: {id: id}, headers: {"REMOTE_ADDR" => "203.0.113.200"})
          end
          assert_equal "/", URI(response.location).path
          assert_equal I18n.t("shared.email_rate_limited"), flash[:alert]
        end
      end

      describe "when one client exceeds the per-IP limit" do
        it "stops resending for that client" do
          Publishers::RegistrationsController::RESEND_IP_LIMIT.times do
            post(resend_authentication_email_publishers_path, params: {id: SecureRandom.uuid}) rescue ActiveRecord::RecordNotFound
          end

          assert_no_enqueued_emails { subject }
          assert_equal I18n.t("shared.email_rate_limited"), flash[:alert]
        end
      end

      describe "when the user is not present" do
        let(:id) { nil }

        it "raises a not found error" do
          assert_raises(ActiveRecord::RecordNotFound) { subject }
        end
      end
    end
  end
end
