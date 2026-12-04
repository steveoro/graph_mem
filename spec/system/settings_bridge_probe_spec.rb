# frozen_string_literal: true

require "rails_helper"

# Settings › Summaries › Host bridge › "Check now" in a browser. Turbo submits the form with fetch and
# refuses a 200 page in answer ("Form responses must redirect to another location"), so the request
# spec's 200 HTML never reached the page: the action answers Turbo with a stream that replaces the block.
RSpec.describe "System › Settings › Host bridge, Check now", type: :system do
  let(:health) do
    { bridge_version: "1.0.0",
      profiles: { devin: { cli_ok: true, cli_version: "0.0.9 (Zq7 CLI)", missing_flags: [],
                           gate: { result: "PASS", passed_on: "2026-11-04", cli_version: "0.0.9 (Zq7 CLI)" },
                           gate_ok: true, tripped: false, reason: nil } } }
  end

  before do
    ENV["OPERATOR_USERNAME"] = OperatorAuthHelpers::TEST_OPERATOR_USERNAME
    ENV["OPERATOR_PASSWORD"] = OperatorAuthHelpers::TEST_OPERATOR_PASSWORD
    start_bridge_stub { [ 200, health ] }
    sign_in_through_form
    expect(page).to have_current_path(root_path, wait: 5)
    visit system_settings_path(tab: "summaries")
    wait_for_stimulus
  end

  it "shows what the bridge said in place, on the same page, with no console error" do
    block = find("[data-testid='settings-bridge-probe']")
    expect(block).to have_css("[data-testid='bridge-probe-status']", text: "Not checked yet")
    page.driver.browser.logs.get(:browser) # read and clear what loading the page logged

    block.click_button("Check now")

    expect(page).to have_css("[data-testid='bridge-probe-status']", text: "Reachable (bridge 1.0.0)")
    expect(page).to have_css("[data-testid='bridge-probe-profile-devin']", text: "devin: CLI found (0.0.9 (Zq7 CLI))")
    expect(page).to have_css("[data-testid='bridge-probe-check']") # the button is back, for another check
    expect(page).to have_current_path(system_settings_path(tab: "summaries"))
    errors = page.driver.browser.logs.get(:browser).select { |entry| entry.level == "SEVERE" }.map(&:message)
    expect(errors).to be_empty
  end
end
