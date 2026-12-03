# frozen_string_literal: true

require "rails_helper"

# The Settings info tooltip (Decision N3 of docs/plans/mariadb-vector-search-plan.md): a field with a
# `system.settings.fields.<key>.tooltip` text gets an info button after its label, linked to the tip
# by aria-describedby; every other field renders as before. And the first fields that have one,
# suggest_merges_mode and suggest_merges_time_budget_seconds (1.98.0, merge suggestions only).
RSpec.describe "System › Settings info tooltips", type: :request do
  before { sign_in_operator }

  after { AppSettings.where(var: %w[suggest_merges_mode suggest_merges_time_budget_seconds]).delete_all }

  def embeddings_tab
    get system_settings_path(tab: "embeddings")
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def tooltip?(field) = I18n.exists?("system.settings.fields.#{field.key}.tooltip")

  def save(values)
    patch system_settings_path, params: { tab: "embeddings", settings: values }
  end

  it "renders suggest_merges_mode's info button and its tip, linked by aria-describedby" do
    doc = embeddings_tab
    field = doc.at_css("[data-testid='field-suggest_merges_mode']")
    label, info = field.at_css(".system-field__label").element_children
    button = info.at_css("button")

    expect(label.name).to eq("label")
    expect(label["for"]).to eq("setting_suggest_merges_mode")
    expect(info["data-controller"]).to eq("settings-tip")
    expect(button.text).to eq("i")
    expect(button.attributes.transform_values(&:value)).to include(
      "type" => "button", "aria-label" => "About: Merge suggestions: vector lookup mode",
      "aria-describedby" => "setting_suggest_merges_mode_tip", "aria-expanded" => "false"
    )
    tip = field.at_css("#setting_suggest_merges_mode_tip")
    expect(tip.attributes.transform_values(&:value)).to include("role" => "tooltip", "hidden" => "hidden")
    expect(tip.text).to eq(I18n.t("system.settings.fields.suggest_merges_mode.tooltip"))
    expect(tip.text).to include("Affects merge suggestions only, not search", "bin/rails graph_mem:vector_recall MERGE=1",
                               "at least 0.8 with no probe below 0.5")
    expect(field.at_css("#setting_suggest_merges_mode_help").text).to eq(I18n.t("system.settings.fields.suggest_merges_mode.description"))
    expect(field.at_css("select#setting_suggest_merges_mode").css("option").map { |option| option["value"] }).to eq([ "", "exact", "ann" ])
  end

  it "renders the time budget's tip, its help and its accepted range" do
    field = embeddings_tab.at_css("[data-testid='field-suggest_merges_time_budget_seconds']")

    expect(field.at_css("button.system-info__button")["aria-label"]).to eq("About: Merge suggestions: time budget (seconds)")
    expect(field.at_css("#setting_suggest_merges_time_budget_seconds_tip").text)
      .to eq(I18n.t("system.settings.fields.suggest_merges_time_budget_seconds.tooltip"))
    expect(field.at_css("#setting_suggest_merges_time_budget_seconds_help").text).to eq("Merge suggestions only. Default 30.")
    expect(field.at_css("[data-testid='setting-range-suggest_merges_time_budget_seconds']").text).to include("1", "600")
  end

  it "places the two fields last in the Embeddings tab, the mode first" do
    keys = embeddings_tab.css("[data-testid^='field-']").map { |node| node["data-testid"].delete_prefix("field-") }

    expect(keys.last(2)).to eq(%w[suggest_merges_mode suggest_merges_time_budget_seconds])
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
    expect(SettingsSchema.groups.flat_map(&:fields).select { |field| tooltip?(field) }.map(&:key))
      .to eq(%w[suggest_merges_mode suggest_merges_time_budget_seconds])
  end

  it "never submits the form from the info button" do
    button = embeddings_tab.at_css("[data-testid='setting-tip-button-suggest_merges_mode']")
    expect(button["type"]).to eq("button")
    expect(button.ancestors("form")).to be_present
  end

  describe "saving suggest_merges_mode" do
    it "stores ann, then exact; the blank option stores exact" do
      save(suggest_merges_mode: "ann")
      expect(response).to redirect_to(system_settings_path(tab: "embeddings"))
      expect(AppSettings.suggest_merges_ann?).to be(true)

      save(suggest_merges_mode: "")
      expect(response).to redirect_to(system_settings_path(tab: "embeddings"))
      expect(AppSettings.uncached_string("suggest_merges_mode")).to eq("exact")
      expect(AppSettings.suggest_merges_ann?).to be(false)
    end

    it "refuses any other value and saves nothing" do
      save(suggest_merges_mode: "fast")

      expect(response).to have_http_status(:unprocessable_content)
      error = Nokogiri::HTML(response.body).at_css("[data-testid='setting-error-suggest_merges_mode']")
      expect(error.text).to eq("Vector lookup mode must be exact or ann.")
      expect(AppSettings.where(var: "suggest_merges_mode")).to be_empty
    end
  end

  describe "saving suggest_merges_time_budget_seconds" do
    it "stores a value from 1 to 600" do
      save(suggest_merges_time_budget_seconds: "120")

      expect(response).to redirect_to(system_settings_path(tab: "embeddings"))
      expect(AppSettings.suggest_merges_budget_seconds).to eq(120)
    end

    it "refuses 0 and 601, and saves nothing" do
      %w[0 601].each do |value|
        save(suggest_merges_time_budget_seconds: value)

        expect(response).to have_http_status(:unprocessable_content)
        expect(Nokogiri::HTML(response.body).at_css("[data-testid='setting-error-suggest_merges_time_budget_seconds']")).to be_present
        expect(AppSettings.where(var: "suggest_merges_time_budget_seconds")).to be_empty
      end
    end
  end
end
