# typed: false

require "test_helper"

class TotpAuthenticationsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  # Attempt counters and rate-limit counts live in Rails.cache, which persists across tests.
  setup { Rails.cache.clear }
  teardown { Rails.cache.clear }

  def start_sign_in(publisher)
    publisher.update_attribute(:totp_registration, totp_registrations(:default))
    # Use the generated token directly: publisher.authentication_token is memoized and goes stale on repeat sign-ins.
    token = PublisherTokenGenerator.new(publisher: publisher).perform
    get publisher_url(publisher, token: token)
    assert_redirected_to controller: "/two_factor_authentications", action: "index"
  end

  def submit_code
    post totp_authentications_path, params: {totp_password: "123456"}
  end

  def failure_count(publisher)
    Rails.cache.read("totp_failed_attempts:#{publisher.id}", raw: true).to_i
  end

  test "TOTP Authentication creation when pending_2fa_current_publisher_id" do
    publisher = publishers(:completed)
    start_sign_in(publisher)

    ROTP::TOTP.any_instance.stubs(:verify).returns(Time.now.to_i)

    submit_code

    assert_redirected_to controller: "/publishers", action: "home"
  end

  test "TOTP Authentication creation error when pending_2fa_current_publisher_id" do
    publisher = publishers(:completed)
    start_sign_in(publisher)

    ROTP::TOTP.any_instance.stubs(:verify).returns(false)

    submit_code

    assert_redirected_to two_factor_authentications_path(request_totp: true), "error redirects to 2fa authentication forcing totp"
    assert_redirected_to controller: "/two_factor_authentications", action: "index", request_totp: true
  end

  test "locks the publisher out and drops the pending sign-in after too many incorrect codes" do
    publisher = publishers(:completed)
    start_sign_in(publisher)
    ROTP::TOTP.any_instance.stubs(:verify).returns(false)

    (TotpAttemptLimiting::MAX_FAILED_ATTEMPTS - 1).times do
      submit_code
      assert_redirected_to two_factor_authentications_path(request_totp: true)
    end

    submit_code

    assert_equal "/", URI(response.location).path
    assert_equal I18n.t("shared.totp_locked_out"), flash[:alert]

    # The pending sign-in is gone, so further guesses are turned away without checking a code.
    ROTP::TOTP.any_instance.expects(:verify).never
    submit_code
    assert_equal "/", URI(response.location).path
  end

  test "stays locked out after restarting sign-in, even with a correct code, until the window expires" do
    publisher = publishers(:completed)
    start_sign_in(publisher)
    ROTP::TOTP.any_instance.stubs(:verify).returns(false)
    TotpAttemptLimiting::MAX_FAILED_ATTEMPTS.times { submit_code }

    start_sign_in(publisher)
    ROTP::TOTP.any_instance.stubs(:verify).returns(Time.now.to_i)
    submit_code

    assert_equal "/", URI(response.location).path
    assert_equal I18n.t("shared.totp_locked_out"), flash[:alert]

    travel(TotpAttemptLimiting::LOCKOUT_PERIOD + 1.minute) do
      start_sign_in(publisher)
      submit_code

      assert_redirected_to controller: "/publishers", action: "home"
    end
  end

  test "a correct code resets the failure count" do
    publisher = publishers(:completed)
    start_sign_in(publisher)

    ROTP::TOTP.any_instance.stubs(:verify).returns(false)
    (TotpAttemptLimiting::MAX_FAILED_ATTEMPTS - 1).times { submit_code }
    assert_equal TotpAttemptLimiting::MAX_FAILED_ATTEMPTS - 1, failure_count(publisher)

    ROTP::TOTP.any_instance.stubs(:verify).returns(Time.now.to_i)
    submit_code

    assert_redirected_to controller: "/publishers", action: "home"
    assert_equal 0, failure_count(publisher)
  end

  test "rate limits TOTP attempts per client" do
    publisher = publishers(:completed)
    start_sign_in(publisher)
    ROTP::TOTP.any_instance.stubs(:verify).returns(false)
    # Isolate the per-IP limit from the per-publisher lockout.
    TotpAuthenticationsController.any_instance.stubs(:record_totp_failure!).returns(false)

    TotpAttemptLimiting::RATE_LIMIT.times do
      submit_code
      assert_equal I18n.t("shared.invalid_totp"), flash[:alert]
    end

    submit_code

    assert_redirected_to two_factor_authentications_path(request_totp: true)
    assert_equal I18n.t("shared.totp_rate_limited"), flash[:alert]
  end
end
