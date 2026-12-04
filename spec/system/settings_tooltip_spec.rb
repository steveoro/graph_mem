# frozen_string_literal: true

require "rails_helper"

# The Settings info tooltip in a browser (settings_tip_controller.js): hover and keyboard focus show
# it, Escape and blur hide it, a click pins it open and a second click (or a click elsewhere) closes it.
RSpec.describe "System › Settings info tooltip", type: :system do
  let(:button) { find("[data-testid='setting-tip-button-suggest_merges_mode']") }
  let(:tip) { "[data-testid='setting-tip-suggest_merges_mode']" }

  before do
    ENV["OPERATOR_USERNAME"] = OperatorAuthHelpers::TEST_OPERATOR_USERNAME
    ENV["OPERATOR_PASSWORD"] = OperatorAuthHelpers::TEST_OPERATOR_PASSWORD
    sign_in_through_form
    expect(page).to have_current_path(root_path, wait: 5)
    visit system_settings_path(tab: "embeddings")
    wait_for_stimulus
  end

  it "opens on keyboard focus, closes with Escape and on blur" do
    button.execute_script("this.focus()")
    expect(page).to have_css(tip, visible: :visible, text: "Affects merge suggestions only")
    expect(button["aria-expanded"]).to eq("true")

    button.send_keys(:escape)
    expect(page).to have_css(tip, visible: :hidden)
    expect(button["aria-expanded"]).to eq("false")

    button.execute_script("this.blur(); this.focus()")
    expect(page).to have_css(tip, visible: :visible)
    find_by_id("setting_suggest_merges_mode").click
    expect(page).to have_css(tip, visible: :hidden)
  end

  it "opens on hover, pins on click, and closes on a second click or a click elsewhere" do
    button.hover
    expect(page).to have_css(tip, visible: :visible)

    button.click
    find("h1").hover
    expect(page).to have_css(tip, visible: :visible)
    expect(button["aria-expanded"]).to eq("true")

    button.click
    expect(page).to have_css(tip, visible: :hidden)

    button.click
    expect(page).to have_css(tip, visible: :visible)
    find("h1").click
    expect(page).to have_css(tip, visible: :hidden)
  end

  it "opens above the button when it doesn't fit below inside the window, and below when it does" do
    visit system_settings_path(tab: "search")
    wait_for_stimulus
    key = "search_weight_observation_fulltext"
    last_button = find("[data-testid='setting-tip-button-#{key}']")
    last_tip = "[data-testid='setting-tip-#{key}']"
    rect = ->(selector) { page.evaluate_script("(() => { const r = document.querySelector(\"#{selector}\").getBoundingClientRect(); return [r.top, r.bottom, window.innerHeight] })()") }
    # The placement is measured against the label row, whose `position: relative` comes from the built
    # stylesheet (CI builds it before rspec): without it the tip is inline text, with nothing to place.
    styled = page.evaluate_script("getComputedStyle(document.querySelector(\"#{last_tip}\")).position === 'absolute'")
    # A local safety net: a checkout that never ran the build skips here; CI builds it, so there it is a
    # failure, and the example can't go back to skipping with a green build (Graphy, #229).
    expect(styled).to be(true), "the built Tailwind stylesheet didn't apply (CI builds it before rspec)" if ENV["CI"]
    skip "needs the built Tailwind stylesheet (RAILS_ENV=test bin/rails tailwindcss:build)" unless styled

    # At the bottom of windows of several heights (font metrics differ between machines, so one height
    # could leave a few pixels to spare by chance), the open tip is above and wholly inside the window.
    [ 560, 620, 680, 740 ].each do |height|
      page.current_window.resize_to(1280, height)
      last_button.execute_script("this.scrollIntoView({ block: 'end' })")
      last_button.click
      expect(page).to have_css("#{last_tip}.system-info__tip--above", visible: :visible)
      top, bottom, inner = rect.call(last_tip)
      expect(top).to be >= 0, "window #{height}: tip top #{top}"
      expect(bottom).to be <= inner, "window #{height}: tip bottom #{bottom} of #{inner}"
      last_button.click
      expect(page).to have_css(last_tip, visible: :hidden)
    end

    page.current_window.resize_to(1280, 2400)
    last_button.click
    expect(page).to have_css(last_tip, visible: :visible)
    expect(page).to have_no_css("#{last_tip}.system-info__tip--above")
    _top, bottom, inner = rect.call(last_tip)
    expect(bottom).to be <= inner
  ensure
    page.current_window.resize_to(1280, 800)
  end

  it "never submits the form" do
    button.click
    expect(page).to have_current_path(system_settings_path(tab: "embeddings"))
    expect(page).to have_no_css(".system-error")
  end
end
