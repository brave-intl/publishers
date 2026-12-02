# typed: false

require "test_helper"
require "test_helpers/csrf_getter"
require "vips"

class Api::Nextv1::ContributionPageControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include CsrfGetter

  let(:publisher) { publishers(:verified) }
  let(:channel) { channels(:verified) }
  let(:site_banner) { channel.site_banner }

  def setup
    ActionController::Base.allow_forgery_protection = true
  end

  def teardown
    ActionController::Base.allow_forgery_protection = false
  end

  before do
    sign_in publisher
  end

  def png_data_uri(bytes = nil)
    bytes ||= (Vips::Image.black(64, 64, bands: 3) + 90).cast(:uchar).copy(interpretation: :srgb).write_to_buffer(".png")
    "data:image/png;base64,#{Base64.strict_encode64(bytes)}"
  end

  def update_banner(params)
    patch "/api/nextv1/contribution_page/#{channel.id}",
      params: params.to_json,
      headers: {"CONTENT_TYPE" => "application/json", "HTTP_ACCEPT" => "application/json", "X-CSRF-Token" => get_csrf_token}
  end

  test "attaches a re-encoded logo" do
    update_banner(logo: png_data_uri)

    assert_response :ok
    logo = site_banner.reload.logo
    assert logo.attached?
    assert_equal "image/png", logo.blob.content_type
  end

  test "rejects an oversized upload without attaching it or changing the banner" do
    original_title = site_banner.title
    oversized = "data:image/png;base64," + ("A" * (Api::Nextv1::ContributionPageController::MAX_IMAGE_SIZE + 1))

    update_banner(logo: oversized, title: "changed")

    assert_response :bad_request
    assert_equal I18n.t("banner.upload_too_big"), response.parsed_body["errors"]
    refute site_banner.reload.logo.attached?
    assert_equal original_title, site_banner.title
  end

  test "explains that animated PNGs are not supported" do
    png = (Vips::Image.black(32, 32, bands: 3) + 90).cast(:uchar).copy(interpretation: :srgb).write_to_buffer(".png")
    actl = [2, 0].pack("NN")
    chunk = [actl.bytesize].pack("N") + "acTL" + actl + [Zlib.crc32("acTL" + actl)].pack("N")
    apng = png.byteslice(0, 33) + chunk + png.byteslice(33..)

    update_banner(logo: png_data_uri(apng))

    assert_response :bad_request
    assert_equal I18n.t("banner.animated_png_unsupported"), response.parsed_body["errors"]
    refute site_banner.reload.logo.attached?
  end

  test "rejects content that is not an image without attaching it or changing the banner" do
    original_title = site_banner.title
    html = "data:image/png;base64,#{Base64.strict_encode64("<html><script>alert(1)</script></html>")}"

    update_banner(cover: html, title: "changed")

    assert_response :bad_request
    assert_equal I18n.t("banner.invalid_image"), response.parsed_body["errors"]
    refute site_banner.reload.background_image.attached?
    assert_equal original_title, site_banner.title
  end
end
