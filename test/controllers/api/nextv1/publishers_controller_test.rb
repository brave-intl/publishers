# typed: false

require "test_helper"
require "test_helpers/csrf_getter"

class Api::Nextv1::PublishersControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include CsrfGetter

  let(:publisher) { publishers(:verified) }

  def setup
    ActionController::Base.allow_forgery_protection = true
  end

  def teardown
    ActionController::Base.allow_forgery_protection = false
  end

  before do
    sign_in publisher
  end

  def update_publisher(id)
    patch "/api/nextv1/publishers/#{id}",
      params: {publisher: {email: "new-address@example.com"}}.to_json,
      headers: {"CONTENT_TYPE" => "application/json", "HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => get_csrf_token}
  end

  test "rejects a non-UUID id" do
    update_publisher("x")

    assert_response :not_found
    assert_nil publisher.reload.pending_email
  end

  test "rejects another publisher's id" do
    update_publisher(SecureRandom.uuid)

    assert_response :not_found
    assert_nil publisher.reload.pending_email
  end

  test "updates the signed-in publisher" do
    update_publisher(publisher.id)

    assert_response :ok
    assert_equal "new-address@example.com", publisher.reload.pending_email
  end

  test "updates the signed-in publisher when the id is uppercase" do
    update_publisher(publisher.id.upcase)

    assert_response :ok
    assert_equal "new-address@example.com", publisher.reload.pending_email
  end

  test "crypto address index accepts the signed-in publisher's id in any case" do
    [publisher.id, publisher.id.upcase].each do |id|
      get "/api/nextv1/publishers/#{id}/crypto_addresses", headers: {"HTTP_ACCEPT" => "application/json"}

      assert_response :ok, "expected #{id} to be accepted"
    end
  end

  test "crypto address index rejects another publisher's id" do
    get "/api/nextv1/publishers/#{SecureRandom.uuid}/crypto_addresses", headers: {"HTTP_ACCEPT" => "application/json"}

    assert_response :not_found
  end
end
