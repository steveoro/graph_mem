# frozen_string_literal: true

require "rails_helper"

# The Settings info tooltip (Decision N3 of docs/plans/mariadb-vector-search-plan.md): a field with a
# `system.settings.fields.<key>.tooltip` text gets an info button after its label, linked to the tip
# by aria-describedby; every other field renders as before. And the first field that has one,
# vector_search_mode (1.98.0, search only).
RSpec.describe "System › Settings info tooltips", type: :request do
  before { sign_in_operator }

  after { AppSettings.where(var: "vector_search_mode").delete_all }

  def embeddings_tab
    get system_settings_path(tab: "embeddings")
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def tooltip?(field) = I18n.exists?("system.settings.fields.#{field.key}.tooltip")

  it "renders vector_search_mode's info button and its tip, linked by aria-describedby" do
    doc = embeddings_tab
    field = doc.at_css("[data-testid='field-vector_search_mode']")
    label, info = field.at_css(".system-field__label").element_children
    button = info.at_css("button")

    expect(label.name).to eq("label")
    expect(label["for"]).to eq("setting_vector_search_mode")
    expect(info["data-controller"]).to eq("settings-tip")
    expect(button.text).to eq("i")
    expect(button.attributes.transform_values(&:value)).to include(
      "type" => "button", "aria-label" => "About: Search: vector lookup mode",
      "aria-describedby" => "setting_vector_search_mode_tip", "aria-expanded" => "false"
    )
    tip = field.at_css("#setting_vector_search_mode_tip")
    expect(tip.attributes.transform_values(&:value)).to include("role" => "tooltip", "hidden" => "hidden")
    expect(tip.text).to eq(I18n.t("system.settings.fields.vector_search_mode.tooltip"))
    expect(tip.text).to include("Affects search only, not merge suggestions")
    expect(field.at_css("#setting_vector_search_mode_help").text).to eq("Search only. exact (default) or ann; see the info icon.")
    expect(field.at_css("select#setting_vector_search_mode").css("option").map { |option| option["value"] }).to eq([ "", "exact", "ann" ])
  end

  it "renders a button and a tip for every field with a tooltip text, and none for the others" do
    SettingsSchema.groups(page: :settings).each do |group|
      get system_settings_path(tab: group.key)
      doc = Nokogiri::HTML(response.body)
      group.fields.each do |field|
        node = doc.at_css("[data-testid='field-#{field.key}']")
        if tooltip?(field)
          expect(node.css("button.system-info__button[aria-describedby='setting_#{field.key}_tip']").size).to eq(1), field.key
          expect(node.css("[role='tooltip'][hidden]").size).to eq(1), field.key
        else
          expect(node.css(".system-info, .system-field__label, [role='tooltip']")).to be_empty, field.key
        end
      end
    end
    expect(SettingsSchema.groups.flat_map(&:fields).select { |field| tooltip?(field) }.map(&:key)).to include("vector_search_mode")
  end

  it "never submits the form from the info button" do
    button = embeddings_tab.at_css("[data-testid='setting-tip-button-vector_search_mode']")
    expect(button["type"]).to eq("button")
    expect(button.ancestors("form")).to be_present
  end

  describe "saving vector_search_mode" do
    def save(value)
      patch system_settings_path, params: { tab: "embeddings", settings: { vector_search_mode: value } }
    end

    it "stores ann, then exact; the blank option stores exact" do
      save("ann")
      expect(response).to redirect_to(system_settings_path(tab: "embeddings"))
      expect(AppSettings.vector_search_ann?).to be(true)

      save("")
      expect(response).to redirect_to(system_settings_path(tab: "embeddings"))
      expect(AppSettings.uncached_string("vector_search_mode")).to eq("exact")
      expect(AppSettings.vector_search_ann?).to be(false)
    end

    it "refuses any other value and saves nothing" do
      save("fast")

      expect(response).to have_http_status(:unprocessable_content)
      error = Nokogiri::HTML(response.body).at_css("[data-testid='setting-error-vector_search_mode']")
      expect(error.text).to eq("Vector lookup mode must be exact or ann.")
      expect(AppSettings.where(var: "vector_search_mode")).to be_empty
    end
  end
end
