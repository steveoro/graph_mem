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

  it "never submits the form" do
    button.click
    expect(page).to have_current_path(system_settings_path(tab: "embeddings"))
    expect(page).to have_no_css(".system-error")
  end
end
