require "net/http"
require "ssrf_filter"
require "timeout"

module Publishers
  module Fetch
    class RedirectError < StandardError; end

    class ConnectionFailedError < StandardError; end

    class NotFoundError < StandardError; end

    class ResponseTooLargeError < StandardError; end

    class DeadlineExceededError < StandardError; end

    # The host is publisher-controlled, so bound every phase: connect, each socket read/write, the whole fetch
    # (including redirects; read_timeout alone lets a server drip bytes forever), and the body size.
    OPEN_TIMEOUT = 8
    READ_TIMEOUT = 10
    WRITE_TIMEOUT = 10
    TOTAL_TIMEOUT = 20
    MAX_BODY_BYTES = 5 * 1024 * 1024

    # Net::HTTP appends each body chunk with <<; refusing to grow past the limit stops the download mid-stream.
    class CappedBody < String
      def initialize(limit)
        super()
        @limit = limit
      end

      def <<(chunk)
        raise ResponseTooLargeError.new("response body exceeds #{@limit} bytes") if bytesize + chunk.bytesize > @limit
        super
      end
    end

    # Fetch URI, following redirects per options
    def fetch(uri:, limit: 10, follow_all_redirects: false, follow_local_redirects: true)
      host = nil
      request_proc = proc do |request|
        if host && host != request["host"] && !follow_all_redirects
          if follow_local_redirects
            raise RedirectError.new("non local redirects prohibited")
          else
            raise RedirectError.new("redirects prohibited")
          end
        end
        host = request["host"]
      end
      http_options = {open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT, write_timeout: WRITE_TIMEOUT}
      response = Timeout.timeout(fetch_total_timeout, DeadlineExceededError, "fetch exceeded #{fetch_total_timeout}s") do
        SsrfFilter.get(uri, max_redirects: limit, request_proc: request_proc, http_options: http_options) do |res|
          read_capped_body(res)
        end
      end
      case response
      when Net::HTTPSuccess
        response
      else
        response.value
      end
    end

    private

    def fetch_total_timeout
      TOTAL_TIMEOUT
    end

    # Reads the body while Net::HTTP still holds it, so it can't buffer an unbounded body after this block returns.
    def read_capped_body(response)
      if response.content_length && response.content_length > MAX_BODY_BYTES
        raise ResponseTooLargeError.new("response body exceeds #{MAX_BODY_BYTES} bytes")
      end

      response.read_body(CappedBody.new(MAX_BODY_BYTES))
    end
  end
end
