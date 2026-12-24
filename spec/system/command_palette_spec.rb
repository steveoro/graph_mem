# frozen_string_literal: true

require "rails_helper"

# The command palette (Ctrl+K, Cmd+K) in a browser: the sidebar's pages, saved searches, then entities by name.
# It only opens pages. Synthetic data.
RSpec.describe "Command palette", type: :system do
  let!(:alpha) { MemoryEntity.create!(name: "Alpha Service", entity_type: "Project") }
  let!(:widget) { MemoryEntity.create!(name: "SynthWidget", entity_type: "Component") }

  before do
    MemoryRelation.create!(from_entity: widget, to_entity: alpha, relation_type: "part_of")
    SavedSearch.create!(name: "Synth components", search: { q: "synth", types: [ "Component" ] })
    ENV["OPERATOR_USERNAME"] = OperatorAuthHelpers::TEST_OPERATOR_USERNAME
    ENV["OPERATOR_PASSWORD"] = OperatorAuthHelpers::TEST_OPERATOR_PASSWORD
  end

  def press(key, **flags)
    page.execute_script(<<~JS, key, flags)
      const [key, flags] = arguments;
      document.activeElement.dispatchEvent(new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true, ...flags }));
    JS
  end

  def open_palette(**flags)
    press("k", **(flags.presence || { ctrlKey: true }))
    expect(page).to have_css("dialog[data-testid='palette'][open]")
  end

  def options = all("[data-testid='palette-option']").map { |option| option.find(".palette__label").text }
  def active = find("[data-testid='palette-option'][aria-selected='true'] .palette__label").text

  context "as the operator" do
    before do
      sign_in_through_form
      expect(page).to have_current_path(root_path, wait: 5)
      wait_for_stimulus
    end

    it "opens a page of the sidebar with the keyboard, and Esc closes it" do
      open_palette
      expect(page).to have_css("[data-testid='palette-option']", text: "Synth components")
      expect(options).to eq(all(".ui-sidebar__link .ui-sidebar__label", visible: :all).map { |label| label.text(:all) } + [ "Synth components" ])
      expect(active).to eq("Home")
      expect(evaluate_script("document.activeElement.getAttribute('aria-activedescendant') === document.querySelector(\"[data-testid='palette-option'][aria-selected='true']\").id")).to be(true)

      find("[data-testid='palette-input']").send_keys("scan")
      expect(page).to have_no_css("[data-testid='palette-option']", text: "Home")
      expect(options).to eq([ "Scan review", "Scans" ])
      find("[data-testid='palette-input']").send_keys(:down)
      expect(active).to eq("Scans")
      find("[data-testid='palette-input']").send_keys(:down)
      expect(active).to eq("Scan review")
      find("[data-testid='palette-input']").send_keys(:up, :enter)

      expect(page).to have_current_path(projects_scans_path)
      expect(page).to have_no_css("dialog[open]")

      wait_for_stimulus
      open_palette(metaKey: true)
      expect(find("[data-testid='palette-input']").value).to eq("")
      find("[data-testid='palette-input']").send_keys(:escape)
      expect(page).to have_no_css("dialog[open]")
      expect(csp_console_errors).to be_empty
    end

    it "opens a saved search, and an entity by a part of its name" do
      open_palette
      find("[data-testid='palette-input']").send_keys("components")
      expect(page).to have_css("[data-testid='palette-option']", count: 1, text: "Synth components")
      find("[data-testid='palette-input']").send_keys(:enter)
      expect(page).to have_current_path(search_path(q: "synth", types: [ "Component" ]))

      wait_for_stimulus
      open_palette
      find("[data-testid='palette-input']").send_keys("synthwid")
      find("[data-testid='palette-option']", text: "SynthWidget").click
      expect(page).to have_current_path(explore_path(entity_id: widget.id))
      wait_for_nodes(2)
      expect(csp_console_errors).to be_empty
    end

    it "opens from a field too, shows only the latest query's entities, and says when nothing matches" do
      find("#home-search-q").send_keys("half a query")
      open_palette
      field = find("[data-testid='palette-input']")
      field.send_keys("synthwid")
      expect(page).to have_css("[data-testid='palette-option']", text: "SynthWidget")
      field.send_keys("zzz")
      expect(page).to have_css("[data-testid='palette-status']", text: "Nothing matches.")
      expect(page).to have_no_css("[data-testid='palette-option']")
    end

    # Each answer waits until the test lets it through, with the status given.
    def hold_answers
      execute_script(<<~JS)
        const real = window.fetch
        window.release = {}
        window.fetch = (url, options) => {
          const name = ["/saved_searches", "/search.json"].find((path) => String(url).includes(path))
          if (!name) return real(url, options)
          return new Promise((resolve) => {
            window.release[name] = (status) => resolve(status === 200 ? real(url, options) : new Response("", { status }))
          })
        }
      JS
    end

    def release(path, status: 200)
      page.document.synchronize { raise Capybara::ElementNotFound, path unless evaluate_script("arguments[0] in window.release", path) }
      execute_script("window.release[arguments[0]](arguments[1])", path, status)
    end

    it "keeps saying that it searches when the saved searches arrive during a search" do
      hold_answers
      open_palette
      find("[data-testid='palette-input']").send_keys("synth")
      expect(page).to have_css("[data-testid='palette-status']", text: "Searching entities…")

      release("/saved_searches")
      expect(page).to have_css("[data-testid='palette-option']", text: "Synth components")
      expect(find("[data-testid='palette-status']").text).to eq("Searching entities…")

      release("/search.json")
      expect(page).to have_css("[data-testid='palette-option']", text: "SynthWidget")
      expect(page).to have_no_css("[data-testid='palette-status']", text: /./)
    end

    it "says that the entities couldn't be searched, also once the saved searches arrive" do
      hold_answers
      open_palette
      find("[data-testid='palette-input']").send_keys("synth")
      release("/search.json", status: 429)
      expect(page).to have_css("[data-testid='palette-status']", text: "Entities couldn't be searched.")

      release("/saved_searches")
      expect(page).to have_css("[data-testid='palette-option']", text: "Synth components")
      expect(find("[data-testid='palette-status']").text).to start_with("Entities couldn't be searched.")
    end

    it "shows an entity's name as text" do
      MemoryEntity.create!(name: "Synth<img src=x onerror=alert(1)>", entity_type: "Component")
      open_palette
      find("[data-testid='palette-input']").send_keys("onerror")

      expect(page).to have_css("[data-testid='palette-option'] .palette__label", text: "Synth<img src=x onerror=alert(1)>", exact_text: true)
      expect(page).to have_no_css("[data-testid='palette'] img")
    end

    it "leaves the keyboard to another open dialog" do
      press("?")
      expect(page).to have_css("dialog#shortcuts-help[open]", text: "Ctrl+K / ⌘K")
      press("k", ctrlKey: true)
      expect(page).to have_no_css("dialog[data-testid='palette'][open]")
    end
  end

  it "offers a guest the pages a guest can open" do
    enable_guest!
    sign_in_through_form(username: GraphMem::GuestCredentials.current.username, password: OperatorAuthHelpers::TEST_GUEST_PASSWORD)
    expect(page).to have_current_path(search_path, wait: 5)
    wait_for_stimulus
    open_palette

    expect(page).to have_css("[data-testid='palette-option']", text: "Synth components")
    expect(options).to eq([ "Search", "Explore", "Synth components" ])
  end
end
