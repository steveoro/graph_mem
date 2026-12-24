# frozen_string_literal: true

require "rails_helper"

# The app-wide "?" keyboard help (shortcuts_controller.js, ui/_shortcuts): one native dialog,
# rendered from the locale, with a section per page. Synthetic data; enforced CSP, no violations.
RSpec.describe "Keyboard help", type: :system do
  let!(:widget) { MemoryEntity.create!(name: "SynthWidget", entity_type: "Component") }

  before do
    ENV["OPERATOR_USERNAME"] = OperatorAuthHelpers::TEST_OPERATOR_USERNAME
    ENV["OPERATOR_PASSWORD"] = OperatorAuthHelpers::TEST_OPERATOR_PASSWORD
    sign_in_through_form
    expect(page).to have_css("nav.ui-sidebar")
  end

  # ChromeDriver sends "?" as Shift + "_"; a real keyboard's keydown carries key "?".
  def press(key, selector: "body", **flags)
    page.execute_script(<<~JS, selector, key, flags)
      const [selector, key, flags] = arguments;
      document.querySelector(selector).dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, ...flags }));
    JS
  end

  def section_titles = all("[data-testid='shortcuts-section'] h3", visible: :all).map { |heading| heading.text(:all) }

  it "opens on Home with the Home section, and Esc closes it" do
    visit root_path
    wait_for_stimulus
    expect(page).to have_no_css("dialog[open]")

    press("?")

    expect(page).to have_css("dialog#shortcuts-help[open]", text: "Keyboard shortcuts")
    expect(page).to have_css("dialog[aria-labelledby='shortcuts-title'] h2#shortcuts-title")
    expect(section_titles).to eq(%w[Everywhere Home])
    within("dialog#shortcuts-help") { expect(page).to have_css("kbd", text: "/") }

    find("body").send_keys(:escape)
    expect(page).to have_no_css("dialog[open]")
    expect(csp_console_errors).to be_empty
  end

  it "opens on Search with the Search section and gives focus back on close" do
    visit search_path(q: "synth")
    wait_for_stimulus
    page.execute_script("document.querySelector(\"[data-testid='search-result-link']\").focus()")
    focused = page.evaluate_script("document.activeElement.outerHTML")
    expect(focused).to include("search-result-link")

    press("?", selector: "main")
    expect(page).to have_css("dialog#shortcuts-help[open]")
    expect(section_titles).to eq(%w[Everywhere Search])

    find("[data-testid='shortcuts-close']").click
    expect(page).to have_no_css("dialog[open]")
    expect(page.evaluate_script("document.activeElement.outerHTML")).to eq(focused)
    expect(csp_console_errors).to be_empty
  end

  it "opens on Review with Review's keys, and the old help is gone" do
    visit review_path
    wait_for_stimulus

    press("?")

    expect(page).to have_css("dialog#shortcuts-help[open]")
    expect(section_titles).to eq(%w[Everywhere Review])
    within("dialog#shortcuts-help") do
      expect(page).to have_css("dt kbd", text: "j / k")
      expect(page).to have_css("dd", text: "Keep the first / second side of a contradiction")
    end
    expect(page).to have_no_css("dialog#review-keys-help", visible: :all)
    expect(page.all("dialog", visible: :all).map { |dialog| dialog[:id] }).to eq(%w[shortcuts-help palette])

    find("body").send_keys(:escape)
    expect(page).to have_no_css("dialog[open]")
    expect(csp_console_errors).to be_empty
  end

  it "ignores a ? typed into a field and any modifier but Shift" do
    visit search_path
    wait_for_stimulus

    press("?", selector: "#search-q")
    press("?", ctrlKey: true)
    press("?", metaKey: true)
    press("?", altKey: true)
    press("/")
    expect(page).to have_no_css("dialog[open]")

    press("?", shiftKey: true)
    expect(page).to have_css("dialog#shortcuts-help[open]")
  end

  it "does not open a second dialog while one is open" do
    visit search_path
    wait_for_stimulus
    press("?")
    expect(page).to have_css("dialog#shortcuts-help[open]")

    press("?") # already open: no second showModal (that would raise)
    expect(page).to have_css("dialog[open]", count: 1)
    expect(csp_console_errors).to be_empty
  end

  it "opens for a guest on Search" do
    enable_guest!
    sign_in_through_form(username: "guest", password: OperatorAuthHelpers::TEST_GUEST_PASSWORD)
    # Signed in only once the login lands on Search; a visit before that could reach the login page.
    expect(page).to have_current_path(search_path, wait: 5)
    visit search_path
    wait_for_stimulus

    press("?")

    expect(page).to have_css("dialog#shortcuts-help[open]")
    expect(section_titles).to eq(%w[Everywhere Search])
    expect(csp_console_errors).to be_empty
  end
end
