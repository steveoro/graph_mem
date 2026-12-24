# frozen_string_literal: true

require "rails_helper"

# The theme switch in the sidebar (System, Light, Dark), kept in the browser's localStorage. Colors are
# read from the page, against the tokens' values in app/assets/tailwind/application.css.
RSpec.describe "Theme", type: :system do
  let!(:alpha) { MemoryEntity.create!(name: "Alpha Service", entity_type: "Project") }
  let!(:widget) { MemoryEntity.create!(name: "SynthWidget", entity_type: "Component") }

  before do
    MemoryRelation.create!(from_entity: widget, to_entity: alpha, relation_type: "part_of")
    ENV["OPERATOR_USERNAME"] = OperatorAuthHelpers::TEST_OPERATOR_USERNAME
    ENV["OPERATOR_PASSWORD"] = OperatorAuthHelpers::TEST_OPERATOR_PASSWORD
    system_theme("light")
  end

  # The browser outlives the example.
  after { page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: []) }

  def system_theme(scheme)
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-color-scheme", value: scheme } ])
  end

  # @return [Symbol] :light or :dark, from the page's own background
  def page_theme
    channels = evaluate_script("getComputedStyle(document.body).backgroundColor").scan(/\d+/).first(3).map(&:to_i)
    channels.sum > 382 ? :light : :dark
  end

  def choose_theme(name) = choose("theme-#{name}", allow_label_click: true)

  def expect_theme(theme)
    page.document.synchronize { page_theme == theme || raise(Capybara::ExpectationNotMet, "the page is #{page_theme}, not #{theme}") }
  end

  it "follows the system on the sign-in page, and in the app until a theme is chosen" do
    visit operator_login_path
    expect_theme(:light)
    system_theme("dark")
    expect_theme(:dark)

    sign_in_through_form
    expect(page).to have_current_path(root_path, wait: 5)
    expect(find("[data-testid='theme-system']", visible: :all)).to be_checked
    expect_theme(:dark)
    system_theme("light")
    expect_theme(:light)
  end

  it "keeps the chosen theme over the system's, on the next page and after a reload" do
    sign_in_through_form
    expect(page).to have_current_path(root_path, wait: 5)
    choose_theme("dark")
    expect_theme(:dark)

    click_link "Search"
    expect(page).to have_current_path(search_path)
    expect_theme(:dark)
    expect(find("[data-testid='theme-dark']", visible: :all)).to be_checked

    visit search_path
    expect_theme(:dark)
    # Set in the head, before the first stylesheet: the page never paints in the other theme.
    head = evaluate_script("[...document.head.children].map(el => el.matches('script:not([src]):not([type])') ? 'theme' : el.matches('link[rel=stylesheet]') ? 'css' : null).filter(Boolean)")
    expect(head.first).to eq("theme")

    system_theme("dark")
    choose_theme("light")
    expect_theme(:light)

    choose_theme("system")
    expect_theme(:dark)
    expect(evaluate_script("localStorage.length")).to eq(0)
    expect(csp_console_errors).to be_empty
  end

  # The sign-in page has no switch, so it doesn't follow another tab; Turbo then keeps <html> as it was.
  it "shows a theme another tab chose while this one was on the sign-in page, once signed in" do
    sign_in_through_form
    expect(page).to have_current_path(root_path, wait: 5)
    wait_for_stimulus
    find("[data-testid='btn-operator-logout']").click
    expect(page).to have_css(CspConsoleHelpers::LOGIN_FORM)
    execute_script("localStorage.setItem('graph_mem.theme', 'dark')")

    fill_in "username", with: OperatorAuthHelpers::TEST_OPERATOR_USERNAME
    fill_in "password", with: OperatorAuthHelpers::TEST_OPERATOR_PASSWORD
    click_button "Sign in"
    expect(page).to have_css("[data-testid='theme-switch']")

    expect_theme(:dark)
    expect(find("[data-testid='theme-dark']", visible: :all)).to be_checked
  end

  it "draws the logo for the page's theme, not the system's" do
    sign_in_through_form
    expect(page).to have_current_path(root_path, wait: 5)
    # logo.svg has its own prefers-color-scheme rule, and the browser hands it the page's color-scheme.
    # On a fixed background, only the logo's own colors can change the picture.
    execute_script("document.querySelector('.ui-sidebar').style.background = '#888'")
    box = evaluate_script("document.querySelector('[data-testid=brand-logo]').getBoundingClientRect().toJSON()").slice("x", "y", "width", "height")
    picture = lambda do
      execute_script("document.querySelector('.ui-sidebar').scrollTop = 0") # using the switch scrolls to it
      page.driver.browser.execute_cdp("Page.captureScreenshot", format: "png", clip: { **box.symbolize_keys, scale: 1 })["data"]
    end
    light = picture.call
    expect(picture.call).to eq(light)

    choose_theme("dark")
    expect_theme(:dark)
    dark = picture.call
    expect(dark).not_to eq(light)

    system_theme("dark")
    choose_theme("light")
    expect_theme(:light)
    expect(picture.call).to eq(light)
  end

  it "changes the other open tabs too" do
    sign_in_through_form
    expect(page).to have_current_path(root_path, wait: 5)
    wait_for_stimulus
    other = open_new_window
    within_window(other) do
      visit search_path
      wait_for_stimulus
      choose_theme("dark")
      expect_theme(:dark)
    end

    expect_theme(:dark)
    expect(find("[data-testid='theme-dark']", visible: :all)).to be_checked
  ensure
    other&.close
  end

  it "draws Explore's canvas in the page's theme, and again when it changes" do
    sign_in_through_form
    expect(page).to have_current_path(root_path, wait: 5)
    visit explore_path(scope: "full")
    wait_for_nodes(2)
    label = -> { evaluate_script(explore_js("ctrl.cy.edges()[0].style('color')")) }
    fill = ->(id) { evaluate_script(explore_js("ctrl.cy.getElementById(#{id.to_s.to_json}).style('background-color')")) }
    light = [ label.call, fill.call(alpha.id), fill.call(widget.id) ]
    execute_script(explore_js("ctrl.cy.getElementById(#{widget.id.to_s.to_json}).style('display', 'none')"))

    choose_theme("dark")
    page.document.synchronize { label.call != light.first || raise(Capybara::ExpectationNotMet, "the canvas kept its colors") }
    dark = [ label.call, fill.call(alpha.id), fill.call(widget.id) ]

    expect(light.zip(dark)).to all(satisfy { |before, after| before != after })
    expect(evaluate_script(explore_js("ctrl.cy.getElementById(#{widget.id.to_s.to_json}).style('display')"))).to eq("none")

    system_theme("dark")
    choose_theme("system")
    expect(label.call).to eq(dark.first)
    system_theme("light")
    page.document.synchronize { label.call == light.first || raise(Capybara::ExpectationNotMet, "the canvas didn't follow the system") }
  end
end
