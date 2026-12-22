# frozen_string_literal: true

require "rails_helper"

RSpec.describe AppSettings, type: :model do
  before { AppSettings.clear_cache }

  describe "field definitions" do
    it "defines feature flag fields" do
      expect(AppSettings).to respond_to(:enable_dream_state_compactor)
      expect(AppSettings).to respond_to(:enable_garbage_collector)
    end

    it "defines database backup fields" do
      expect(AppSettings).to respond_to(:backup_folder_path)
      expect(AppSettings).to respond_to(:backup_keep_max)
      expect(AppSettings).to respond_to(:backup_schedule_cron)
      expect(AppSettings).to respond_to(:enable_scheduled_backups)
    end

    it "defines summarization fields" do
      expect(AppSettings).to respond_to(:summary_url)
      expect(AppSettings).to respond_to(:summary_model)
      expect(AppSettings).to respond_to(:summary_provider)
      expect(AppSettings).to respond_to(:summary_timeout)
      expect(AppSettings).to respond_to(:summary_max_tokens)
      expect(AppSettings).to respond_to(:summary_observations_per_entity)
      expect(AppSettings).to respond_to(:enable_llm_summarization)
    end

    it "defines the import observation duplicate distance" do
      expect(AppSettings).to respond_to(:import_observation_duplicate_max_distance)
    end

    it "defines the project scan subfolder filter" do
      expect(AppSettings).to respond_to(:project_scan_subfolders)
      expect(AppSettings).to respond_to(:project_scan_root_paths)
    end
  end

  describe "summarization defaults" do
    it "disables LLM summarization by default" do
      expect(AppSettings.enable_llm_summarization).to be false
    end
  end

  describe ".llm_summarization_enabled?" do
    it "reads directly from the database" do
      AppSettings.enable_llm_summarization = true
      expect(AppSettings.llm_summarization_enabled?).to be true
    end
  end

  describe "default values" do
    it "enables maintenance features by default" do
      expect(AppSettings.enable_dream_state_compactor).to be true
      expect(AppSettings.enable_garbage_collector).to be true
    end

    it "has conservative backup defaults" do
      expect(AppSettings.backup_folder_path).to eq("db/backup")
      expect(AppSettings.backup_keep_max).to eq(10)
      expect(AppSettings.enable_scheduled_backups).to be false
    end

    it "uses a balanced import observation duplicate distance" do
      expect(AppSettings.import_observation_duplicate_max_distance).to eq(0.35)
    end

    it "defaults the subfolder filter to Projects" do
      expect(AppSettings.project_scan_subfolders).to eq("Projects")
      expect(AppSettings.project_scan_subfolders_raw).to eq("Projects")
    end

    it "delegates project_scan_root_paths to the scan policy" do
      with_scan_home do |home|
        expect(AppSettings.project_scan_root_paths).to eq([ File.join(home, "Projects") ])
      end
    end

    it "reports a stored legacy project_scan_roots value, which is ignored" do
      expect(AppSettings.legacy_project_scan_roots).to be_nil

      AppSettings.project_scan_roots = "/srv/code"

      expect(AppSettings.legacy_project_scan_roots).to eq("/srv/code")
    end
  end

  describe ".scheduled_backups_enabled?" do
    it "returns true when enabled" do
      AppSettings.enable_scheduled_backups = true
      expect(AppSettings.scheduled_backups_enabled?).to be true
    end

    it "returns false when disabled" do
      AppSettings.enable_scheduled_backups = false
      expect(AppSettings.scheduled_backups_enabled?).to be false
    end

    it "reads directly from the database" do
      AppSettings.enable_scheduled_backups = true
      expect(AppSettings).to receive(:connection).and_call_original
      AppSettings.scheduled_backups_enabled?
    end
  end

  describe ".dream_state_compactor_enabled?" do
    it "defaults to true when unset" do
      AppSettings.where(var: "enable_dream_state_compactor").delete_all
      expect(AppSettings.dream_state_compactor_enabled?).to be true
    end
  end

  describe ".garbage_collector_enabled?" do
    it "defaults to true when unset" do
      AppSettings.where(var: "enable_garbage_collector").delete_all
      expect(AppSettings.garbage_collector_enabled?).to be true
    end
  end

  # 1.98.0 (step 3 of the vector search plan): suggest_merges' two settings, read uncached.
  describe ".suggest_merges_ann? and .suggest_merges_budget_seconds" do
    after { AppSettings.where(var: %w[suggest_merges_mode suggest_merges_time_budget_seconds]).delete_all }

    it "default to exact and 30 s when unset" do
      expect(AppSettings.suggest_merges_ann?).to be(false)
      expect(AppSettings.suggest_merges_budget_seconds).to eq(30)
    end

    it "read ann only from the exact value, and the budget clamped to 1-600" do
      { "ann" => true, "exact" => false, "ANN" => false, "fast" => false }.each do |value, ann|
        AppSettings.where(var: "suggest_merges_mode").delete_all
        AppSettings.create!(var: "suggest_merges_mode", value: value)
        expect(AppSettings.suggest_merges_ann?).to be(ann), value
      end

      AppSettings.suggest_merges_time_budget_seconds = 30
      { 45 => 45, 0 => 1, 5000 => 600, "soon" => 30 }.each do |stored, read| # as the console could write them
        AppSettings.where(var: "suggest_merges_time_budget_seconds").update_all(value: stored.to_yaml)
        expect(AppSettings.suggest_merges_budget_seconds).to eq(read), stored.inspect
      end
    end

    it "see a change written by another process at once (no cache)" do
      AppSettings.suggest_merges_time_budget_seconds = 30
      AppSettings.where(var: "suggest_merges_time_budget_seconds").update_all(value: 90.to_yaml)
      expect(AppSettings.suggest_merges_budget_seconds).to eq(90)
    end
  end

  # 1.98.0 (step 6a of the vector search plan): one weight per hybrid search channel, read uncached.
  describe ".search_weights" do
    let(:keys) { AppSettings::SEARCH_WEIGHT_CHANNELS.map { |channel| "search_weight_#{channel}" } }
    let(:defaults) { { text: 1.0, entity_vector: 1.0, observation_vector: 1.0, temporal: 1.0, fulltext: 0.25, observation_fulltext: 0.05 } }

    after { AppSettings.where(var: keys).delete_all }

    def store(channel, value)
      AppSettings.where(var: "search_weight_#{channel}").delete_all
      AppSettings.create!(var: "search_weight_#{channel}", value: "1.0")
      AppSettings.where(var: "search_weight_#{channel}").update_all(value: value.to_yaml) # as the console could write it
    end

    it "names the six channels, each a float field with the range 0-3, defaulting to 1.0 except fulltext at 0.25 and observation_fulltext at 0.05" do
      expect(AppSettings::SEARCH_WEIGHT_CHANNELS).to eq(%w[text entity_vector observation_vector temporal fulltext observation_fulltext])
      expect(AppSettings::SEARCH_WEIGHT_DEFAULTS).to eq("text" => 1.0, "entity_vector" => 1.0, "observation_vector" => 1.0,
                                                        "temporal" => 1.0, "fulltext" => 0.25, "observation_fulltext" => 0.05)
      AppSettings::SEARCH_WEIGHT_DEFAULTS.each do |channel, default|
        expect(AppSettings.get_field("search_weight_#{channel}")).to include(type: :float, default: default)
        expect(SettingsSchema.field("search_weight_#{channel}").range).to eq(0..3)
      end
    end

    it "is each channel's default when nothing is stored: 1.0, 0.25 for fulltext and 0.05 for observation_fulltext" do
      expect(AppSettings.search_weights).to eq(defaults)
      expect(AppSettings.search_weight_fulltext).to eq(0.25)
      expect(AppSettings.search_weight_observation_fulltext).to eq(0.05)
    end

    it "is each channel's default when the read fails" do
      allow(AppSettings.connection).to receive(:select_rows).and_raise(ActiveRecord::StatementInvalid, "read failed")

      expect(AppSettings.search_weights).to eq(defaults)
    end

    it "reads each stored weight, as a Float" do
      store("text", 2)
      store("temporal", 0.25)
      store("fulltext", 0)
      store("observation_fulltext", 1.5)

      expect(AppSettings.search_weights).to eq(defaults.merge(text: 2.0, temporal: 0.25, fulltext: 0.0, observation_fulltext: 1.5))
      expect(AppSettings.search_weights.values).to all(be_a(Float))
    end

    it "clamps a value written outside 0-3, and falls back to the channel's default on one that isn't a number" do
      store("text", 9)
      store("entity_vector", -4.5)
      store("observation_vector", "heavy")
      store("temporal", Float::NAN)
      store("fulltext", 7)
      store("observation_fulltext", -1)

      expect(AppSettings.search_weights).to eq(defaults.merge(text: 3.0, entity_vector: 0.0, fulltext: 3.0, observation_fulltext: 0.0))

      store("fulltext", "heavy")
      store("observation_fulltext", "heavy")
      expect(AppSettings.search_weights.values_at(:fulltext, :observation_fulltext)).to eq([ 0.25, 0.05 ])
    end

    it "sees a change written by another process at once (no cache)" do
      AppSettings.search_weight_text = 1.5
      AppSettings.where(var: "search_weight_text").update_all(value: 0.5.to_yaml)

      expect(AppSettings.search_weights[:text]).to eq(0.5)
    end

    it "validates a saved weight to 0-3" do
      AppSettings.search_weight_temporal = 0
      AppSettings.search_weight_temporal = 3
      expect(AppSettings.search_weights[:temporal]).to eq(3.0)

      [ -0.1, 3.5 ].each do |value|
        expect { AppSettings.search_weight_temporal = value }.to raise_error(ActiveRecord::RecordInvalid)
      end
    end
  end

  # 1.98.0 (step 6b of the vector search plan): the FULLTEXT channel's switch, off by default, read uncached.
  describe ".search_fulltext_enabled?" do
    after { AppSettings.where(var: "search_fulltext_enabled").delete_all }

    it "is a boolean field, off by default" do
      expect(AppSettings.get_field("search_fulltext_enabled")).to include(type: :boolean, default: false)
      expect(AppSettings.search_fulltext_enabled?).to be(false)
    end

    it "reads the stored value at once, with no cache in between" do
      AppSettings.search_fulltext_enabled = false
      AppSettings.where(var: "search_fulltext_enabled").update_all(value: true.to_yaml)
      expect(AppSettings.search_fulltext_enabled?).to be(true)

      AppSettings.where(var: "search_fulltext_enabled").update_all(value: "yes please")
      expect(AppSettings.search_fulltext_enabled?).to be(false)
    end

    it "is off when the setting can't be read" do
      allow(AppSettings.connection).to receive(:select_rows).and_raise(ActiveRecord::StatementInvalid)

      expect(AppSettings.search_fulltext_enabled?).to be(false)
    end
  end

  # 1.98.0 (step 6c of the vector search plan): the facts' FULLTEXT channel's own switch, off by default, read uncached.
  describe ".search_fulltext_observations_enabled?" do
    after { AppSettings.where(var: "search_fulltext_observations_enabled").delete_all }

    it "is a boolean field, off by default, apart from the names' switch" do
      expect(AppSettings.get_field("search_fulltext_observations_enabled")).to include(type: :boolean, default: false)
      expect(AppSettings.search_fulltext_observations_enabled?).to be(false)

      AppSettings.search_fulltext_observations_enabled = true
      expect(AppSettings.search_fulltext_observations_enabled?).to be(true)
      expect(AppSettings.search_fulltext_enabled?).to be(false)
    end

    it "reads the stored value at once, and is off for anything but true or when the read fails" do
      AppSettings.search_fulltext_observations_enabled = false
      AppSettings.where(var: "search_fulltext_observations_enabled").update_all(value: true.to_yaml)
      expect(AppSettings.search_fulltext_observations_enabled?).to be(true)

      AppSettings.where(var: "search_fulltext_observations_enabled").update_all(value: "yes please")
      expect(AppSettings.search_fulltext_observations_enabled?).to be(false)

      AppSettings.where(var: "search_fulltext_observations_enabled").update_all(value: true.to_yaml)
      allow(AppSettings.connection).to receive(:select_rows).and_raise(ActiveRecord::StatementInvalid)
      expect(AppSettings.search_fulltext_observations_enabled?).to be(false)
    end
  end

  # PR H review (Graphy, #225): what one search reads, the switches and the weights, in one statement.
  describe ".search_settings" do
    let(:defaults) { { text: 1.0, entity_vector: 1.0, observation_vector: 1.0, temporal: 1.0, fulltext: 0.25, observation_fulltext: 0.05 } }

    after { AppSettings.where(var: AppSettings::SEARCH_SETTING_VARS).delete_all }

    def settings(fulltext, observation_fulltext, weights)
      AppSettings::SearchSettings.new(fulltext: fulltext, observation_fulltext: observation_fulltext, weights: weights)
    end

    it "answers both switches off and every default when nothing is stored" do
      expect(AppSettings.search_settings).to eq(settings(false, false, defaults))
    end

    # spec/services/search_settings_queries_spec.rb counts the statement.
    it "reads the stored switches and weights, the values the switches' readers and search_weights answer" do
      AppSettings.search_fulltext_enabled = true
      AppSettings.search_fulltext_observations_enabled = true
      AppSettings.search_weight_text = 2.0
      AppSettings.search_weight_fulltext = 0.5
      AppSettings.search_weight_observation_fulltext = 0.75

      weights = defaults.merge(text: 2.0, fulltext: 0.5, observation_fulltext: 0.75)
      expect(AppSettings.search_settings).to eq(settings(true, true, weights))
      expect(AppSettings.search_fulltext_enabled?).to be(true)
      expect(AppSettings.search_fulltext_observations_enabled?).to be(true)
      expect(AppSettings.search_weights).to eq(weights)
    end

    it "keeps the switches when a weight's row can't be read, and that weight falls back to its default" do
      AppSettings.search_fulltext_enabled = true
      AppSettings.search_weight_temporal = 2.0
      AppSettings.where(var: "search_weight_temporal").update_all(value: "{ broken: [")

      expect(AppSettings.search_settings).to eq(settings(true, false, defaults))
    end

    it "is both switches off and every default when the read fails" do
      AppSettings.search_fulltext_enabled = true
      AppSettings.search_fulltext_observations_enabled = true
      allow(AppSettings.connection).to receive(:select_rows).and_raise(ActiveRecord::StatementInvalid, "read failed")

      expect(AppSettings.search_settings).to eq(settings(false, false, defaults))
    end

    it "puts in force only the FULLTEXT weights whose switch is on" do
      expect(settings(false, false, defaults).weights_in_force).to eq(defaults.except(:fulltext, :observation_fulltext))
      expect(settings(true, false, defaults).weights_in_force).to eq(defaults.except(:observation_fulltext))
      expect(settings(false, true, defaults).weights_in_force).to eq(defaults.except(:fulltext))
      expect(settings(true, true, defaults).weights_in_force).to eq(defaults)
    end
  end

  describe ".backup_schedule_cron" do
    it "reads DatabaseBackupJob schedules from recurring.yml" do
      expect(AppSettings.backup_schedule_cron).to be_a(String)
      expect(AppSettings.backup_schedule_cron).not_to eq("")
    end
  end

  describe ".backup_config" do
    it "returns a configuration hash" do
      AppSettings.backup_folder_path = "tmp/backups"
      AppSettings.backup_keep_max = 5
      AppSettings.enable_scheduled_backups = true

      config = AppSettings.backup_config

      expect(config[:folder_path]).to eq("tmp/backups")
      expect(config[:keep_max]).to eq(5)
      expect(config[:enabled]).to be true
      expect(config[:schedule_cron]).to be_a(String)
    end
  end
  describe "review policy settings (UI-5a)" do
    def write_past_validation(var, value)
      setting = described_class.find_or_initialize_by(var: var)
      setting.value = value
      setting.save!(validate: false)
    end

    it "defaults to the hygiene policies on and both auto-apply toggles off" do
      expect(described_class.review_policy_enabled?(:dangling)).to be(true)
      expect(described_class.review_policy_enabled?(:no_longer_flagged)).to be(true)
      expect(described_class.review_policy_enabled?(:expire_low_confidence)).to be(true)
      expect(described_class.review_policy_enabled?(:auto_apply_relationships)).to be(false)
      expect(described_class.review_policy_enabled?(:auto_apply_expired_validity)).to be(false)
      expect(described_class.review_policy_enabled?(:auto_apply_fact_supersede)).to be(false)
      expect(described_class::REVIEW_NUMBERS.keys.map { |name| described_class.review_number(name) }).to eq([ 300, 40, 30, 0.9, 0.45, 35, 0.9, 0.1, 2, 3, 3, 70, 100, 20 ])
    end

    # Dream State R4-2 (answer 46): the limit on themes too common to pair by.
    it "defaults the common theme limit to 35%, refuses a value outside 10 to 100 and clamps one written past it" do
      expect(described_class::REVIEW_NUMBERS.fetch("pairing_theme_max_percent")).to eq([ 35, 10..100 ])
      [ 9, 101 ].each { |value| expect { described_class.pairing_theme_max_percent = value }.to raise_error(ActiveRecord::RecordInvalid) }

      write_past_validation("pairing_theme_max_percent", 5)
      expect(described_class.review_number(:pairing_theme_max_percent)).to eq(10)
    ensure
      described_class.where(var: "pairing_theme_max_percent").delete_all
    end

    # Dream State R4-3a (plan item 5): the outline-first load of a long entity.
    it "keeps the outline-first load off by default, refuses a value outside 0 to 1000 and clamps one written past it" do
      expect(described_class.topic_outline_only_over_facts).to eq(0)
      [ -1, 1001 ].each { |value| expect { described_class.topic_outline_only_over = value }.to raise_error(ActiveRecord::RecordInvalid) }

      write_past_validation("topic_outline_only_over", 5000)
      expect(described_class.topic_outline_only_over_facts).to eq(1000)
    ensure
      described_class.where(var: "topic_outline_only_over").delete_all
    end

    # Dream State R3-2 (answers 14 and 28): the verb candidate bar, clamped like every review number.
    it "defaults the verb candidate bar to 3 uses, 3 holders and 70%, clamped to its ranges" do
      expect(described_class::REVIEW_NUMBERS.slice("relation_verb_min_count", "relation_verb_min_holders", "relation_verb_min_consistency"))
        .to eq("relation_verb_min_count" => [ 3, 1..100 ], "relation_verb_min_holders" => [ 3, 1..50 ], "relation_verb_min_consistency" => [ 70, 50..100 ])

      write_past_validation("relation_verb_min_consistency", 20)
      expect(described_class.review_number(:relation_verb_min_consistency)).to eq(50)
    end

    # Dream State R3-3a (answer 15): relation links ship off, 100 a run, a verb suspended at 20% removed.
    it "defaults relation links to off, 100 per run and a 20% revert rate, clamped to their ranges" do
      expect(described_class.review_flag?(:relation_links_auto_apply)).to be(false)
      expect(described_class::REVIEW_NUMBERS.slice("relation_links_per_run", "relation_verb_max_revert_rate"))
        .to eq("relation_links_per_run" => [ 100, 1..1000 ], "relation_verb_max_revert_rate" => [ 20, 1..100 ])

      write_past_validation("relation_verb_max_revert_rate", 0)
      expect(described_class.review_number(:relation_verb_max_revert_rate)).to eq(1)
    end

    # 1.92.0: the one auto-apply policy that is on by default, for key-value value changes only.
    it "defaults auto-resolve value changes to on, with free text off, and clamps its two limits" do
      expect(described_class.review_policy_enabled?(:auto_apply_contradiction)).to be(true)
      expect(described_class.review_flag?(:auto_apply_contradiction_free_text)).to be(false)
      expect(described_class::REVIEW_NUMBERS.slice("auto_apply_contradiction_max_distance", "auto_apply_contradiction_max_tokens"))
        .to eq("auto_apply_contradiction_max_distance" => [ 0.10, 0.02..0.15 ], "auto_apply_contradiction_max_tokens" => [ 2, 1..2 ])

      write_past_validation("auto_apply_contradiction_max_distance", 0.9)
      write_past_validation("auto_apply_contradiction_max_tokens", 7)
      write_past_validation("auto_apply_contradiction_free_text", true)
      expect(described_class.review_number(:auto_apply_contradiction_max_distance)).to eq(0.15)
      expect(described_class.review_number(:auto_apply_contradiction_max_tokens)).to eq(2)
      expect(described_class.review_flag?(:auto_apply_contradiction_free_text)).to be(true)
    ensure
      described_class.where(var: %w[auto_apply_contradiction_max_distance auto_apply_contradiction_max_tokens auto_apply_contradiction_free_text]).delete_all
    end

    it "clamps numbers written past validation to their range" do
      write_past_validation("auto_apply_relationship_min_confidence", 0.5)
      write_past_validation("review_attention_threshold", 500)
      write_past_validation("review_expire_low_confidence_days", "soon")

      expect(described_class.review_number(:auto_apply_relationship_min_confidence)).to eq(0.8)
      expect(described_class.review_number(:review_attention_threshold)).to eq(100)
      expect(described_class.review_number(:review_expire_low_confidence_days)).to eq(30)
    end

    it "validates the ranges on a normal save" do
      expect { described_class.auto_apply_relationship_min_confidence = 1.01 }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end
end
