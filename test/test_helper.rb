ENV["RAILS_ENV"] = "test"

require "simplecov"
SimpleCov.start "rails" do
  add_filter "/test/"
  add_filter "/db/"
  add_filter "/vendor/"
  add_filter "/config/"
  add_group "Exporters", "app/exporters"
  add_group "Presenters/Helpers", "app/helpers"
end

require File.expand_path("../../config/environment", __FILE__)
require "rails/test_help"
require "capybara/rails"
# capybara_minitest_spec still refers to the MiniTest constant, which minitest 5.19+ no longer defines
MiniTest = Minitest unless defined?(MiniTest)
require "capybara_minitest_spec"

Capybara.register_driver :chrome do |app|
  Capybara::Selenium::Driver.new(app, :browser => :chrome)
end

Capybara.register_driver :headless_chrome do |app|
  options = Selenium::WebDriver::Chrome::Options.new
  %w(headless disable-gpu window-size=1280,1024).each { |arg| options.add_argument(arg) }

  Capybara::Selenium::Driver.new app, browser: :chrome, options: options
end

if ENV['CHROME']
  Capybara.javascript_driver = :chrome
else
  Capybara.javascript_driver = :headless_chrome
end
DatabaseCleaner.strategy = :truncation

# Chrome 158 rejects the "*" origin that Capybara 3.40.0 passes when resetting a session, so clear all
# cookies, plus the local storage of each origin the tab visited.  Remove once a Capybara release fixes
# https://github.com/teamcapybara/capybara/issues/2865
if Capybara::VERSION == "3.40.0"
  require "selenium-webdriver"
  require "capybara/selenium/driver"
  require "capybara/selenium/driver_specializations/chrome_driver"

  module ChromeWildcardOriginWorkaround
    private

    def execute_cdp(command, params = {})
      return super unless command == "Storage.clearDataForOrigin" && params[:origin] == "*"

      super("Network.clearBrowserCookies")
      return unless params[:storageTypes].include?("local_storage")

      visited_urls = super("Page.getNavigationHistory")["entries"].map { |entry| entry["url"] }
      visited_urls.grep(/\Ahttp/).map { |url| Addressable::URI.parse(url).origin }.uniq.each do |origin|
        super(command, { origin: origin, storageTypes: "local_storage" })
      end
    end
  end

  Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeWildcardOriginWorkaround)
end

require "minitest/reporters"
Minitest::Reporters.use! Minitest::Reporters::SpecReporter.new

# TODO: JIPE can be kind of slow.  Increasing the wait time to work around it.
Capybara.default_max_wait_time = 5

# Rails 4.2 + Ruby 2.6: recycling the test response raises "ThreadError: already initialized"
# because of MonitorMixin.  Reset the monitor state before re-initializing.
# (Backport of the fix from Rails 5.)  Remove when upgrading past Rails 4.2.
class ActionController::TestResponse < ActionDispatch::TestResponse
  def recycle!
    @mon_mutex_owner_object_id = nil
    @mon_mutex = nil
    initialize
  end
end

class ActionController::TestCase
  include Devise::Test::ControllerHelpers
end

# Some code (the CSV exporter, graphs) talks to the database through its own Sequel connection,
# which can't see data inside an uncommitted test transaction.  Tests for that code include this
# module to commit their data and clean up by truncation instead.
module NonTransactionalDatabase
  def self.included(base)
    base.use_transactional_tests = false
    base.class_eval do
      before { DatabaseCleaner.start }
      teardown { DatabaseCleaner.clean }
    end
  end
end

class ActionDispatch::IntegrationTest
  # Make the Capybara DSL available in all integration tests
  include Capybara::DSL
  include Warden::Test::Helpers

  self.use_transactional_tests = false

  before do
    Warden.test_mode!
    DatabaseCleaner.start
  end

  teardown do
    # Reset the browser session (and wait for in-flight requests) before truncating the DB,
    # otherwise requests from the previous test can leak into the next one.
    Capybara.reset_sessions!
    Warden.test_reset!
    Capybara.current_driver = Capybara.default_driver
    DatabaseCleaner.clean
  end

  def save_and_open_screenshot
    @@screenshot_num ||= 0
    @@screenshot_num += 1

    page.driver.save_screenshot "tmp/screenshot-#{@@screenshot_num}.png"
    Launchy.open "tmp/screenshot-#{@@screenshot_num}.png"
  end
end
