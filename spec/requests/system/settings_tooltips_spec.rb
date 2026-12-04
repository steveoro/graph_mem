# frozen_string_literal: true

require "rails_helper"

# The Settings info tooltip (Decision N3 of docs/plans/done/mariadb-vector-search-plan.md): a field with a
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
      .to eq(%w[suggest_merges_mode suggest_merges_time_budget_seconds
                search_weight_text search_weight_entity_vector search_weight_observation_vector search_weight_temporal
                search_fulltext_enabled search_weight_fulltext search_fulltext_observations_enabled search_weight_observation_fulltext])
  end

  it "never submits the form from the info button" do
    button = embeddings_tab.at_css("[data-testid='setting-tip-button-suggest_merges_mode']")
    expect(button["type"]).to eq("button")
    expect(button.ancestors("form")).to be_present
  end

  # 1.98.0, step 6a: one weight per hybrid search channel, in the Search tab; step 6b adds the FULLTEXT
  # channel's switch and weight after the first four, step 6c the facts' FULLTEXT switch and weight after those.
  describe "the search weights" do
    let(:keys) { AppSettings::SEARCH_WEIGHT_CHANNELS.map { |channel| "search_weight_#{channel}" } }
    let(:first_four) { keys - %w[search_weight_fulltext search_weight_observation_fulltext] }
    let(:switches) { %w[search_fulltext_enabled search_fulltext_observations_enabled] }

    after { AppSettings.where(var: keys + switches).delete_all }

    def search_tab
      get system_settings_path(tab: "search")
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body)
    end

    it "renders a Search tab with the four fields, each with its info button, tip, help and accepted range" do
      doc = search_tab

      expect(doc.at_css("[data-testid='operator-settings-tab-search']")["aria-current"]).to eq("page")
      expect(doc.css("[data-testid^='field-']").map { |node| node["data-testid"].delete_prefix("field-") })
        .to eq(first_four + %w[search_fulltext_enabled search_weight_fulltext search_fulltext_observations_enabled search_weight_observation_fulltext])
      first_four.each do |key|
        field = doc.at_css("[data-testid='field-#{key}']")
        tip = field.at_css("#setting_#{key}_tip")

        expect(field.at_css("button.system-info__button").attributes.transform_values(&:value))
          .to include("type" => "button", "aria-describedby" => "setting_#{key}_tip", "aria-expanded" => "false")
        expect(tip.attributes.transform_values(&:value)).to include("role" => "tooltip", "hidden" => "hidden")
        expect(tip.text).to eq(I18n.t("system.settings.fields.#{key}.tooltip"))
        expect(tip.text).to include("1.0 is the default", "0 makes this channel count for nothing in the ranking", "up to 3",
                                    "not merge suggestions or subgraph mode",
                                    "With the text, meaning and date weights at 1.0 and FULLTEXT matching off, the ranking is the same as before")
        expect(field.at_css("#setting_#{key}_help").text).to eq(I18n.t("system.settings.fields.#{key}.description"))
        expect(field.at_css("[data-testid='setting-range-#{key}']").text).to include("0", "3")
        expect(field.at_css("input#setting_#{key}").attributes.transform_values(&:value)).to include("type" => "number", "min" => "0", "max" => "3", "value" => "1.0")
      end
    end

    it "says in each tip what its channel is" do
      tips = keys.to_h { |key| [ key, I18n.t("system.settings.fields.#{key}.tooltip") ] }

      # The text channel matches EntitySearchStrategy::FIELDS (name, entity_type, aliases), not descriptions.
      expect(EntitySearchStrategy::FIELDS).to eq(%i[name entity_type aliases])
      expect(tips["search_weight_text"]).to start_with("How much matches of the query's words in entity names, types and aliases count")
      expect(I18n.t("system.settings.fields.search_weight_text.description"))
        .to start_with("How much matches of the query's words in entity names, types and aliases count")
      expect(tips["search_weight_text"] + I18n.t("system.settings.fields.search_weight_text.description")).not_to include("description")
      expect(tips["search_weight_entity_vector"]).to start_with("How much matches by meaning in entity names and descriptions count in search ranking.")
      expect(tips["search_weight_observation_vector"]).to start_with("How much matches by meaning in an entity's facts (observations) count")
      expect(tips["search_weight_temporal"]).to start_with("How much a date or period in the query")
    end

    it "saves weights from 0 to 3, read back by search" do
      patch system_settings_path, params: { tab: "search", settings: { search_weight_text: "0", search_weight_entity_vector: "2.5",
                                                                        search_weight_observation_vector: "3", search_weight_temporal: "0.5",
                                                                        search_weight_fulltext: "2", search_weight_observation_fulltext: "1.5" } }

      expect(response).to redirect_to(system_settings_path(tab: "search"))
      expect(AppSettings.search_weights).to eq(text: 0.0, entity_vector: 2.5, observation_vector: 3.0, temporal: 0.5, fulltext: 2.0,
                                               observation_fulltext: 1.5)
    end

    it "refuses what to_f would read as 0 (blank, words, NaN, Infinity, hex, a comma), with nothing saved" do
      [ "", "  ", "abc", "NaN", "Infinity", "-Infinity", "0x2", "0,5", "1,5", "1.5abc", "1e1", "1_0" ].each do |bad|
        patch system_settings_path, params: { tab: "search", settings: { search_weight_text: bad, search_weight_temporal: "2" } }

        expect(response).to have_http_status(:unprocessable_content), bad.inspect
        error = Nokogiri::HTML(response.body).at_css("[data-testid='setting-error-search_weight_text']")
        expect(error.text).to include("must be a number from 0 to 3"), bad.inspect
        expect(AppSettings.where(var: keys)).to be_empty, bad.inspect
      end
    end

    it "still saves 1.5 and 0, with surrounding spaces too" do
      patch system_settings_path, params: { tab: "search", settings: { search_weight_text: "1.5", search_weight_temporal: " 0 " } }

      expect(response).to redirect_to(system_settings_path(tab: "search"))
      expect(AppSettings.search_weights).to include(text: 1.5, temporal: 0.0)
    end

    it "refuses a save that leaves all four weights at 0, and accepts one that leaves one above 0" do
      zeros = keys.index_with { "0" }
      patch system_settings_path, params: { tab: "search", settings: zeros }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("At least one search weight must be above 0")
      expect(AppSettings.where(var: keys)).to be_empty

      patch system_settings_path, params: { tab: "search", settings: zeros.merge("search_weight_temporal" => "0.5") }
      expect(response).to redirect_to(system_settings_path(tab: "search"))
      expect(AppSettings.search_weights).to eq(text: 0.0, entity_vector: 0.0, observation_vector: 0.0, temporal: 0.5, fulltext: 0.0,
                                               observation_fulltext: 0.0)
    end

    # The FULLTEXT weight is in force only while its switch is on, so only then does it count.
    describe "the all-zero check and the FULLTEXT switch" do
      let(:four_zeros) { first_four.index_with { "0" } }

      it "doesn't count the FULLTEXT weight while the switch is off" do
        patch system_settings_path, params: { tab: "search", settings: four_zeros.merge("search_weight_fulltext" => "2", "search_fulltext_enabled" => "0") }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("a FULLTEXT weight counts only while its FULLTEXT matching is on")
        expect(AppSettings.where(var: keys + switches)).to be_empty
      end

      it "counts it when the same save turns the switch on" do
        patch system_settings_path, params: { tab: "search", settings: four_zeros.merge("search_weight_fulltext" => "2", "search_fulltext_enabled" => "1") }

        expect(response).to redirect_to(system_settings_path(tab: "search"))
        expect(AppSettings.search_fulltext_enabled?).to be(true)
        expect(AppSettings.search_weights).to include(text: 0.0, fulltext: 2.0)
      end

      it "counts the stored switch when it isn't posted (the FULLTEXT weight's default, 0.25, keeps four zeros), and refuses five zeros with it on" do
        AppSettings.search_fulltext_enabled = true
        patch system_settings_path, params: { tab: "search", settings: four_zeros }
        expect(response).to redirect_to(system_settings_path(tab: "search"))
        expect(AppSettings.where(var: "search_weight_fulltext")).to be_empty

        patch system_settings_path, params: { tab: "search", settings: { search_weight_fulltext: "0" } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(AppSettings.search_weights[:fulltext]).to eq(0.25)
      end

      it "refuses turning the switch off when only the FULLTEXT weight is above 0" do
        AppSettings.search_fulltext_enabled = true
        first_four.each { |key| AppSettings.public_send("#{key}=", 0.0) }

        patch system_settings_path, params: { tab: "search", settings: { search_fulltext_enabled: "0" } }

        expect(response).to have_http_status(:unprocessable_content)
        expect(AppSettings.search_fulltext_enabled?).to be(true)
      end
    end

    # PR I: the facts' FULLTEXT weight likewise counts only while its own switch is on.
    describe "the all-zero check and the facts' FULLTEXT switch" do
      let(:four_zeros) { first_four.index_with { "0" } }

      it "doesn't count the facts' weight while its switch is off, whatever the names' switch says" do
        patch system_settings_path, params: { tab: "search", settings: four_zeros.merge("search_weight_observation_fulltext" => "2",
                                                                                         "search_fulltext_enabled" => "1", "search_weight_fulltext" => "0") }

        expect(response).to have_http_status(:unprocessable_content)
        expect(AppSettings.where(var: keys + switches)).to be_empty
      end

      it "counts it when the same save turns its switch on, and the stored switch when it isn't posted (its default, 0.05, keeps four zeros)" do
        patch system_settings_path, params: { tab: "search", settings: four_zeros.merge("search_weight_observation_fulltext" => "2",
                                                                                         "search_fulltext_observations_enabled" => "1") }
        expect(response).to redirect_to(system_settings_path(tab: "search"))
        expect(AppSettings.search_fulltext_observations_enabled?).to be(true)
        expect(AppSettings.search_weights).to include(text: 0.0, observation_fulltext: 2.0)

        AppSettings.where(var: "search_weight_observation_fulltext").delete_all
        patch system_settings_path, params: { tab: "search", settings: four_zeros }
        expect(response).to redirect_to(system_settings_path(tab: "search"))
        expect(AppSettings.search_weights[:observation_fulltext]).to eq(0.05)
      end

      it "refuses turning its switch off when only the facts' weight is above 0" do
        AppSettings.search_fulltext_observations_enabled = true
        first_four.each { |key| AppSettings.public_send("#{key}=", 0.0) }

        patch system_settings_path, params: { tab: "search", settings: { search_fulltext_observations_enabled: "0" } }

        expect(response).to have_http_status(:unprocessable_content)
        expect(AppSettings.search_fulltext_observations_enabled?).to be(true)
      end
    end

    describe "the facts' FULLTEXT switch and weight" do
      it "render off by default, after the names' switch and weight, each with a tip that says what it adds, what it can't do, and that off changes nothing" do
        doc = search_tab
        switch = doc.at_css("[data-testid='field-search_fulltext_observations_enabled']")
        weight = doc.at_css("[data-testid='field-search_weight_observation_fulltext']")

        expect(switch.at_css("input[type='checkbox']#setting_search_fulltext_observations_enabled")["checked"]).to be_nil
        expect(switch.at_css("button.system-info__button")["aria-describedby"]).to eq("setting_search_fulltext_observations_enabled_tip")
        expect(switch.at_css("#setting_search_fulltext_observations_enabled_tip").text)
          .to include("active facts", "words and word beginnings in any order", "best-matching fact", "one fact must hold every word",
                      "CamelCase", "_-joined", "1-2 letters", "its own switch", "Off by default", "search results are exactly as before")
        expect(weight.at_css("#setting_search_weight_observation_fulltext_tip").text)
          .to include("Applies only while FULLTEXT matching of facts is on", "results are exactly as before", "0.05 is the default",
                      "up to 3", "from 2nd to 12th place", "MRR 0.86 to 0.73", "0.05 kept every name query in the top 10",
                      "It doesn't apply to subgraph mode")
        expect(weight.at_css("#setting_search_weight_observation_fulltext_help").text).to end_with("Default 0.05.")
        expect(weight.at_css("input#setting_search_weight_observation_fulltext").attributes.transform_values(&:value))
          .to include("type" => "number", "min" => "0", "max" => "3", "value" => "0.05")
      end

      it "saves the switch on and off, read back by search, apart from the names' switch" do
        patch system_settings_path, params: { tab: "search", settings: { search_fulltext_observations_enabled: "1" } }
        expect(AppSettings.search_fulltext_observations_enabled?).to be(true)
        expect(AppSettings.search_fulltext_enabled?).to be(false)
        expect(search_tab.at_css("input#setting_search_fulltext_observations_enabled")["checked"]).to eq("checked")

        patch system_settings_path, params: { tab: "search", settings: { search_fulltext_observations_enabled: "0" } }
        expect(AppSettings.search_fulltext_observations_enabled?).to be(false)
      end
    end

    describe "the FULLTEXT switch and weight" do
      it "render off by default, after the four weights, each with a tip that says what it adds, what it can't do, and that off changes nothing" do
        doc = search_tab
        switch = doc.at_css("[data-testid='field-search_fulltext_enabled']")
        weight = doc.at_css("[data-testid='field-search_weight_fulltext']")

        expect(switch.at_css("input[type='checkbox']#setting_search_fulltext_enabled")["checked"]).to be_nil
        expect(switch.at_css("button.system-info__button")["aria-describedby"]).to eq("setting_search_fulltext_enabled_tip")
        expect(switch.at_css("#setting_search_fulltext_enabled_tip").text)
          .to include("words and word beginnings in any order", "fused with the existing matching", "CamelCase", "_-joined",
                      "1-2 letters", "Off by default", "search results are exactly as before")
        expect(weight.at_css("#setting_search_weight_fulltext_tip").text)
          .to include("Applies only while FULLTEXT matching is on", "results are exactly as before", "0.25 is the default", "up to 3",
                      "CamelCase", "_-joined", "1-2 letters", "MRR 0.917 to 0.841", "0.25 kept it at about 0.92, still above off (0.917)",
                      "It doesn't apply to subgraph mode")
        expect(weight.at_css("#setting_search_weight_fulltext_help").text).to end_with("Default 0.25.")
        expect(weight.at_css("input#setting_search_weight_fulltext").attributes.transform_values(&:value))
          .to include("type" => "number", "min" => "0", "max" => "3", "value" => "0.25")
      end

      it "saves the switch on and off, read back by search" do
        patch system_settings_path, params: { tab: "search", settings: { search_fulltext_enabled: "1" } }
        expect(AppSettings.search_fulltext_enabled?).to be(true)
        expect(search_tab.at_css("input#setting_search_fulltext_enabled")["checked"]).to eq("checked")

        patch system_settings_path, params: { tab: "search", settings: { search_fulltext_enabled: "0" } }
        expect(AppSettings.search_fulltext_enabled?).to be(false)
      end
    end

    it "counts the stored weights when only some are posted" do
      AppSettings.search_weight_text = 0.0
      AppSettings.search_weight_entity_vector = 0.0
      AppSettings.search_weight_observation_vector = 0.0
      AppSettings.search_weight_temporal = 0.5

      patch system_settings_path, params: { tab: "search", settings: { search_weight_temporal: "0" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(AppSettings.search_weights[:temporal]).to eq(0.5)
    end

    it "refuses a weight outside 0-3 with the accepted range, and saves nothing from the group" do
      patch system_settings_path, params: { tab: "search", settings: { search_weight_text: "2", search_weight_temporal: "3.5" } }

      expect(response).to have_http_status(:unprocessable_content)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("[data-testid='setting-error-search_weight_temporal']").text).to include("must be between 0 and 3")
      expect(doc.at_css("[data-testid='setting-error-search_weight_text']")).to be_nil
      expect(AppSettings.where(var: keys)).to be_empty
    end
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
