# typed: false

require "test_helper"

class ActiveStorageRoutesTest < ActionDispatch::IntegrationTest
  test "no ActiveStorage routes are drawn, including the unauthenticated direct upload endpoint" do
    paths = Rails.application.routes.routes.map { |r| r.path.spec.to_s }
    assert_empty paths.grep(%r{/rails/active_storage})
  end
end
