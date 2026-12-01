# frozen_string_literal: true

# Shared driver for system specs: headless Chrome with the browser console log enabled,
# so specs can assert there are no CSP violations (see CspConsoleHelpers).
module CspConsoleHelpers
  # Reading the log clears it.
  # @return [Array<String>] browser console messages about the Content Security Policy
  def csp_console_errors
    page.driver.browser.logs.get(:browser).map(&:message).grep(/Content Security Policy/i)
  end

  # Waits until every data-controller on the page has a connected Stimulus controller, so
  # violations raised while JavaScript boots reach the log before it's read.
  def wait_for_stimulus
    page.document.synchronize do
      connected = page.evaluate_script(<<~'JS')
        !!window.Stimulus && [...document.querySelectorAll("[data-controller]")].every((el) =>
          el.dataset.controller.split(/\s+/).filter(Boolean)
            .every((id) => window.Stimulus.getControllerForElementAndIdentifier(el, id)))
      JS
      raise Capybara::ExpectationNotMet, "Stimulus not booted" unless connected
    end
  end

  LOGIN_FORM = "[data-testid='operator-login-form']"

  # Signs in through the login form, whatever the previous example left in the browser. The login page
  # redirects a signed-in browser away from the form, and a browser can still be signed in although
  # the previous example's teardown cleared its cookies: every Home frame request refreshes the session
  # (SessionAuthentication#refresh_session!), so one still in flight when that example left Home sets
  # the session cookie again after the clear. So the cookies are cleared (Network.clearBrowserCookies:
  # WebDriver's delete_all_cookies only reaches the current page's, and the browser is on about:blank)
  # until the login page stays put, and the form is awaited, for a slow first render.
  # @param username [String]
  # @param password [String]
  def sign_in_through_form(username: OperatorAuthHelpers::TEST_OPERATOR_USERNAME,
                           password: OperatorAuthHelpers::TEST_OPERATOR_PASSWORD)
    3.times do |attempt|
      sleep 0.5 if attempt.positive? # let the late responses land first
      page.driver.browser.execute_cdp("Network.clearBrowserCookies")
      visit operator_login_path
      break if page.current_path == operator_login_path
    end
    expect(page).to have_css(LOGIN_FORM, wait: 10), "expected the login form, found #{page.current_path}"
    fill_in "username", with: username
    fill_in "password", with: password
    click_button "Sign in"
  end
end

# Capybara 3.40.0 (the latest release) ends ChromeDriver#reset! with the CDP command
# Storage.clearDataForOrigin and origin "*". Chrome 158 rejects that ("invalid argument: * is not
# a valid URL"), so every system example errored in its after hook, and the cookies stayed set.
# Only for that error, this clears the same data without the wildcard: every cookie, and the app
# server's origin's storage. Chrome 156 (CI in 2026-11) accepts "*", so there this never runs.
# Remove it once a Capybara release stops sending "*".
module ChromeResetWithoutWildcardOrigin
  def reset!
    super
  rescue Selenium::WebDriver::Error::InvalidArgumentError => e
    raise unless e.message.include?("* is not a valid URL")

    browser.execute_cdp("Network.clearBrowserCookies")
    server = Capybara.current_session.server
    browser.execute_cdp("Storage.clearDataForOrigin", origin: server.base_url, storageTypes: "cookies,local_storage") if server
  end
end
Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeResetWithoutWildcardOrigin)

RSpec.configure do |config|
  config.include CspConsoleHelpers, type: :system

  config.before(:each, type: :system) do
    driven_by :selenium, using: :headless_chrome, screen_size: [ 1280, 800 ] do |options|
      options.add_option("goog:loggingPrefs", { browser: "ALL" })
    end
    Operator::SessionsController.cache_store.clear # the login rate limit counts every sign-in
  end
end
