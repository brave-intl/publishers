# typed: false

require "test_helper"
require "vips"

class ContributionPageImageTest < ActiveSupport::TestCase
  def image(width: 300, height: 200)
    (Vips::Image.black(width, height, bands: 3) + 120).cast(:uchar).copy(interpretation: :srgb)
  end

  def data_uri(bytes, type = "image/png")
    "data:#{type};base64,#{Base64.strict_encode64(bytes)}"
  end

  def decoded(result)
    Vips::Image.new_from_buffer(result[:io].read, "")
  end

  def animated_webp(width: 120, frame_height: 80, delays: [100, 250, 400], loop: 3)
    frames = delays.each_index.map { |i| (Vips::Image.black(width, frame_height, bands: 3) + (40 + i * 60)).cast(:uchar) }
    Vips::Image.arrayjoin(frames, across: 1).copy(interpretation: :srgb).mutate do |m|
      m.set_type!(GObject::GINT_TYPE, "page-height", frame_height)
      m.set_type!(Vips::ARRAY_INT_TYPE, "delay", delays)
      m.set_type!(GObject::GINT_TYPE, "loop", loop)
    end.write_to_buffer(".webp")
  end

  def all_frames(result)
    Vips::Image.new_from_buffer(result[:io].read, "", n: -1)
  end

  # Inserts an APNG acTL chunk after IHDR; real APNGs carry frame chunks too, but acTL alone marks animation.
  def animated_png
    png = image.write_to_buffer(".png")
    data = [2, 0].pack("NN")
    chunk = [data.bytesize].pack("N") + "acTL" + data + [Zlib.crc32("acTL" + data)].pack("N")
    ihdr_end = 8 + 12 + png.byteslice(8, 4).unpack1("N")
    png.byteslice(0, ihdr_end) + chunk + png.byteslice(ihdr_end..)
  end

  def assert_invalid(uri, message = nil)
    error = assert_raises(ContributionPageImage::InvalidImageError) { ContributionPageImage.from_data_uri(uri) }
    assert_match(message, error.message) if message
  end

  test "re-encodes a PNG and names it by the SHA-256 of the new bytes" do
    result = ContributionPageImage.from_data_uri(data_uri(image.write_to_buffer(".png")))

    bytes = result[:io].read
    assert_equal "image/png", result[:content_type]
    assert_equal "#{Digest::SHA256.hexdigest(bytes)}.png", result[:filename]
    assert_equal [300, 200], Vips::Image.new_from_buffer(bytes, "").then { |i| [i.width, i.height] }
  end

  test "accepts JPEG and WebP, using the detected type" do
    jpeg = ContributionPageImage.from_data_uri(data_uri(image.write_to_buffer(".jpg"), "image/jpg"))
    webp = ContributionPageImage.from_data_uri(data_uri(image.write_to_buffer(".webp"), "image/webp"))

    assert_equal ["image/jpeg", ".jpg"], [jpeg[:content_type], File.extname(jpeg[:filename])]
    assert_equal ["image/webp", ".webp"], [webp[:content_type], File.extname(webp[:filename])]
  end

  test "trusts the bytes over the declared type" do
    result = ContributionPageImage.from_data_uri(data_uri(image.write_to_buffer(".png"), "image/jpeg"))

    assert_equal "image/png", result[:content_type]
  end

  test "strips EXIF metadata such as GPS and author" do
    tagged = image.mutate { |m| m.set_type!(GObject::GSTR_TYPE, "exif-ifd0-Artist", "private-artist") }
    source = tagged.write_to_buffer(".jpg")
    assert_not_equal 0, Vips::Image.new_from_buffer(source, "").get_typeof("exif-data")

    out = decoded(ContributionPageImage.from_data_uri(data_uri(source, "image/jpeg")))

    assert_equal 0, out.get_typeof("exif-data")
  end

  test "drops bytes appended after the image" do
    payload = "<script>alert(document.domain)</script>"
    result = ContributionPageImage.from_data_uri(data_uri(image.write_to_buffer(".png") + payload))

    refute_includes result[:io].read, payload
  end

  test "downscales images larger than the maximum dimension, preserving aspect ratio" do
    max = ContributionPageImage::MAX_DIMENSION
    out = decoded(ContributionPageImage.from_data_uri(data_uri(image(width: max * 2, height: max / 2).write_to_buffer(".png"))))

    assert_equal [max, max / 4], [out.width, out.height]
  end

  test "keeps every frame, delay and the loop count of an animated WebP" do
    out = all_frames(ContributionPageImage.from_data_uri(data_uri(animated_webp, "image/webp")))

    assert_equal 3, out.get("n-pages")
    assert_equal [120, 80], [out.width, out.get("page-height")]
    assert_equal [100, 250, 400], out.get("delay")
    assert_equal 3, out.get("loop")
  end

  test "downscales each frame of an oversized animated WebP" do
    webp = animated_webp(width: 8000, frame_height: 1000, delays: [100, 100])

    out = all_frames(ContributionPageImage.from_data_uri(data_uri(webp, "image/webp")))

    assert_equal 2, out.get("n-pages")
    assert_equal [ContributionPageImage::MAX_DIMENSION, 800], [out.width, out.get("page-height")]
  end

  test "counts every frame of an animated WebP toward the pixel limit" do
    webp = animated_webp(width: 5000, frame_height: 4000, delays: [100, 100, 100]) # 3 x 20MP

    assert_invalid(data_uri(webp, "image/webp"), /dimensions too large/)
  end

  test "rejects animated PNG explicitly instead of flattening it to one frame" do
    error = assert_raises(ContributionPageImage::UnsupportedAnimationError) do
      ContributionPageImage.from_data_uri(data_uri(animated_png))
    end
    assert_match(/animated PNG/, error.message)
  end

  test "rejects animated PNG cleanly in a process where vips has not been loaded yet" do
    apng = data_uri(animated_png)
    vips = Object.send(:remove_const, :Vips)
    begin
      assert_raises(ContributionPageImage::UnsupportedAnimationError) { ContributionPageImage.from_data_uri(apng) }
    ensure
      Object.const_set(:Vips, vips)
    end
  end

  test "rejects HTML or SVG labelled as an image" do
    assert_invalid(data_uri("<!DOCTYPE html><script>alert(1)</script>"), /not JPEG, PNG or WebP/)
    assert_invalid(data_uri('<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>'), /not JPEG, PNG or WebP/)
  end

  test "rejects a PNG signature followed by non-image content" do
    assert_invalid(data_uri("\x89PNG\r\n\x1A\n<html><script>alert(1)</script></html>".b), /could not be decoded/)
  end

  test "rejects unsupported data URI types and truncates them in the error" do
    uri = "data:image/svg+xml;base64,#{"A" * 5000}"

    error = assert_raises(ContributionPageImage::InvalidImageError) { ContributionPageImage.from_data_uri(uri) }
    assert_operator error.message.length, :<, 100
  end

  test "rejects malformed base64" do
    assert_invalid("data:image/png;base64,not*valid*base64!!", /invalid base64/)
  end

  test "rejects decoded payloads over the byte limit" do
    oversized = "\xFF\xD8\xFF".b + ("\x00".b * ContributionPageImage::MAX_BYTES)

    assert_invalid(data_uri(oversized, "image/jpeg"), /exceeds/)
  end

  test "rejects images whose pixel count exceeds the limit without decoding them" do
    huge = image(width: 8000, height: 7000).write_to_buffer(".png", compression: 9)

    assert_invalid(data_uri(huge), /dimensions too large/)
  end
end
