# frozen_string_literal: true

require "rails_helper"

# System › Graph stats in a browser: it renders under the Content Security Policy (no inline script or
# style it would trip) and its sidebar entry is the current one.
RSpec.describe "System › Graph stats", type: :system do
  before do
    ENV["OPERATOR_USERNAME"] = OperatorAuthHelpers::TEST_OPERATOR_USERNAME
    ENV["OPERATOR_PASSWORD"] = OperatorAuthHelpers::TEST_OPERATOR_PASSWORD
    sign_in_through_form
    expect(page).to have_current_path(root_path, wait: 5)
  end

  it "renders without CSP errors, with its sidebar entry current" do
    project = MemoryEntity.create!(name: "SynthProject", entity_type: "Project")
    MemoryObservation.create!(memory_entity: project, content: "SynthFact one")

    visit system_stats_path
    wait_for_stimulus

    expect(page).to have_css("[data-testid='graph-stats']")
    expect(page).to have_css("[data-testid='stats-totals']")
    expect(find("[data-testid='nav-system-stats']")["aria-current"]).to eq("page")
    expect(csp_console_errors).to be_empty
  end
end
