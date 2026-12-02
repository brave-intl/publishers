require "test_helper"
require "capybara/rails"
require "capybara/minitest"

# To not interfere with the usual port 3000 dev and to set a fixed port for the NEXTJS server to hit
Capybara.server_port = 4000

Capybara.register_driver :chromium do |app|
  options = Selenium::WebDriver::Chrome::Options.new
  options.add_argument("--ignore-certificate-errors")
  options.add_argument("--window-size=1680,1050")
  options.add_argument("--no-sandbox")
  options.add_argument("--disable-gpu")
  options.add_argument("--headless")
  Capybara::Selenium::Driver.new(app, browser: :chrome, options: options)
end

Capybara.register_driver :chromium_ja do |app|
  options = Selenium::WebDriver::Chrome::Options.new
  options.add_argument("--ignore-certificate-errors")
  options.add_argument("--window-size=1680,1050")
  options.add_argument("--no-sandbox")
  options.add_argument("--disable-gpu")
  options.add_argument("--headless")
  options.add_argument("--accept-lang=ja-JP")
  Capybara::Selenium::Driver.new(app, browser: :chrome, options: options)
end

Capybara.register_driver :rack_test_jp do |app|
  Capybara::RackTest::Driver.new(app, headers: {"HTTP_ACCEPT_LANGUAGE" => "ja-JP"})
end
Capybara.default_driver = :chromium

# Capybara 3.40's ChromeDriver#reset! calls Storage.clearDataForOrigin with origin "*", which Chrome 158+
# rejects ("* is not a valid URL"). Clear all cookies and each origin the tests use instead.
# Remove once a Capybara release stops sending the wildcard.
module ClearStorageForTestOrigins
  private

  def execute_cdp(cmd, params = {})
    return super unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

    super("Network.clearBrowserCookies")
    test_origins.each { |origin| super(cmd, params.merge(origin: origin)) }
  end

  def test_origins
    [
      Capybara.app_host,
      "http://#{Capybara.server_host}:#{Capybara.server_port}",
      "http://localhost:#{Capybara.server_port}"
    ].compact.map do |url|
      u = URI(url)
      (u.port == u.default_port) ? "#{u.scheme}://#{u.host}" : "#{u.scheme}://#{u.host}:#{u.port}"
    end.uniq
  end
end
require "capybara/selenium/driver"
Capybara::Selenium::Driver::ChromeDriver.prepend(ClearStorageForTestOrigins)

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  include ServiceClassHelpers
  include MockUpholdResponses
  include MockOauth2Responses
  include SignInHelpers

  self.use_transactional_tests = false

  driven_by :selenium, using: :headless_chrome do |driver_option|
    driver_option.add_argument("--ignore-certificate-errors")
    driver_option.add_argument("--window-size=1680,1050")
    driver_option.add_argument("--no-sandbox")
    driver_option.add_argument("--disable-gpu")
  end

  def js_logs
    page.driver.browser.manage.logs.get(:browser)
  end

  def wait_until
    require "timeout"
    Timeout.timeout(Capybara.default_max_wait_time) do
      sleep(0.1) until (value = yield)
      value
    end
  end
end
