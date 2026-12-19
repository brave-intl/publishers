# typed: false

require "test_helper"
require "test_helpers/csrf_getter"

class Api::Nextv1::TotpAuthenticationsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include CsrfGetter

  let(:publisher) { publishers(:completed) }
  def json_headers
    {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => (@csrf_token ||= get_csrf_token)}
  end

  # Attempt counters and rate-limit counts live in Rails.cache, which persists across tests.
  setup { Rails.cache.clear }
  teardown { Rails.cache.clear }

  # Starts a step-up (account removal) that stores a pending action requiring TOTP. Tests never submit a
  # valid code, so the removal is never executed.
  before do
    publisher.update_attribute(:totp_registration, totp_registrations(:default))
    sign_in publisher
    delete "/api/nextv1/publishers", headers: json_headers
    assert_equal "2fa_required", response.parsed_body["error"]
    ROTP::TOTP.any_instance.stubs(:verify).returns(false)
  end

  def submit_code
    post "/api/nextv1/totp_authentications", params: {totp_password: "123456"}, headers: json_headers
  end

  test "locks out and drops the pending action after too many incorrect codes" do
    (TotpAttemptLimiting::MAX_FAILED_ATTEMPTS - 1).times do
      submit_code
      assert_response :unauthorized
      assert_equal "invalid_totp", response.parsed_body["error"]
    end

    submit_code
    assert_response :too_many_requests
    assert_equal "too_many_attempts", response.parsed_body["error"]

    submit_code
    assert_response :bad_request
    assert_equal "no_pending_action", response.parsed_body["error"]
  end

  test "refuses a correct code while locked out" do
    TotpAttemptLimiting::MAX_FAILED_ATTEMPTS.times { submit_code }

    delete "/api/nextv1/publishers", headers: json_headers
    ROTP::TOTP.any_instance.expects(:verify).never
    submit_code

    assert_response :too_many_requests
    assert_equal "too_many_attempts", response.parsed_body["error"]
  end

  test "rate limits attempts per client" do
    # Isolate the per-IP limit from the per-publisher lockout.
    Api::Nextv1::TotpAuthenticationsController.any_instance.stubs(:record_totp_failure!).returns(false)

    TotpAttemptLimiting::RATE_LIMIT.times do
      submit_code
      assert_response :unauthorized
    end

    submit_code
    assert_response :too_many_requests
    assert_equal "rate_limited", response.parsed_body["error"]
  end
end
