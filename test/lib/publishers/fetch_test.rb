# typed: false

require "test_helper"
require "webmock/minitest"
require "publishers/fetch"

class Publishers::FetchTest < ActiveSupport::TestCase
  class Fetcher
    include Publishers::Fetch
  end

  let(:fetcher) { Fetcher.new }
  let(:url) { URI("https://publisher-site.example/.well-known/brave-rewards-verification.txt") }
  let(:max) { Publishers::Fetch::MAX_BODY_BYTES }

  test "returns the response with its body as a string" do
    stub_request(:get, url).to_return(status: 200, body: "token=abc")

    response = fetcher.fetch(uri: url)

    assert_equal "token=abc", response.body
    assert_match(/abc/, response.body)
  end

  test "rejects a body whose declared Content-Length exceeds the cap before reading it" do
    stub_request(:get, url).to_return(status: 200, body: "x", headers: {"Content-Length" => (max + 1).to_s})

    assert_raises(Publishers::Fetch::ResponseTooLargeError) { fetcher.fetch(uri: url) }
  end

  test "stops reading a body without Content-Length once it exceeds the cap" do
    stub_request(:get, url).to_return(status: 200, body: "x" * (max + 1))

    assert_raises(Publishers::Fetch::ResponseTooLargeError) { fetcher.fetch(uri: url) }
  end

  test "accepts a body exactly at the cap" do
    stub_request(:get, url).to_return(status: 200, body: "x" * max)

    assert_equal max, fetcher.fetch(uri: url).body.bytesize
  end

  test "enforces an overall deadline across the whole fetch" do
    fetcher.stubs(:fetch_total_timeout).returns(0.2)
    stub_request(:get, url).to_return(->(_request) {
      sleep 2
      {status: 200, body: "slow"}
    })

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(Publishers::Fetch::DeadlineExceededError) { fetcher.fetch(uri: url) }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1.5
  end

  test "sets open, read and write timeouts on every connection" do
    SsrfFilter.expects(:get).with(url, has_entry(:http_options, {
      open_timeout: Publishers::Fetch::OPEN_TIMEOUT,
      read_timeout: Publishers::Fetch::READ_TIMEOUT,
      write_timeout: Publishers::Fetch::WRITE_TIMEOUT
    })).returns(Net::HTTPOK.new("1.1", "200", "OK"))

    fetcher.fetch(uri: url)
  end
end
