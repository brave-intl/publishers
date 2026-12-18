# typed: false

require "test_helper"
require "shared/mailer_test_helper"
require "webmock/minitest"
require "test_helpers/csrf_getter"

class PublishersControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActionMailer::TestHelper
  include MailerTestHelper
  include PublishersHelper
  include MockUpholdResponses
  include MockRewardsResponses
  include CsrfGetter

  before do
    stub_uphold_cards!
    stub_rewards_parameters
    @csrf_token = get_csrf_token
  end

  SIGNUP_PARAMS = {
    email: "alice@example.com",
    terms_of_service: true
  }.freeze

  COMPLETE_SIGNUP_PARAMS = {
    publisher: {
      name: "Alice the Pyramid",
      visible: true
    }
  }.freeze

  describe "whatever the publishers/:id/ensure_email route does" do
    let(:token) { nil }

    describe "when !token" do
      it "should redirect" do
        publisher = publishers(:completed)
        sign_in publisher
        get "/publishers/#{publisher.id}/ensure_email", params: {token: token}

        assert_response 302
      end
    end

    describe "when token" do
      let(:token) { "token" }

      it "should redirect" do
        PublisherTokenAuthenticator.any_instance.stubs(:perform).returns(true)
        publisher = publishers(:completed)
        sign_in publisher

        get "/publishers/#{publisher.id}/ensure_email", params: {token: token}

        assert_response 200
      end
    end

    describe "when stepup throws" do
      let(:token) { "token" }

      it "should redirect" do
        PublisherTokenAuthenticator.any_instance.stubs(:perform).returns(true)
        ::PublishersController::SignIn.expects(:new).raises(SecurityError)

        publisher = publishers(:completed)
        sign_in publisher

        get "/publishers/#{publisher.id}", params: {token: token}

        assert_response 302
        assert_equal "Invalid attempt, please try again.", flash[:notice]
      end
    end
  end

  test "publisher can access a publisher's dashboard" do
    publisher = publishers(:completed)
    sign_in publisher

    get home_publishers_path
    assert_response :success
  end

  test "admin cannot access a publisher's dashboard" do
    admin = publishers(:admin)
    sign_in admin

    get home_publishers_path
    assert_response 302
  end

  test "suspended publisher visits the page for suspended users" do
    publisher = publishers(:completed)
    sign_in publisher

    # Start off as an active user
    publisher.status_updates.create(status: PublisherStatusUpdate::ACTIVE)

    get home_publishers_path
    assert_response 200

    # Get suspended
    publisher.status_updates.create(status: PublisherStatusUpdate::SUSPENDED)

    get home_publishers_path
    assert_redirected_to controller: "/publishers", action: "suspended_error"

    # Go back to active
    publisher.status_updates.create(status: PublisherStatusUpdate::ACTIVE)

    get home_publishers_path
    assert_response 200
  end

  test "can create a Publisher registration, pending email verification" do
    assert_difference("Publisher.count") do
      # Confirm email + Admin notification
      assert_enqueued_emails(2) do
        post(api_nextv1_registrations_path, params: SIGNUP_PARAMS, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
      end
    end
    assert_response 200

    publisher = Publisher.order(created_at: :asc).last
    get(publisher_path(publisher))
    assert_redirected_to(root_path)
  end

  test "can sign up with an existing email, which will send a login email" do
    assert_no_difference("Publisher.count") do
      # Login email should be generated
      assert_enqueued_emails(1) do
        get "/log-in"
        post(api_nextv1_registrations_path, params: {email: "alice@verified.org"}, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
      end
    end
    assert_response :success
  end

  test "sends an email with an access link" do
    url = nil
    perform_enqueued_jobs do
      get "/log-in"
      post(api_nextv1_registrations_path, params: SIGNUP_PARAMS, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
      publisher = Publisher.order(created_at: :asc).last
      email = ActionMailer::Base.deliveries.find do |message|
        message.to.first == SIGNUP_PARAMS[:email]
      end
      assert_not_nil(email)
      url = publisher_url(publisher, token: publisher.reload.authentication_token).gsub("locale=en&", "")
      assert_email_body_matches(matcher: url, email: email)
    end

    get url
    assert_redirected_to controller: "/publishers", action: "email_verified"
  end

  test "re-used access link is rejected and send publisher to the expired auth token page" do
    publisher = publishers(:completed)
    PublisherTokenGenerator.new(publisher: publisher).perform
    url = publisher_url(publisher, token: publisher.authentication_token)

    get url
    assert_redirected_to controller: "/publishers", action: "home"

    sign_out(publisher)

    get url
    assert_redirected_to expired_authentication_token_publishers_path(id: publisher.id), "re-used URL is rejected, publisher not logged in"
  end

  test "expired login link takes unverified publishers to renew their login link" do
    perform_enqueued_jobs do
      get "/log-in"
      post(api_nextv1_registrations_path, params: SIGNUP_PARAMS, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
    end
    publisher = Publisher.order(created_at: :asc).last

    # expire token and attempt to cliam
    publisher.user_authentication_token.authentication_token_expires_at = Time.now
    publisher.user_authentication_token.save
    url = publisher_url(publisher, token: publisher.authentication_token)
    get(url)

    # verify that publisher attempt to claim expired token returns expired token page
    assert_redirected_to expired_authentication_token_publishers_path(id: publisher.id)
  end

  test "expired login link takes verified publishers to expired auth token page" do
    publisher = publishers(:verified)

    request_login_email(publisher: publisher)
    url = publisher_url(publisher, token: publisher.reload.authentication_token)

    # expire the token and attempt to claim
    publisher.user_authentication_token.authentication_token_expires_at = Time.now
    publisher.user_authentication_token.save
    get(url)

    # verify that verified publishers are taken to expired token page
    assert_redirected_to expired_authentication_token_publishers_path(id: publisher.id)
    follow_redirect!

    # verify publisher is not redirected to homepage
    assert_response :success
  end

  test "login link of pre-bitflyer enabled japanese users takes them to home" do
    publisher = publishers(:completed)
    headers = {"Accept-Language" => "ja_JP"}
    request_login_email(publisher: publisher)
    url = publisher_url(publisher, token: publisher.reload.authentication_token)

    get(url, headers: headers)

    # verify that verified publishers are taken to expired token page
    assert_redirected_to home_publishers_path + "?locale=ja"
    follow_redirect!

    # verify publisher is not redirected to homepage
    assert_response :success
  end

  test "login link of new japanese users which should use locale=ja" do
    publisher = publishers(:completed)
    publisher.save

    headers = {"Accept-Language" => "ja_JP"}
    request_login_email(publisher: publisher)
    url = publisher_url(publisher, token: publisher.reload.authentication_token)

    get(url, headers: headers)
    # verify that verified publishers are taken to expired token page
    assert_redirected_to home_publishers_path + "?locale=ja"
    follow_redirect!

    # verify publisher is not redirected to homepage
    assert_response :success
  end

  test "an unauthenticated html request redirects to home" do
    get home_publishers_path
    assert_response 302
  end

  test "an unauthenticated json request returns a 401" do
    get home_publishers_path, headers: {"HTTP_ACCEPT" => "application/json"}
    assert_response 401
  end

  def request_login_email(publisher:)
    perform_enqueued_jobs do
      params = publisher.attributes.slice(*%w[brave_publisher_id email])
      put(api_nextv1_registrations_path, params: params, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
    end
  end

  # The login link (with its query string) from an email sent to the publisher.
  def login_link_in(email, publisher)
    html = (email.html_part || email).body.decoded
    href = html[%r{https?://[^"'\s<>]*/publishers/#{publisher.id}\?[^"'\s<>]+}]
    assert href, "expected a login link for #{publisher.id} in the email"
    CGI.unescapeHTML(href)
  end

  def request_login_email_uppercase_email(publisher:)
    perform_enqueued_jobs do
      params = {email: publisher.email.upcase}
      put(api_nextv1_registrations_path, params: params, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
    end
  end

  test "relogin sends a login link email" do
    publisher = publishers(:default)
    request_login_email(publisher: publisher)
    email = ActionMailer::Base.deliveries.find do |message|
      message.to.first == publisher.email
    end
    assert_not_nil(email)
    url = publisher_url(publisher, token: publisher.reload.authentication_token).gsub("locale=en&", "")
    assert_email_body_matches(matcher: url, email: email)
  end

  test "relogin email works only once" do
    publisher = publishers(:default)
    request_login_email(publisher: publisher)
    url = publisher_url(publisher, token: publisher.reload.authentication_token)
    get(url)
    follow_redirect!
    sign_out(:publisher)
    get(url)
    assert_empty(css_select("span.email"))
  end

  test "relogin sends a login link email using case insensitive_email comparison" do
    publisher = publishers(:default)
    request_login_email_uppercase_email(publisher: publisher)
    email = ActionMailer::Base.deliveries.find do |message|
      message.to.first == publisher.email
    end

    assert_not_nil(email)
    url = publisher_url(publisher, token: publisher.reload.authentication_token).gsub("locale=en&", "")
    assert_email_body_matches(matcher: url, email: email)
  end

  test "publisher completing signup will agree to TOS" do
    perform_enqueued_jobs do
      get "/log-in"
      post(api_nextv1_registrations_path, params: SIGNUP_PARAMS, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
    end
    publisher = Publisher.order(created_at: :asc).last
    url = publisher_url(publisher, token: publisher.authentication_token)
    get(url)
    follow_redirect!

    publisher.reload

    perform_enqueued_jobs do
      patch(complete_signup_publishers_path, params: COMPLETE_SIGNUP_PARAMS)
    end

    publisher.reload

    assert publisher.agreed_to_tos.present?
  end

  test "publisher cannot sign up for a long name" do
    perform_enqueued_jobs do
      get "/log-in"
      post(api_nextv1_registrations_path, params: SIGNUP_PARAMS, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
    end
    publisher = Publisher.order(created_at: :asc).last
    url = publisher_url(publisher, token: publisher.authentication_token)
    get(url)
    follow_redirect!

    publisher.reload

    complete_params = {publisher: {name: "Alice" * 13, visible: true}}

    patch(complete_signup_publishers_path, params: complete_params)
    assert_equal "Your Name is too long (maximum is 64 characters)", flash[:alert]
  end

  test "publisher updating contact email address will trigger 3 emails and allow publishers confirm new address" do
    perform_enqueued_jobs do
      get "/log-in"
      post(api_nextv1_registrations_path, params: SIGNUP_PARAMS, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
    end
    publisher = Publisher.order(created_at: :asc).last
    url = publisher_url(publisher, token: publisher.authentication_token)
    get(url)
    follow_redirect!
    perform_enqueued_jobs do
      patch(complete_signup_publishers_path, params: COMPLETE_SIGNUP_PARAMS)
    end

    # verify two emails (one internal) have been sent
    assert ActionMailer::Base.deliveries.count == 2

    # update the publisher email
    perform_enqueued_jobs do
      patch(publishers_path,
        params: {publisher: {pending_email: "alice-pending@example.com"}},
        headers: {"HTTP_ACCEPT" => "application/json"})
    end

    publisher.reload

    # verify pending email has been updated
    assert_equal "alice-pending@example.com", publisher.pending_email

    # verify original email still is used
    assert_equal "alice@example.com", publisher.email

    # verify 3 emails have been sent after update
    assert ActionMailer::Base.deliveries.count == 5

    # verify notification email sent to original address
    email = ActionMailer::Base.deliveries.find do |message|
      message.subject == I18n.t("publisher_mailer.notify_email_change.subject", publication_title: publisher.name)
    end
    assert_not_nil(email)

    # verify brave gets an internal email copy of confirmation email
    email = ActionMailer::Base.deliveries.find do |message|
      message.subject == "<Internal> #{I18n.t("publisher_mailer.confirm_email_change.subject", publication_title: publisher.name)}"
    end
    assert_not_nil(email)

    # verify confirmation email sent to pending address
    email = ActionMailer::Base.deliveries.find do |message|
      message.subject == I18n.t("publisher_mailer.confirm_email_change.subject", publication_title: publisher.name)
    end
    assert_not_nil(email)

    # Follow the signed link from the confirmation email itself.
    get(login_link_in(email, publisher))
    publisher.reload

    # verify email changes after confirmation
    assert_equal("alice-pending@example.com", publisher.email)

    # verify pending email is removed after confirmation
    assert_nil(publisher.pending_email)
  end

  test "publisher updating contact email address" do
    perform_enqueued_jobs do
      get "/log-in"
      post(api_nextv1_registrations_path, params: SIGNUP_PARAMS, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
    end

    publisher = Publisher.order(created_at: :asc).last
    url = publisher_url(publisher, token: publisher.authentication_token)
    get(url)
    follow_redirect!
    patch(complete_signup_publishers_path, params: COMPLETE_SIGNUP_PARAMS)

    # update the publisher email
    perform_enqueued_jobs do
      patch(publishers_path,
        params: {publisher: {pending_email: "alice-pending@example.com"}},
        headers: {"HTTP_ACCEPT" => "application/json"})
    end

    publisher.reload

    # verify pending email has been updated
    assert_equal "alice-pending@example.com", publisher.pending_email

    # verify original email still is used
    assert_equal "alice@example.com", publisher.email

    # verify 3 emails have been sent after update
    assert ActionMailer::Base.deliveries.count == 5

    # verify notification email sent to original address
    email = ActionMailer::Base.deliveries.find do |message|
      # message.to == publisher.email &&
      message.subject == I18n.t("publisher_mailer.notify_email_change.subject", publication_title: publisher.name)
    end
    assert_not_nil(email)

    # verify brave gets an internal email copy of confirmation email
    email = ActionMailer::Base.deliveries.find do |message|
      message.subject == "<Internal> #{I18n.t("publisher_mailer.confirm_email_change.subject", publication_title: publisher.name)}"
    end
    assert_not_nil(email)

    # verify confirmation email sent to pending address
    email = ActionMailer::Base.deliveries.find do |message|
      message.subject == I18n.t("publisher_mailer.confirm_email_change.subject", publication_title: publisher.name)
    end
    assert_not_nil(email)

    # Follow the signed link from the confirmation email itself.
    get(login_link_in(email, publisher))
    publisher.reload

    # verify email changes after confirmation
    assert_equal("alice-pending@example.com", publisher.email)

    # verify pending email is removed after confirmation
    assert_nil(publisher.pending_email)
  end

  test "a plain confirm_email appended to an ordinary login link does not confirm an address the publisher doesn't control" do
    publisher = publishers(:default)
    original_email = publisher.email
    publisher.update!(pending_email: "someone-else@example.com")

    # A normal login link (sent to the current address) with the pending address appended by hand.
    token = PublisherTokenGenerator.new(publisher: publisher).perform
    get(publisher_url(publisher, token: token, confirm_email: "someone-else@example.com"))

    publisher.reload
    assert_equal original_email, publisher.email
    assert_nil publisher.pending_email
  end

  test "a genuine email-change confirmation cannot be reused with a different login link" do
    publisher = publishers(:default)
    original_email = publisher.email
    publisher.update!(pending_email: "someone-else@example.com")

    emailed_token = PublisherTokenGenerator.new(publisher: publisher).perform
    confirmation = publisher.email_change_confirmation(emailed_token)
    other_token = PublisherTokenGenerator.new(publisher: publisher).perform # e.g. a new login email to the old address

    get(publisher_url(publisher, token: other_token, confirm_email: confirmation))

    publisher.reload
    assert_equal original_email, publisher.email
    assert_nil publisher.pending_email
  end

  test "home redirects to 2FA prompt on first visit" do
    publisher = publishers(:unprompted)

    sign_in publisher
    get home_publishers_path
    assert_redirected_to controller: "/publishers/security", action: "prompt"
    follow_redirect!

    get home_publishers_path
    assert_response :success
  end

  test "og meta tags should be set" do
    # ensure meta tags appear on static home apge
    get root_path

    assert_select "head" do
      ["og:image", "og:title", "og:description", "og:url", "og:type"].each do |meta_tag|
        assert_select "meta[property='#{meta_tag}']"
      end
    end

    # ensure meta tags appear in publisher dashboard and elsewhere
    publisher = publishers(:completed)
    sign_in publisher
    get home_publishers_path

    ["og:image", "og:title", "og:description", "og:url", "og:type"].each do |meta_tag|
      assert_select "meta[property='#{meta_tag}']"
    end
  end

  test "completing signup adds, 'created', 'onboarding', 'active' status updates" do
    # Sign up fresh publisher
    url = nil
    publisher = nil

    perform_enqueued_jobs do
      get "/log-in"
      post(api_nextv1_registrations_path, params: SIGNUP_PARAMS, headers: {"HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => @csrf_token})
      publisher = Publisher.find_by(pending_email: SIGNUP_PARAMS[:email])
      assert_equal "created", publisher.last_status_update.status

      ActionMailer::Base.deliveries.find do |message|
        message.to.first == SIGNUP_PARAMS[:email]
      end
      url = publisher_url(publisher, token: publisher.authentication_token)
    end
    get url
    publisher.reload
    # Verify email address
    assert_equal "onboarding", publisher.last_status_update.status

    # Agree to TOS
    perform_enqueued_jobs do
      patch(complete_signup_publishers_path, params: COMPLETE_SIGNUP_PARAMS)
    end

    publisher.reload
    assert publisher.agreed_to_tos.present?

    # Present two factor prompt
    follow_redirect!
    publisher.reload
    assert publisher.two_factor_prompted_at.present?

    assert publisher.last_status_update.status == "active"
  end

  test "publisher login activity is recorded" do
    publisher = publishers(:completed)
    login = publisher.last_login_activity
    assert_nil login

    sign_in publisher
    get home_publishers_path, headers: {
      "HTTP_USER_AGENT" => "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_12_6) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/66.0.3359.181 Safari/537.36",
      "HTTP_ACCEPT_LANGUAGE" => "en-US,en;q=0.9"
    }

    login = publisher.last_login_activity
    assert login
    assert_equal login.user_agent, "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_12_6) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/66.0.3359.181 Safari/537.36"
    assert_equal login.accept_language, "en-US,en;q=0.9"
  end

  describe "single active session" do
    before do
      stub_rewards_parameters
    end

    def log_in_on_new_device(publisher)
      open_session do |device|
        follow_login_link(device, publisher)
      end
    end

    def follow_login_link(device, publisher)
      token = PublisherTokenGenerator.new(publisher: publisher).perform
      device.get publisher_url(publisher, token: token)
    end

    def signed_in?(device)
      device.get home_publishers_path
      device.response.status == 200
    end

    test "logging in with a new access link signs the publisher out of every other session" do
      publisher = publishers(:completed)
      first_device = log_in_on_new_device(publisher)
      assert signed_in?(first_device)

      second_device = log_in_on_new_device(publisher)

      assert signed_in?(second_device)
      refute signed_in?(first_device), "the earlier session should have been signed out"
    end

    test "only the most recent of several sessions stays signed in" do
      publisher = publishers(:completed)
      devices = Array.new(3) { log_in_on_new_device(publisher) }

      assert signed_in?(devices.last)
      devices[0..-2].each { |device| refute signed_in?(device) }
    end

    test "logging in again from the same browser keeps that browser signed in" do
      publisher = publishers(:completed)
      device = log_in_on_new_device(publisher)

      follow_login_link(device, publisher)

      assert signed_in?(device)
    end

    test "logging in does not sign out other publishers" do
      publisher = publishers(:completed)
      other_publisher = publishers(:uphold_connected)
      other_device = log_in_on_new_device(other_publisher)

      log_in_on_new_device(publisher)

      assert signed_in?(other_device)
    end

    test "an invalid access link does not sign out existing sessions" do
      publisher = publishers(:completed)
      first_device = log_in_on_new_device(publisher)

      open_session do |device|
        PublisherTokenGenerator.new(publisher: publisher).perform
        device.get publisher_url(publisher, token: "not-the-token")
      end

      assert signed_in?(first_device)
    end

    test "with 2FA, other sessions are signed out only once the second factor is completed" do
      publisher = publishers(:completed)
      publisher.update_attribute(:totp_registration, totp_registrations(:default))
      ROTP::TOTP.any_instance.stubs(:verify).returns(Time.now.to_i)

      first_device = log_in_on_new_device(publisher)
      first_device.post totp_authentications_path, params: {totp_password: "123456"}
      assert signed_in?(first_device)

      second_device = log_in_on_new_device(publisher)
      assert_equal two_factor_authentications_path, URI(second_device.response.location).path
      assert signed_in?(first_device), "a pending 2FA login should not end other sessions"

      second_device.post totp_authentications_path, params: {totp_password: "123456"}

      assert signed_in?(second_device)
      refute signed_in?(first_device), "the earlier session should have been signed out"
    end
  end

  test "protect from users without second factor authentication for session-fixation attacks" do
    publisher = publishers(:fake1)
    sign_in publisher

    second_publisher = publishers(:fake2)
    _second_token = PublisherTokenGenerator.new(publisher: second_publisher).perform
    second_url = publisher_url(second_publisher, token: second_publisher.authentication_token)

    # It should redirect to the email confirmation path
    get second_url
    assert_redirected_to ensure_email_publisher_path(second_publisher, token: second_publisher.authentication_token)

    # If confirmation is clicked it should redirect to the normal login path
    post ensure_email_confirm_publisher_path(second_publisher), params: {token: second_publisher.authentication_token}
    assert_redirected_to publisher_path(second_publisher, token: second_publisher.authentication_token)
  end
end
