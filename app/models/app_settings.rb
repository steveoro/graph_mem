# frozen_string_literal: true

# Runtime settings persisted in the primary database (rails-settings-cached).
class AppSettings < RailsSettings::Base
  cache_prefix { "v1" }

  # Feature flags
  field :enable_dream_state_compactor, default: true, type: :boolean
  field :enable_garbage_collector, default: true, type: :boolean
  field :enable_contradiction_detection, default: true, type: :boolean
  field :enable_stale_memory_scan, default: true, type: :boolean
  field :enable_guest_access, default: true, type: :boolean
  # Fact supersede (1.64.0): a new or changed source fact queues FactSupersedeJob (proposals only).
  field :fact_supersede_enabled, default: true, type: :boolean
  # 1.77.0: compute each fact's keyword path (FactKeywords) after it is written and in the scheduled run.
  field :fact_keywords_enabled, default: true, type: :boolean
  # 1.83.0: LLM words for facts that name no entity (FactKeywords::LlmWords); needs fact_keywords_enabled.
  field :llm_keywords_enabled, default: true, type: :boolean
  # 1.86.0: ScheduledRunCatchUpJob starts "Run all scheduled jobs now" by itself; since Dream State R3-3b,
  # when the machine is idle (the idle trigger).
  field :scheduled_run_catch_up_enabled, default: true, type: :boolean
  # Dream State R3-3b (answer 16): the idle minutes the starter waits for, and the hours between two starts of
  # the scheduled run. Read through scheduled_run_number.
  SCHEDULED_RUN_NUMBERS = { "scheduled_run_idle_minutes" => [ 60, 15..720 ], "scheduled_run_min_gap_hours" => [ 6, 1..24 ] }.freeze
  field :scheduled_run_idle_minutes, default: 60, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 15, less_than_or_equal_to: 720 } }
  field :scheduled_run_min_gap_hours, default: 6, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 1, less_than_or_equal_to: 24 } }
  # 1.87.0: MCP Apps (the io.modelcontextprotocol/ui extension and the ui:// views); GraphMem::McpApps.enabled?.
  field :mcp_apps_enabled, default: true, type: :boolean
  # 1.91.0: Skills over MCP (the io.modelcontextprotocol/skills extension, skills/ served as skill://);
  # GraphMem::McpSkills.enabled?. Off by default: no host we use consumes it yet.
  field :mcp_skills_enabled, default: false, type: :boolean
  # Dream State R4-1a (docs/plans/done/knowledge-consolidation-plan.md, items 2 and 8): the knowledge consolidation pass
  # (KnowledgeConsolidationJob), off by default; the Project roots it labels (names, comma-separated; blank: all);
  # whether it also labels projects only Ollama may answer; and the seconds one of its LLM calls may take (a batch
  # of 20 took one to six and a half minutes on the cloud chain in R4-0).
  field :knowledge_consolidation_enabled, default: false, type: :boolean
  field :knowledge_consolidation_projects, default: "", type: :string
  field :knowledge_consolidation_local_llm, default: false, type: :boolean
  KNOWLEDGE_CONSOLIDATION_TIMEOUT = [ 420, 30..600 ].freeze
  field :knowledge_consolidation_timeout, default: KNOWLEDGE_CONSOLIDATION_TIMEOUT.first, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 30, less_than_or_equal_to: 600 } }
  # R4-3a (item 5): `get_entities` loads an entity with more active facts than this outline-first: its topic outline
  # and the facts with no label of their own, unless the call narrows the list. 0 (the default) is off.
  TOPIC_OUTLINE_ONLY_OVER = [ 0, 0..1000 ].freeze
  field :topic_outline_only_over, default: TOPIC_OUTLINE_ONLY_OVER.first, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1000 } }

  # Database backup settings
  field :backup_folder_path, default: "db/backup", type: :string
  field :backup_keep_max, default: 10, type: :integer,
        validates: { numericality: { greater_than: 0, less_than_or_equal_to: 100 } }
  field :backup_schedule_cron, default: "N/A", type: :string, readonly: true
  field :enable_scheduled_backups, default: false, type: :boolean

  # Embedding service settings (empty / zero defers to ENV)
  field :embedding_url, default: "", type: :string
  field :embedding_model, default: "", type: :string
  field :embedding_provider, default: "", type: :string
  field :embedding_dims, default: 0, type: :integer
  field :enable_scheduled_embedding_backfill, default: false, type: :boolean
  field :embedding_backfill_schedule_cron, default: "N/A", type: :string, readonly: true
  # 1.98.0: the values of a vector lookup switch, the default first.
  VECTOR_LOOKUP_MODES = %w[exact ann].freeze
  # 1.98.0 (step 3 of the vector search plan): how suggest_merges (the MCP tool and the REST copy) finds
  # each entity's candidates, "exact" (every vector) or "ann" (the HNSW index); merge suggestions only,
  # read through suggest_merges_ann?. Before "ann": `bin/rails graph_mem:vector_recall MERGE=1`.
  field :suggest_merges_mode, default: "exact", type: :string
  # 1.98.0: the most seconds one suggest_merges call may scan, read through suggest_merges_budget_seconds.
  SUGGEST_MERGES_BUDGET = [ 30, 1..600 ].freeze
  field :suggest_merges_time_budget_seconds, default: SUGGEST_MERGES_BUDGET.first, type: :integer,
        validates: { numericality: { greater_than: 0, less_than_or_equal_to: SUGGEST_MERGES_BUDGET.last.max } }

  # 1.98.0 (step 6a of the vector search plan): how much each channel of the hybrid search counts in its
  # reciprocal rank fusion. One float setting per channel, `search_weight_<channel>`, read together through
  # search_weights. A new channel (the FULLTEXT ones) is one more name here, plus its locale text.
  # 1.98.0 (step 6b): `fulltext`, the FULLTEXT match on entity names and aliases, counts only while
  # search_fulltext_enabled is on (HybridSearchStrategy drops its weight otherwise).
  # 1.98.0 (step 6c): `observation_fulltext`, the FULLTEXT match on the facts' text, counts only while
  # search_fulltext_observations_enabled is on.
  SEARCH_WEIGHT_CHANNELS = %w[text entity_vector observation_vector temporal fulltext observation_fulltext].freeze
  SEARCH_WEIGHT = [ 1.0, 0..3 ].freeze
  # The default weight of each channel: SEARCH_WEIGHT's 1.0, except the FULLTEXT ones. fulltext at 0.25 (Steve,
  # 2026-12-03): on the search eval's synthetic query set, FULLTEXT at 1.0 lowered summary-mode MRR (0.917 to
  # 0.841): it can't split CamelCase or `_`-joined names, so where it can't see the right entity its matches on
  # other names push that entity down; 0.25 kept MRR at about 0.92, still above off (0.917), and lifted
  # recall@10. observation_fulltext at 0.05 (PR I, from the same set; Steve, 2026-12-04): any word of a query
  # matches in many facts, and facts name other entities' words, so with the names' FULLTEXT on too its matches push
  # name queries down: at 0.1 `schema/migrator` fell from 2nd to 12th, at 0.25 the CamelCase and `_`-joined ones'
  # MRR fell from 0.86 to 0.73; at 0.05 every name query stayed in the top 10 and the set's MRR was highest, and the
  # fact queries' answers ranked the same at any weight above 0. Subgraph mode doesn't use the weights.
  SEARCH_WEIGHT_DEFAULTS = SEARCH_WEIGHT_CHANNELS.to_h { |channel| [ channel, SEARCH_WEIGHT.first ] }
                                                 .merge("fulltext" => 0.25, "observation_fulltext" => 0.05).freeze
  SEARCH_WEIGHT_CHANNELS.each do |channel|
    field :"search_weight_#{channel}", default: SEARCH_WEIGHT_DEFAULTS[channel], type: :float,
          validates: { numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: SEARCH_WEIGHT.last.max } }
  end
  # 1.98.0 (step 6b): the FULLTEXT channel of entity search (FulltextSearchStrategy), read through
  # search_settings. Off by default (Steve, 2026-12-03): while off, search is as before it existed.
  field :search_fulltext_enabled, default: false, type: :boolean
  # 1.98.0 (step 6c): the facts' FULLTEXT channel (ObservationFulltextSearchStrategy), a switch of its own
  # (Steve, 2026-12-03), read through search_settings. Off by default: while off, search is as before it existed.
  field :search_fulltext_observations_enabled, default: false, type: :boolean
  # Each FULLTEXT switch and the channel whose weight counts only while it is on.
  SEARCH_SWITCHES = { "search_fulltext_enabled" => :fulltext, "search_fulltext_observations_enabled" => :observation_fulltext }.freeze
  # What one search reads, in one statement (search_settings): the FULLTEXT switches and every channel's weight.
  SEARCH_SETTING_VARS = (SEARCH_SWITCHES.keys + SEARCH_WEIGHT_CHANNELS.map { |channel| "search_weight_#{channel}" }).freeze
  # One search's settings (search_settings): the two FULLTEXT switches and every channel's weight.
  #
  #   settings = AppSettings.search_settings
  #   settings.fulltext             # => false (search_fulltext_enabled)
  #   settings.observation_fulltext # => false (search_fulltext_observations_enabled)
  #   settings.weights              # => { text: 1.0, ..., fulltext: 0.25, observation_fulltext: 0.05 }
  #   settings.weights_in_force     # => the weights without those of the FULLTEXT channels that are off
  SearchSettings = Data.define(:fulltext, :observation_fulltext, :weights) do
    # @return [Hash{Symbol => Float}] the weights, less each FULLTEXT channel's while its switch is off (that
    #   channel doesn't run then, and a stored 0 must not count: HybridSearchStrategy#rank_scores, the all-zero check)
    def weights_in_force
      off = SEARCH_SWITCHES.values.reject { |channel| public_send(channel) }
      weights.except(*off)
    end
  end

  # Summarization service settings (empty / zero defers to ENV)
  field :summary_url, default: "", type: :string
  field :summary_model, default: "", type: :string
  field :summary_provider, default: "", type: :string
  field :summary_timeout, default: 0, type: :integer
  field :summary_max_tokens, default: 0, type: :integer
  field :summary_num_ctx, default: 0, type: :integer
  field :summary_observations_per_entity, default: 3, type: :integer
  field :enable_llm_summarization, default: false, type: :boolean
  # Agent-CLI PR4: the providers each task tries, in order (Llm::Router::CHAIN_VALUES), and the
  # host bridge profile and model an `agent_cli` chain entry uses ("" = none).
  field :llm_chain_summary, default: "ollama", type: :string
  field :llm_chain_scan, default: "ollama", type: :string
  field :llm_chain_judge, default: "ollama", type: :string
  field :llm_chain_consolidation, default: "ollama", type: :string
  field :llm_agent_cli_profile, default: "", type: :string
  field :llm_agent_cli_model, default: "", type: :string
  # PR5: per shipped profile, a primary model and up to three comma-separated backups ("" = none).
  field :llm_profile_claude_model, default: "", type: :string
  field :llm_profile_claude_backup_models, default: "", type: :string
  field :llm_profile_devin_model, default: "", type: :string
  field :llm_profile_devin_backup_models, default: "", type: :string
  # PR5: the tasks a request (MCP or REST) may send to the bridge ("" or "summary"), and the most
  # seconds each attempt then waits (one attempt per cloud entry of the chain, primary model only).
  # PR5: daily cloud budgets per task, calls and estimated tokens (0 = no limit; Llm::Budget).
  %w[summary scan judge consolidation].each do |task|
    field :"llm_budget_#{task}_calls", default: 0, type: :integer,
                                       validates: { numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1_000_000 } }
    field :"llm_budget_#{task}_tokens", default: 0, type: :integer,
                                        validates: { numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1_000_000_000 } }
  end
  field :llm_inline_cloud_tasks, default: "", type: :string
  field :llm_inline_cloud_timeout, default: 20, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 5, less_than_or_equal_to: 60 } }

  # Import matching settings
  field :import_observation_duplicate_max_distance, default: 0.35, type: :float,
        validates: { numericality: { greater_than_or_equal_to: 0.2, less_than_or_equal_to: 0.5 } }

  # Project scan settings. project_scan_subfolders is relative to the scan root (ScanRootPolicy);
  # project_scan_roots is the pre-1.54 setting, kept one release only so Settings can show and
  # clear a leftover value (it is ignored).
  field :project_scan_subfolders, default: "Projects", type: :string
  field :project_scan_roots, default: [ Dir.pwd, Dir.home, Dir.tmpdir ].join(","), type: :string
  field :enable_project_scan_validation, default: true, type: :boolean
  field :project_scan_validation_batch_size, default: 5, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1000 } }
  # F-3: the answer budget of one scan part (sent as num_predict), the most parts one scan sends
  # and the token estimate the parts are sized with.
  field :project_scan_chunk_output_tokens, default: 2048, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 512, less_than_or_equal_to: 8192 } }
  field :project_scan_max_chunks, default: 16, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 1, less_than_or_equal_to: 64 } }
  # The scan's token estimate: lower it when a model's tokenizer is denser (smaller, more parts).
  field :project_scan_bytes_per_token, default: 3.0, type: :float,
        validates: { numericality: { greater_than_or_equal_to: 2.0, less_than_or_equal_to: 6.0 } }
  # 1.76.0: how close (cosine distance) a scanned fact may be to one its entity already holds and
  # still count as the same fact reworded, so a rescan doesn't add it again.
  field :project_scan_fact_duplicate_max_distance, default: 0.2, type: :float,
        validates: { numericality: { greater_than_or_equal_to: 0.05, less_than_or_equal_to: 0.4 } }

  # Compaction review row retention (approved/dismissed rows are pruned after N days)
  field :compaction_review_row_retention_days, default: 30, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 365 } }

  # Review queue limits (UI-5a). Read uncached through review_number, clamped to REVIEW_NUMBERS;
  # the Settings panel for them arrives with UI-5b.
  field :review_backlog_ceiling, default: 300, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 50, less_than_or_equal_to: 5000 } }
  field :review_attention_threshold, default: 40, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 1, less_than_or_equal_to: 100 } }

  # Review policies (UI-5a, ReviewPolicyRunner): hygiene policies start on, auto-apply starts off.
  field :enable_review_policy_dangling, default: true, type: :boolean
  field :enable_review_policy_no_shared_subject, default: true, type: :boolean
  field :enable_review_policy_no_longer_flagged, default: true, type: :boolean
  field :enable_review_policy_still_qualifies, default: true, type: :boolean
  field :enable_review_policy_expire_low_confidence, default: true, type: :boolean
  field :review_expire_low_confidence_days, default: 30, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 7, less_than_or_equal_to: 365 } }
  field :enable_auto_apply_relationships, default: false, type: :boolean
  field :auto_apply_relationship_min_confidence, default: 0.9, type: :float,
        validates: { numericality: { greater_than_or_equal_to: 0.8, less_than_or_equal_to: 1.0 } }
  field :enable_auto_apply_expired_validity, default: false, type: :boolean
  # Fact supersede (1.64.0): how close (cosine) an observation must be to a source fact to be a
  # candidate. Wider than the contradiction 0.35: a supersede usually differs in its key term.
  field :fact_supersede_max_distance, default: 0.45, type: :float,
        validates: { numericality: { greater_than_or_equal_to: 0.2, less_than_or_equal_to: 0.6 } }
  # Dream State R4-2 (TopicLabels::Pairing; answer 46): a theme on more than this percent of a project's labelled
  # facts doesn't count for pairing there. 100 is off. Only used with knowledge consolidation on.
  field :pairing_theme_max_percent, default: 35, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 10, less_than_or_equal_to: 100 } }
  # Off by default; when on, only confident, unguarded, scoped rows of operator-confirmed facts.
  field :enable_auto_apply_fact_supersede, default: false, type: :boolean
  field :auto_apply_fact_supersede_min_confidence, default: 0.9, type: :float,
        validates: { numericality: { greater_than_or_equal_to: 0.8, less_than_or_equal_to: 0.99 } }
  # Auto-resolve value changes (1.92.0, ReviewPolicies::AutoApplyContradiction). On by default for the
  # key-value class only: one "Key: value" line each, the same key, one changed value. Sentences that
  # differ in 1-2 values (free text) are applied only with the second toggle, within the two limits.
  field :enable_auto_apply_contradiction, default: true, type: :boolean
  field :auto_apply_contradiction_free_text, default: false, type: :boolean
  field :auto_apply_contradiction_max_distance, default: 0.10, type: :float,
        validates: { numericality: { greater_than_or_equal_to: 0.02, less_than_or_equal_to: 0.15 } }
  field :auto_apply_contradiction_max_tokens, default: 2, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 1, less_than_or_equal_to: 2 } }
  # Dream State R1b (ReviewPolicies::AutoApplyRelationRetype): applies relation_retype "swap" rows
  # with no ownership signal. Off by default.
  field :enable_auto_apply_relation_retype, default: false, type: :boolean
  # Relation lifecycle, R2-3 (ReviewPolicies::AutoApplyRelationReview): ends a Project's depends_on
  # from its relation_review row when the fact names the entity as what was removed. Off by default.
  field :enable_auto_apply_relation_review, default: false, type: :boolean
  # Dream State R1b: the entity types a project uses rather than owns (DependencyLikeTypes), a
  # comma-separated list matched by canonical type. Blank: none.
  DEPENDENCY_LIKE_TYPES_DEFAULT = "Framework, Gem, Tool, SoftwareLibrary, TestFramework"
  field :dependency_like_types, default: DEPENDENCY_LIKE_TYPES_DEFAULT, type: :string
  # Dream State R3-1: the entity types that record work or knowledge rather than code
  # (DiscoveryKnowledgeTypes), matched like dependency_like_types. Blank: none.
  DISCOVERY_KNOWLEDGE_TYPES_DEFAULT = "Task, Issue, PossibleSolution, Step, Feature, BestPractice, TaskList, Workflow, " \
                                      "ProjectPlan, Error, Documentation"
  field :discovery_knowledge_types, default: DISCOVERY_KNOWLEDGE_TYPES_DEFAULT, type: :string
  # Dream State R3-2 (RelationVerbAdoption): a verb becomes a candidate when its main shape has this many
  # uses from this many holders, holding this percent of its uses (answers 14 and 28). Bounds inclusive.
  field :relation_verb_min_count, default: 3, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 1, less_than_or_equal_to: 100 } }
  field :relation_verb_min_holders, default: 3, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 1, less_than_or_equal_to: 50 } }
  field :relation_verb_min_consistency, default: 70, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 50, less_than_or_equal_to: 100 } }
  # Dream State R3-3a (RelationLinkWriter, RelationLinkReverts; answer 15): the switch that writes the edges of
  # confirmed verbs (off by default), the edges a run writes at most, and the share of a verb's edges people
  # removed that suspends it (inclusive, counted from RelationLinkReverts::MIN_APPLIED edges).
  field :relation_links_auto_apply, default: false, type: :boolean
  field :relation_links_per_run, default: 100, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 1, less_than_or_equal_to: 1000 } }
  field :relation_verb_max_revert_rate, default: 20, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 1, less_than_or_equal_to: 100 } }

  # Default and accepted range of each numeric review setting.
  REVIEW_NUMBERS = {
    "review_backlog_ceiling" => [ 300, 50..5000 ],
    "review_attention_threshold" => [ 40, 1..100 ],
    "review_expire_low_confidence_days" => [ 30, 7..365 ],
    "auto_apply_relationship_min_confidence" => [ 0.9, 0.8..1.0 ],
    "fact_supersede_max_distance" => [ 0.45, 0.2..0.6 ],
    "pairing_theme_max_percent" => [ 35, 10..100 ],
    "auto_apply_fact_supersede_min_confidence" => [ 0.9, 0.8..0.99 ],
    "auto_apply_contradiction_max_distance" => [ 0.10, 0.02..0.15 ],
    "auto_apply_contradiction_max_tokens" => [ 2, 1..2 ],
    "relation_verb_min_count" => [ 3, 1..100 ],
    "relation_verb_min_holders" => [ 3, 1..50 ],
    "relation_verb_min_consistency" => [ 70, 50..100 ],
    "relation_links_per_run" => [ 100, 1..1000 ],
    "relation_verb_max_revert_rate" => [ 20, 1..100 ]
  }.freeze
  # Boolean review settings that aren't a policy's own toggle, with their defaults.
  REVIEW_FLAGS = { "auto_apply_contradiction_free_text" => false, "relation_links_auto_apply" => false }.freeze
  # String review settings, with their defaults (Settings › Review policies).
  REVIEW_STRINGS = { "dependency_like_types" => DEPENDENCY_LIKE_TYPES_DEFAULT,
                     "discovery_knowledge_types" => DISCOVERY_KNOWLEDGE_TYPES_DEFAULT }.freeze
  # Each review policy's toggle and its default (snooze_expiry always runs).
  REVIEW_POLICY_TOGGLES = {
    "dangling" => [ "enable_review_policy_dangling", true ],
    "no_shared_subject" => [ "enable_review_policy_no_shared_subject", true ],
    "no_longer_flagged" => [ "enable_review_policy_no_longer_flagged", true ],
    "still_qualifies" => [ "enable_review_policy_still_qualifies", true ],
    "expire_low_confidence" => [ "enable_review_policy_expire_low_confidence", true ],
    "auto_apply_relationships" => [ "enable_auto_apply_relationships", false ],
    "auto_apply_expired_validity" => [ "enable_auto_apply_expired_validity", false ],
    "auto_apply_fact_supersede" => [ "enable_auto_apply_fact_supersede", false ],
    "auto_apply_contradiction" => [ "enable_auto_apply_contradiction", true ],
    "auto_apply_relation_retype" => [ "enable_auto_apply_relation_retype", false ],
    "auto_apply_relation_review" => [ "enable_auto_apply_relation_review", false ]
  }.freeze

  # MCP tool invocation retention (zero disables automatic pruning)
  field :tool_invocation_retention_days, default: 90, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 3650 } }
  # 1.103.0: progress rows of finished operations (OperationProgress.expired; zero keeps them all)
  field :operation_progress_retention_days, default: 90, type: :integer,
        validates: { numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 3650 } }

  # Additive MCP allowlists (UI-2a); not secrets. ENV entries can't be removed here. Read uncached
  # through GraphMem::McpAccessLists and applied with OfficialMcp.refresh_access!.
  field :mcp_extra_allowed_ips, default: "", type: :string
  field :mcp_extra_allowed_hosts, default: "", type: :string
  field :mcp_extra_allowed_origins, default: "", type: :string

  def self.embedding_backfill_schedule_cron
    yaml = YAML.safe_load_file(
      Rails.root.join("config", "recurring.yml"),
      aliases: true
    )
    env_config = yaml[Rails.env] || {}
    schedules = env_config.filter_map do |_key, entry|
      entry["schedule"] if entry.is_a?(Hash) && entry["class"] == "EmbeddingScheduledBackfillJob"
    end
    schedules.presence&.join(", ") || "N/A"
  rescue StandardError => e
    Rails.logger.warn("Failed to read embedding backfill schedules from recurring.yml: #{e.message}")
    "N/A"
  end

  def self.scheduled_embedding_backfill_enabled?
    read_boolean_setting("enable_scheduled_embedding_backfill")
  end

  # The folders scans may use, as real paths (thin delegate kept for existing callers).
  #
  # @return [Array<String>]
  def self.project_scan_root_paths
    ScanRootPolicy.allowed_roots.map { |root| root[:path] }
  end

  # The subfolder filter, read straight from the table so every process (Puma, Solid Queue,
  # the stdio runner) sees a change on its next call, with no cache in between.
  #
  # @return [String] the raw comma/newline-separated value ("Projects" when unset)
  def self.project_scan_subfolders_raw
    raw = connection.select_value(
      sanitize_sql([ "SELECT value FROM #{table_name} WHERE var = ?", "project_scan_subfolders" ])
    )
    return "Projects" if raw.nil?

    YAML.safe_load(raw.to_s).to_s
  rescue StandardError
    "Projects"
  end

  # A string setting read straight from the table, bypassing the cache. Raises when the database
  # is unreachable; callers that run at boot rescue.
  #
  # @param var [String] the setting key
  # @return [String] the stored value, or "" when unset
  def self.uncached_string(var)
    raw = connection.select_value(sanitize_sql([ "SELECT value FROM #{table_name} WHERE var = ?", var ]))
    raw.nil? ? "" : YAML.safe_load(raw.to_s).to_s
  end

  # A stored pre-1.54 project_scan_roots value that is now ignored, or nil.
  #
  # @return [String, nil]
  def self.legacy_project_scan_roots
    raw = connection.select_value(
      sanitize_sql([ "SELECT value FROM #{table_name} WHERE var = ?", "project_scan_roots" ])
    )
    raw && YAML.safe_load(raw.to_s).to_s.presence
  rescue StandardError
    nil
  end

  def self.backup_schedule_cron
    yaml = YAML.safe_load_file(
      Rails.root.join("config", "recurring.yml"),
      aliases: true
    )
    env_config = yaml[Rails.env] || {}
    schedules = env_config.filter_map do |_key, entry|
      entry["schedule"] if entry.is_a?(Hash) && entry["class"] == "DatabaseBackupJob"
    end
    schedules.presence&.join(", ") || "N/A"
  rescue StandardError => e
    Rails.logger.warn("Failed to read backup schedules from recurring.yml: #{e.message}")
    "N/A"
  end

  def self.backup_config
    {
      folder_path: backup_folder_path,
      keep_max: backup_keep_max,
      schedule_cron: backup_schedule_cron,
      enabled: enable_scheduled_backups
    }
  end

  # Bypass process-local cache so Solid Queue workers see UI changes immediately.
  def self.scheduled_backups_enabled?
    read_boolean_setting("enable_scheduled_backups")
  end

  # Whether ScheduledRunCatchUpJob may start a scheduled run (read uncached, like the other job switches).
  #
  # @return [Boolean] true unless turned off in System › Settings
  def self.scheduled_run_catch_up_enabled?
    read_boolean_setting("scheduled_run_catch_up_enabled", default: true)
  end

  # Uncached read of an idle-trigger number (R3-3b), clamped to its range like review_number.
  # @param name [String, Symbol] a key of SCHEDULED_RUN_NUMBERS
  # @return [Integer]
  def self.scheduled_run_number(name)
    default, range = SCHEDULED_RUN_NUMBERS.fetch(name.to_s)
    clamped_number(name.to_s, default, range)
  end

  # Read from the database each time (servers are built from it, and a save compares before/after).
  # @return [Boolean]
  def self.mcp_apps_enabled?
    read_boolean_setting("mcp_apps_enabled", default: true)
  end

  # Read from the database each time, like mcp_apps_enabled?.
  # @return [Boolean] false unless turned on in System › Settings
  def self.mcp_skills_enabled?
    read_boolean_setting("mcp_skills_enabled", default: false)
  end

  # Whether suggest_merges may use the HNSW index for each entity's candidates (SuggestMergesScan), read
  # uncached so every process (Puma, the MCP server, Solid Queue) sees a change on its next call. Any
  # value other than "ann" means exact, and so does a failed read. Search never reads it.
  #
  # @return [Boolean] true only when suggest_merges_mode is "ann"
  def self.suggest_merges_ann?
    uncached_string("suggest_merges_mode") == "ann"
  rescue StandardError
    false
  end

  # The wall-clock budget of one suggest_merges call (SuggestMergesScan), read uncached and clamped to
  # SUGGEST_MERGES_BUDGET's range (a value written outside it, e.g. from the console, can't make a call
  # run for hours); the default when unset, unreadable or not a number.
  #
  # @return [Integer] seconds, 1-600
  def self.suggest_merges_budget_seconds
    default, range = SUGGEST_MERGES_BUDGET
    raw = connection.select_value(sanitize_sql([ "SELECT value FROM #{table_name} WHERE var = ?", "suggest_merges_time_budget_seconds" ]))
    value = raw.nil? ? default : YAML.safe_load(raw.to_s)
    (value.is_a?(Numeric) ? value.to_i : default).clamp(range.min, range.max)
  rescue StandardError
    default
  end

  # What one search reads (HybridSearchStrategy, SubgraphSearchService): the two FULLTEXT switches and the weight
  # of each hybrid search channel, uncached so every process (Puma, the MCP server, Solid Queue) sees a change on
  # its next search, and in one statement, so a search costs one settings query, as before the switches existed.
  # A switch is on only when stored as true. Each weight is clamped to SEARCH_WEIGHT's range (a value written
  # outside it, e.g. from the console, can't push a channel past it); a missing, unreadable or non-numeric value
  # is the channel's default (SEARCH_WEIGHT_DEFAULTS: 1.0, which leaves the ranking as it was, or a FULLTEXT
  # channel's). A failed read is both switches off and every default: search as before the channels.
  #
  # @return [SearchSettings] the switches and a weight (a 0.0-3.0 float) per SEARCH_WEIGHT_CHANNELS entry
  def self.search_settings
    stored = connection.select_rows(sanitize_sql([ "SELECT var, value FROM #{table_name} WHERE var IN (?)", SEARCH_SETTING_VARS ]))
                       .to_h { |var, raw| [ var, stored_setting_value(raw) ] }
    range = SEARCH_WEIGHT.last
    weights = SEARCH_WEIGHT_DEFAULTS.to_h do |channel, default|
      value = stored.fetch("search_weight_#{channel}", default)
      value = value.is_a?(Numeric) && value.to_f.finite? ? value.to_f : default
      [ channel.to_sym, value.clamp(range.min, range.max).to_f ]
    end
    SearchSettings.new(**SEARCH_SWITCHES.to_h { |var, channel| [ channel, stored[var] == true ] }, weights: weights)
  rescue StandardError
    SearchSettings.new(fulltext: false, observation_fulltext: false, weights: SEARCH_WEIGHT_DEFAULTS.transform_keys(&:to_sym))
  end

  # The weights of search_settings (one settings query).
  #
  # @return [Hash{Symbol => Float}] a weight (0.0-3.0) per SEARCH_WEIGHT_CHANNELS entry, e.g. `{ text: 1.0, ... }`
  def self.search_weights = search_settings.weights

  # The entity FULLTEXT switch of search_settings (one settings query).
  #
  # @return [Boolean] false unless turned on in Settings › Search
  def self.search_fulltext_enabled? = search_settings.fulltext

  # The facts' FULLTEXT switch of search_settings (one settings query).
  #
  # @return [Boolean] false unless turned on in Settings › Search
  def self.search_fulltext_observations_enabled? = search_settings.observation_fulltext

  # Read uncached, like the other job switches (R4-1a).
  # @return [Boolean] false unless turned on in Settings › Feature flags
  def self.knowledge_consolidation_enabled?
    read_boolean_setting("knowledge_consolidation_enabled", default: false)
  end

  # @return [Boolean] whether the pass also labels projects only Ollama may answer (read uncached)
  def self.knowledge_consolidation_local_llm?
    read_boolean_setting("knowledge_consolidation_local_llm", default: false)
  end

  # @return [Array<String>] the Project root names knowledge_consolidation_projects lists, downcased (none: all)
  def self.knowledge_consolidation_project_names
    uncached_string("knowledge_consolidation_projects").split(",").map { |name| name.strip.downcase }.reject(&:empty?)
  end

  # @return [Integer] the seconds one knowledge consolidation LLM call may take, read uncached, clamped to 30-600
  def self.knowledge_consolidation_timeout_seconds
    default, range = KNOWLEDGE_CONSOLIDATION_TIMEOUT
    clamped_number("knowledge_consolidation_timeout", default, range)
  end

  # @return [Integer] the active facts past which `get_entities` loads an entity outline-first, read uncached; 0 is off
  def self.topic_outline_only_over_facts
    default, range = TOPIC_OUTLINE_ONLY_OVER
    clamped_number("topic_outline_only_over", default, range)
  end

  def self.dream_state_compactor_enabled?
    read_boolean_setting("enable_dream_state_compactor", default: true)
  end

  def self.garbage_collector_enabled?
    read_boolean_setting("enable_garbage_collector", default: true)
  end

  def self.contradiction_detection_enabled?
    read_boolean_setting("enable_contradiction_detection", default: true)
  end

  def self.stale_memory_scan_enabled?
    read_boolean_setting("enable_stale_memory_scan", default: true)
  end

  # Read uncached on every request, so turning it off signs guests out on their next click.
  def self.guest_access_enabled?
    read_boolean_setting("enable_guest_access", default: true)
  end

  def self.llm_summarization_enabled?
    read_boolean_setting("enable_llm_summarization", default: false)
  end

  def self.project_scan_validation_enabled?
    read_boolean_setting("enable_project_scan_validation", default: true)
  end

  def self.project_scan_validation_batch_size
    raw = connection.select_value(
      sanitize_sql([ "SELECT value FROM #{table_name} WHERE var = ?", "project_scan_validation_batch_size" ])
    )
    return 5 if raw.nil?

    YAML.safe_load(raw.to_s).to_i.clamp(0, 1000)
  rescue StandardError
    5
  end

  # Uncached: a policy toggle takes effect on the next run.
  # @param policy [String, Symbol] a key of REVIEW_POLICY_TOGGLES
  # @return [Boolean]
  def self.review_policy_enabled?(policy)
    var, default = REVIEW_POLICY_TOGGLES.fetch(policy.to_s)
    read_boolean_setting(var, default: default)
  end

  # Uncached read of a boolean review setting that isn't a policy toggle.
  # @param name [String, Symbol] a key of REVIEW_FLAGS
  # @return [Boolean]
  def self.review_flag?(name)
    read_boolean_setting(name.to_s, default: REVIEW_FLAGS.fetch(name.to_s))
  end

  # Uncached read of the dependency-like types list (DependencyLikeTypes.current): every process
  # (Puma, Solid Queue) sees a change on its next call.
  # @return [String] the stored comma-separated list, the default when unset ("" means none)
  def self.dependency_like_types_list = review_string("dependency_like_types")

  # Uncached read of the knowledge types list (DiscoveryKnowledgeTypes.current), as above.
  # @return [String] the stored comma-separated list, the default when unset ("" means none)
  def self.discovery_knowledge_types_list = review_string("discovery_knowledge_types")

  # Uncached read of a string review setting.
  # @param name [String] a key of REVIEW_STRINGS
  # @return [String] the stored value, its default when unset
  def self.review_string(name)
    default = REVIEW_STRINGS.fetch(name)
    raw = connection.select_value(sanitize_sql([ "SELECT value FROM #{table_name} WHERE var = ?", name ]))
    raw.nil? ? default : YAML.safe_load(raw.to_s).to_s
  rescue StandardError
    default
  end

  # Uncached read of a numeric review setting, clamped to its range (a value written outside the
  # range, e.g. from the console, can't push a limit past it).
  # @param name [String, Symbol] a key of REVIEW_NUMBERS
  # @return [Numeric]
  def self.review_number(name)
    default, range = REVIEW_NUMBERS.fetch(name.to_s)
    clamped_number(name.to_s, default, range)
  end

  # @return [Numeric] the stored number read uncached, the default when unset or unreadable, clamped to range
  def self.clamped_number(var, default, range)
    raw = connection.select_value(sanitize_sql([ "SELECT value FROM #{table_name} WHERE var = ?", var ]))
    value = raw.nil? ? default : YAML.safe_load(raw.to_s)
    value = default unless value.is_a?(Numeric)
    value = default.is_a?(Integer) ? value.to_i : value.to_f
    value.clamp(range.min, range.max)
  rescue StandardError
    default
  end
  private_class_method :clamped_number

  def self.read_boolean_setting(var_name, default: false)
    raw = connection.select_value(
      sanitize_sql([ "SELECT value FROM #{table_name} WHERE var = ?", var_name ])
    )
    return default if raw.nil?

    YAML.safe_load(raw.to_s) == true
  end
  private_class_method :read_boolean_setting

  # A stored value as YAML reads it, nil when it can't be read (so one bad row costs only its own setting).
  def self.stored_setting_value(raw)
    YAML.safe_load(raw.to_s)
  rescue StandardError
    nil
  end
  private_class_method :stored_setting_value
end
