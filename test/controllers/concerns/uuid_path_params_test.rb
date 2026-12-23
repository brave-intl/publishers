# typed: false

require "test_helper"

class UuidPathParamsTest < ActionDispatch::IntegrationTest
  class ProbeController < ActionController::API
    include UuidPathParams

    cattr_accessor :ran, default: false

    def show
      self.class.ran = true
      head :ok
    end
  end

  class ExemptProbeController < ProbeController
    allow_non_uuid_path_params :code_id
  end

  UUID = "123e4567-e89b-12d3-a456-426614174000"

  setup do
    ProbeController.ran = false
  end

  def with_probe_routes(&block)
    with_routing do |set|
      set.draw do
        get "/probe/:id", to: "uuid_path_params_test/probe#show"
        get "/probe/:parent_id/children/:id", to: "uuid_path_params_test/probe#show"
        get "/probe_codes/:code_id", to: "uuid_path_params_test/probe#show"
        get "/exempt/:code_id", to: "uuid_path_params_test/exempt_probe#show"
        get "/exempt/:code_id/items/:item_id", to: "uuid_path_params_test/exempt_probe#show"
      end
      yield
    end
  end

  test "a UUID id reaches the action" do
    with_probe_routes { get "/probe/#{UUID}" }

    assert_response :ok
    assert ProbeController.ran
  end

  test "a malformed id is rejected before the action runs" do
    ["x", "1", "#{UUID}x", "#{UUID}%0A", UUID.delete("-")].each do |id|
      ProbeController.ran = false
      with_probe_routes { get "/probe/#{id}" }

      assert_response :not_found, "expected #{id.inspect} to be rejected"
      refute ProbeController.ran, "action ran for #{id.inspect}"
    end
  end

  test "a malformed nested *_id is rejected even when :id is valid" do
    with_probe_routes { get "/probe/not-a-uuid/children/#{UUID}" }

    assert_response :not_found
    refute ProbeController.ran
  end

  test "a malformed :id is rejected even when the nested *_id is valid" do
    with_probe_routes { get "/probe/#{UUID}/children/not-a-uuid" }

    assert_response :not_found
    refute ProbeController.ran
  end

  test "any path param ending in _id is checked" do
    with_probe_routes { get "/probe_codes/abc" }

    assert_response :not_found
    refute ProbeController.ran
  end

  test "query string ids are not checked" do
    with_probe_routes { get "/probe/#{UUID}", params: {channel_id: "x"} }

    assert_response :ok
    assert ProbeController.ran
  end

  test "allow_non_uuid_path_params lets a non-UUID exempt param reach the action" do
    with_probe_routes { get "/exempt/REFCODE" }
    assert_response :ok
    assert ProbeController.ran

    ProbeController.ran = false
    with_probe_routes { get "/exempt/REFCODE/items/#{UUID}" }
    assert_response :ok
    assert ProbeController.ran
  end

  test "allow_non_uuid_path_params still checks params that aren't exempt" do
    with_probe_routes { get "/exempt/REFCODE/items/x" }

    assert_response :not_found
    refute ProbeController.ran
  end

  test "exemptions do not leak to the parent controller" do
    assert_empty ProbeController.non_uuid_path_params
    assert_equal ["code_id"], ExemptProbeController.non_uuid_path_params
  end

  test "every base controller applies the check" do
    [ApplicationController, Api::BaseController, Api::Nextv1::BaseController].each do |base|
      assert base.include?(UuidPathParams), "#{base} does not include UuidPathParams"
      assert_includes base._process_action_callbacks.map(&:filter), :require_uuid_path_params, "#{base} lacks the callback"
    end
  end
end
