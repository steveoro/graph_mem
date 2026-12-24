# frozen_string_literal: true

require "rails_helper"

# The "?" keyboard help is rendered by the layout from the locale: every page gets "Everywhere",
# the pages that declare shortcuts get their own section, and the login page (auth layout) has none.
RSpec.describe "Keyboard help overlay", type: :request do
  def html = Nokogiri::HTML(response.body)
  def titles = html.css("dialog#shortcuts-help [data-testid='shortcuts-section'] h3").map(&:text)
  def keys_of(title)
    html.css("dialog#shortcuts-help [data-testid='shortcuts-section']").find { |section| section.at_css("h3").text == title }
        .css("dt").map { |term| term.text.strip }
  end

  context "as the operator" do
    before { sign_in_operator }

    it "renders one dialog on the body controller, labelled by its heading" do
      get search_path

      expect(html.at_css("body")["data-controller"]).to eq("shortcuts")
      expect(html.at_css("body")["data-action"]).to eq("keydown@window->shortcuts#open")
      dialog = html.at_css("dialog#shortcuts-help")
      expect(dialog["aria-labelledby"]).to eq("shortcuts-title")
      expect(dialog.at_css("h2#shortcuts-title").text).to eq("Keyboard shortcuts")
      expect(dialog.at_css("[data-action='shortcuts#close']")).to be_present
      expect(html.css("dialog#shortcuts-help").size).to eq(1)
      expect(response.body).not_to include("review-keys-help")
    end

    it "lists Everywhere, including the sidebar's Esc, and each page's own section" do
      { root_path => %w[Everywhere Home], search_path => %w[Everywhere Search], explore_path => %w[Everywhere Explore],
        review_path => %w[Everywhere Review] }.each do |path, expected|
        get path

        expect(response).to have_http_status(:ok), path
        expect(titles).to eq(expected), path
        expect(keys_of("Everywhere")).to eq([ "?", "Ctrl+K / ⌘K", "Esc", "Esc" ]), path
      end
    end

    it "lists Review's keys: j / k, Enter, a, d, s, e, r, x, /, 1 / 2" do
      get review_path

      expect(keys_of("Review")).to eq([ "j / k", "Enter", "a", "d", "s", "e", "r", "x", "/", "1 / 2" ])
    end

    it "lists only Everywhere on a page that declares nothing" do
      get system_activity_path

      expect(titles).to eq(%w[Everywhere])
    end
  end

  it "shows a guest Everywhere (with the sidebar's Esc) and the Search section" do
    enable_guest!
    sign_in_guest

    get search_path

    expect(titles).to eq(%w[Everywhere Search])
    expect(keys_of("Everywhere")).to eq([ "?", "Ctrl+K / ⌘K", "Esc", "Esc" ])
  end

  it "has no overlay on the login page" do
    get operator_login_path

    expect(html.at_css("dialog#shortcuts-help")).to be_nil
    expect(html.at_css("body")["data-controller"]).to be_nil
  end
end
