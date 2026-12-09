# frozen_string_literal: true

require "rails_helper"

# UI-5b: the Review page in a browser (synthetic data).
RSpec.describe "Review & Fix", type: :system do
  let!(:widget) { MemoryEntity.create!(name: "SynthWidget", entity_type: "Component") }
  let!(:beta) { MemoryEntity.create!(name: "Beta Service", entity_type: "Component") }

  before do
    ENV["OPERATOR_USERNAME"] = OperatorAuthHelpers::TEST_OPERATOR_USERNAME
    ENV["OPERATOR_PASSWORD"] = OperatorAuthHelpers::TEST_OPERATOR_PASSWORD
    sign_in_through_form
    expect(page).to have_css("nav.ui-sidebar") # signed in before the first visit
  end

  def seed(*items)
    CompactionReviewService.seed_report(report_type: "compaction_review", source: "test",
                                        items: items.map { |item| item.merge(id: SecureRandom.uuid) })
  end

  it "applies a high-confidence group from its preview card, undoes it from the toast, and reaches inbox zero" do
    # Two relation types between one pair: one group of two.
    seed(*%w[depends_on relates_to].map do |type|
      { kind: "relationship_proposal", from_entity_id: widget.id, to_entity_id: beta.id, relation_type: type,
        confidence_band: "high", score: 14 }
    end)
    allow(AppSettings).to receive(:review_number).and_call_original
    allow(AppSettings).to receive(:review_number).with(:review_attention_threshold).and_return(1)

    visit review_path
    wait_for_stimulus
    click_link "Apply high-confidence"
    within("[data-testid='group-preview-card']") do
      expect(page).to have_text("Apply: 2 suggestions")
      click_button "Apply"
    end

    expect(page).to have_css("[data-testid='toast-undo']", text: "Applied 2 suggestion(s)")
    expect(MemoryRelation.where(from_entity_id: widget.id).count).to eq(2)
    within("[data-testid='toast-undo']") { click_button "Undo" }
    expect(page).to have_css(".ui-toast--notice", text: "Undone")
    expect(MemoryRelation.where(from_entity_id: widget.id)).not_to exist

    MaintenanceReportRow.update_all(status: "dismissed")
    visit review_path
    expect(page).to have_css("[data-testid='review-inbox-zero']", text: "Inbox zero")
    expect(csp_console_errors).to be_empty
  end

  it "keeps one side of a contradiction through the preview card, and Undo brings the other back" do
    kept = MemoryObservation.create!(memory_entity: widget, content: "SynthWidget supports dark mode.")
    other = MemoryObservation.create!(memory_entity: beta, content: "SynthWidget does not support dark mode.")
    row = seed({ kind: "contradiction", observation_id_1: kept.id, observation_id_2: other.id, entity_id_1: widget.id,
                 entity_id_2: beta.id, entity_name_1: "SynthWidget", entity_name_2: "Beta Service", confidence: 0.95 }).sole

    visit review_path(view: "kind")
    wait_for_stimulus
    click_link "Review"
    within("##{ActionView::RecordIdentifier.dom_id(row)}") { click_link "Choose a side" }
    within("[data-testid='contradiction-side-1']") { click_link "Keep this" }
    within("[data-testid='review-preview-card']") do
      expect(page).to have_text("Keep ##{kept.id}: ##{other.id} marked obsolete")
      click_button "Apply"
    end

    expect(page).to have_css("[data-testid='toast-undo']")
    expect(other.reload.status).to eq("obsolete")
    within("[data-testid='toast-undo']") { click_button "Undo" }
    expect(page).to have_css(".ui-toast--notice", text: "Undone")
    expect(other.reload.status).to eq("active")
    expect(csp_console_errors).to be_empty
  end
  it "clears the detail pane, the group card and the rail badge after a dismiss, without a reload (1.86.2)" do
    row = seed({ kind: "relationship_proposal", from_entity_id: widget.id, to_entity_id: beta.id, relation_type: "depends_on",
                 confidence_band: "high", score: 14 }).sole
    allow(AppSettings).to receive(:review_number).and_call_original
    allow(AppSettings).to receive(:review_number).with(:review_attention_threshold).and_return(1)

    visit review_path
    wait_for_stimulus
    expect(page).to have_css("#review-rail-count-attention", text: "1")
    page.execute_script("window.synthNoReload = true")
    click_link "Review"
    find("##{ActionView::RecordIdentifier.dom_id(row)} .review-row__open").click
    within("[data-testid='review-detail-card']") { click_button "Dismiss" }

    expect(page).to have_css("[data-testid='review-detail-done']", text: "Done. Pick the next suggestion.")
    expect(page).to have_no_css("[data-testid='review-group']")
    expect(page).to have_no_css("#review-rail-count-attention", visible: :visible)
    expect(row.reload.status).to eq("dismissed")
    expect(page.evaluate_script("window.synthNoReload")).to be(true)
    expect(csp_console_errors).to be_empty
  end

  it "keeps an open group's other rows listed after acting on one of them (1.86.2)" do
    rows = seed(*%w[depends_on relates_to].map do |type|
      { kind: "relationship_proposal", from_entity_id: widget.id, to_entity_id: beta.id, relation_type: type,
        confidence_band: "high", score: 14 }
    end)
    expect(rows.map(&:group_key).uniq.size).to eq(1)

    visit review_path(view: "kind")
    wait_for_stimulus
    click_link "Review", exact: true
    expect(page).to have_css("[data-testid='review-row']", count: 2)
    within("##{ActionView::RecordIdentifier.dom_id(rows.first)}") { click_button "Dismiss" }

    expect(page).to have_css("#toasts .ui-toast", text: "Suggestion dismissed")
    expect(page).to have_css("[data-testid='review-row']", count: 1)
    expect(page).to have_css("##{ActionView::RecordIdentifier.dom_id(rows.last)}")
    expect(page).to have_css("[data-testid='review-group']", text: "1 suggestion · ")
  end

  it "shows the new policy run on the Policies view without a reload after Run policies now (1.86.2)" do
    visit review_path(view: "policies")
    wait_for_stimulus
    expect(page).to have_text("No policy run yet.")
    page.execute_script("window.synthNoReload = true")

    click_button "Run policies now"
    expect(page).to have_css("#toasts .ui-toast", text: "the numbers update when the run finishes")
    ReviewPolicyJob.perform_now(trigger: "manual") # the enqueued job doesn't run in the test adapter

    # The rail polls every 3 s after the click (not after the 30 s idle tick).
    expect(page).to have_css("[data-testid='policy-run']", text: "manual", wait: 10)
    expect(page.evaluate_script("window.synthNoReload")).to be(true)
    expect(csp_console_errors).to be_empty
  end

  describe "keyboard" do
    it "moves with j, dismisses with d, and ignores shortcuts while typing in the search field" do
      rows = seed(*Array.new(2) do |i|
        target = MemoryEntity.create!(name: "Alpha Service #{i}", entity_type: "Component")
        { kind: "relationship_proposal", from_entity_id: widget.id, to_entity_id: target.id, relation_type: "depends_on",
          confidence_band: "high", score: 14 }
      end)

      visit review_path(view: "kind")
      wait_for_stimulus
      find("[data-testid='review-search']").send_keys("dj")
      expect(page).to have_field("q", with: "dj")
      expect(rows.map { |row| row.reload.status }).to eq(%w[active active])

      # Open the first group: items are then [group 1, its row, group 2]; j j focuses the row.
      click_link "Review", match: :first, exact: true
      expect(page).to have_css("[data-testid='review-row']")
      find("body").send_keys("j", "j")
      expect(page).to have_css("[data-testid='review-row'].review-item--focused")
      find("body").send_keys("d")
      expect(page).to have_css("#toasts .ui-toast", text: "Suggestion dismissed")
      expect(MaintenanceReportRow.where(status: "dismissed").count).to eq(1)
    end

    it "does nothing behind the open \"?\" help (Graphy #239)" do
      row = seed({ kind: "relationship_proposal", from_entity_id: widget.id, to_entity_id: beta.id, relation_type: "depends_on",
                   confidence_band: "high", score: 14 }).sole

      visit review_path(view: "kind")
      wait_for_stimulus
      click_link "Review", match: :first, exact: true
      expect(page).to have_css("[data-testid='review-row']")
      find("body").send_keys("j", "j")
      expect(page).to have_css("[data-testid='review-row'].review-item--focused")

      # ChromeDriver sends "?" as Shift + "_", so the keys are dispatched as a real keyboard's keydown. What
      # they would do is read in the same script: an action submits its form or clicks its link at once,
      # and x selects the row at once, before any response could remove it.
      effects = page.evaluate_script(<<~JS)
        (() => {
          const fired = []
          document.addEventListener("submit", () => fired.push("submit"), true)
          document.addEventListener("click", () => fired.push("click"), true)
          for (const key of ["?", "d", "s", "x"]) {
            document.activeElement.dispatchEvent(new KeyboardEvent("keydown", { key, bubbles: true }))
          }
          const row = document.querySelector("[data-testid='review-row']")
          return { fired, open: Boolean(document.querySelector("dialog#shortcuts-help[open]")),
                   selected: row.getAttribute("aria-selected") }
        })()
      JS

      expect(effects).to eq("fired" => [], "open" => true, "selected" => nil)
      expect(row.reload.status).to eq("active")
    end

    it "opens the contradiction preview card with 1, without applying" do
      kept = MemoryObservation.create!(memory_entity: widget, content: "SynthWidget supports dark mode.")
      other = MemoryObservation.create!(memory_entity: beta, content: "SynthWidget does not support dark mode.")
      row = seed({ kind: "contradiction", observation_id_1: kept.id, observation_id_2: other.id, confidence: 0.95 }).sole

      visit review_path(view: "kind")
      wait_for_stimulus
      click_link "Review"
      within("##{ActionView::RecordIdentifier.dom_id(row)}") { click_link "Choose a side" }
      expect(page).to have_css("[data-testid='contradiction-sides']")
      find("body").send_keys("1")

      expect(page).to have_css("[data-testid='review-preview-card']", text: "Keep ##{kept.id}")
      expect([ kept.reload.status, other.reload.status ]).to eq(%w[active active])
    end

    it "lets Enter press a focused button instead of opening the selected row" do
      row = seed({ kind: "relationship_proposal", from_entity_id: widget.id, to_entity_id: beta.id, relation_type: "depends_on",
                   confidence_band: "high", score: 14 }).sole

      visit review_path(view: "kind")
      wait_for_stimulus
      click_link "Review", match: :first, exact: true
      within("[data-testid='review-row']") { find_button("Snooze").send_keys(:enter) }

      expect(page).to have_css("#toasts .ui-toast", text: "snoozed")
      expect(row.reload.status).to eq("ignored")
    end
  end
end
