# Turns a base64 data URI uploaded for a contribution page into a safe, re-encoded image for ActiveStorage.
#
# Only JPEG, PNG and WebP are accepted, verified by magic bytes rather than the client-declared type.
# Images are re-encoded from decoded pixels, which drops any non-image payload and all metadata (EXIF/GPS).
# Animated WebP keeps its frames, delays and loop count; animated PNG is rejected because libvips can only
# decode its first frame.
class ContributionPageImage
  class InvalidImageError < StandardError; end

  class UnsupportedAnimationError < InvalidImageError; end

  MAX_BYTES = 10_000_000
  MAX_PIXELS = 50_000_000
  MAX_DIMENSION = 6400
  JPEG_WEBP_QUALITY = 90

  FORMATS = {
    "image/jpeg" => {extension: ".jpg", magic: ->(b) { b.start_with?("\xFF\xD8\xFF".b) }},
    "image/png" => {extension: ".png", magic: ->(b) { b.start_with?("\x89PNG\r\n\x1A\n".b) }},
    "image/webp" => {extension: ".webp", magic: ->(b) { b.start_with?("RIFF".b) && b.byteslice(8, 4) == "WEBP".b }}
  }.freeze

  DATA_URI = %r{\Adata:image/(jpeg|jpg|png|webp);base64,}

  # Returns attachable params ({io:, filename:, content_type:}) or raises InvalidImageError.
  def self.from_data_uri(data_uri)
    new(data_uri).attachable
  end

  def initialize(data_uri)
    @data_uri = data_uri.to_s
  end

  def attachable
    bytes = decode
    content_type, format = detect_format(bytes)
    encoded = reencode(bytes, format[:extension])

    {
      io: StringIO.new(encoded),
      filename: Digest::SHA256.hexdigest(encoded) + format[:extension],
      content_type: content_type
    }
  end

  private

  def decode
    match = DATA_URI.match(@data_uri)
    raise InvalidImageError, "unsupported data URI prefix: #{@data_uri[0, 40].inspect}" unless match

    bytes = Base64.strict_decode64(@data_uri[match.end(0)..])
    raise InvalidImageError, "image exceeds #{MAX_BYTES} bytes" if bytes.bytesize > MAX_BYTES
    bytes
  rescue ArgumentError
    raise InvalidImageError, "invalid base64 image data"
  end

  def detect_format(bytes)
    FORMATS.find { |_type, format| format[:magic].call(bytes) } ||
      raise(InvalidImageError, "image content is not JPEG, PNG or WebP")
  end

  def reencode(bytes, extension)
    raise UnsupportedAnimationError, "animated PNG is not supported" if extension == ".png" && animated_png?(bytes)

    # Loaded lazily so a host without libvips only breaks uploads, not app boot.
    require "vips"

    # The header is read without decoding pixels; its height is a single frame's height.
    header = Vips::Image.new_from_buffer(bytes, "")
    frames = (header.get_typeof("n-pages") == 0) ? 1 : header.get("n-pages")
    raise InvalidImageError, "image dimensions too large" if header.width * header.height * frames > MAX_PIXELS

    # thumbnail_buffer applies EXIF orientation, only shrinks, and for multi-frame images resizes each frame,
    # keeping delay and loop metadata. n=-1 loads every frame.
    load_options = (frames > 1) ? "n=-1,fail_on=error" : "fail_on=error"
    image = Vips::Image.thumbnail_buffer(bytes, MAX_DIMENSION, height: MAX_DIMENSION, size: :down, option_string: load_options)
    options = {strip: true}
    options[:Q] = JPEG_WEBP_QUALITY unless extension == ".png"
    image.write_to_buffer(extension, **options)
  rescue InvalidImageError
    # Must come first: these can be raised before require "vips", when resolving Vips::Error would raise NameError.
    raise
  rescue Vips::Error => e
    raise InvalidImageError, "image could not be decoded: #{e.message.lines.first.to_s.strip[0, 120]}"
  end

  # APNG marks animation with an acTL chunk, which must appear before the first IDAT chunk.
  def animated_png?(bytes)
    offset = 8
    while offset + 8 <= bytes.bytesize
      length = bytes.byteslice(offset, 4).unpack1("N")
      type = bytes.byteslice(offset + 4, 4)
      return true if type == "acTL"
      return false if type == "IDAT" || type == "IEND"
      offset += 12 + length
    end
    false
  end
end
