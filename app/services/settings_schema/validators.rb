# frozen_string_literal: true

class SettingsSchema
  # The per-field checks that lived in Operator::SettingsController until UI-7, unchanged: same
  # messages, same accepted values. Each takes the posted value (nil when the key wasn't posted)
  # and returns `[message, value]`: message is nil when the value is accepted, and value is what
  # to store (the posted value, or its normalized form).
  module Validators
    module_function

    def embedding_provider(raw)
      [ (I18n.t("system.settings.embeddings.invalid_provider") unless EmbeddingConfig.valid_provider?(raw.to_s)), raw ]
    end

    def embedding_dims(raw)
      dims = raw.to_i
      [ (I18n.t("system.settings.embeddings.invalid_dims") if dims.positive? && (dims < 1 || dims > 4096)), raw ]
    end

    def http_url_embedding(raw)
      [ (I18n.t("system.settings.embeddings.invalid_url") unless blank_or_http_url?(raw)), raw ]
    end

    def summary_provider(raw)
      [ (I18n.t("system.settings.summaries.invalid_provider") unless SummarizationConfig.valid_provider?(raw.to_s)), raw ]
    end

    def summary_timeout(raw)
      timeout = raw.to_i
      [ (I18n.t("system.settings.summaries.invalid_timeout") if timeout.positive? && (timeout < 1 || timeout > 300)), raw ]
    end

    def summary_max_tokens(raw)
      max_tokens = raw.to_i
      [ (I18n.t("system.settings.summaries.invalid_max_tokens") if max_tokens.positive? && (max_tokens < 16 || max_tokens > 4096)), raw ]
    end

    def summary_num_ctx(raw)
      num_ctx = raw.to_i
      invalid = num_ctx.positive? && !SummarizationConfig::NUM_CTX_RANGE.cover?(num_ctx)
      [ (I18n.t("system.settings.summaries.invalid_num_ctx") if invalid), raw ]
    end

    def summary_observations_per_entity(raw)
      per_entity = raw.to_s
      invalid = per_entity.present? && (per_entity.to_i.negative? || per_entity.to_i > 100)
      [ (I18n.t("system.settings.summaries.invalid_observations_per_entity") if invalid), raw ]
    end

    # Agent-CLI PR4: one of Llm::Router::CHAIN_VALUES; blank stores the default, "ollama".
    def llm_chain(raw)
      value = raw.to_s.strip.presence || Llm::Router::DEFAULT_CHAIN
      [ (I18n.t("system.settings.summaries.invalid_chain") unless Llm::Router::CHAIN_VALUES.include?(value)), value ]
    end

    # Agent-CLI PR4: blank, or a profile the bridge ships.
    def llm_agent_cli_profile(raw)
      value = raw.to_s.strip
      [ (I18n.t("system.settings.summaries.invalid_agent_cli_profile") unless value.empty? || Llm::AgentCliProvider::PROFILES.include?(value)), value ]
    end

    # Agent-CLI PR4: blank, or a short model identifier (no leading dash: it would read as a flag).
    def llm_agent_cli_model(raw)
      value = raw.to_s.strip
      [ (I18n.t("system.settings.summaries.invalid_agent_cli_model") unless value.empty? || value.match?(Llm::AgentCliProvider::MODEL_PATTERN)), value ]
    end

    # Agent-CLI PR5: blank, or up to three comma-separated model identifiers (stored normalized).
    def llm_backup_models(raw)
      models = Llm::Chain.split_models(raw)
      valid = models.size <= Llm::Chain::MAX_BACKUPS && models.uniq.size == models.size &&
              models.all? { |model| model.match?(Llm::AgentCliProvider::MODEL_PATTERN) }
      [ (I18n.t("system.settings.summaries.invalid_backup_models") unless valid), models.join(",") ]
    end

    # Agent-CLI PR5: blank (no request ever waits on the bridge) or "summary".
    def llm_inline_cloud_tasks(raw)
      value = raw.to_s.strip
      [ (I18n.t("system.settings.summaries.invalid_inline_cloud_tasks") unless [ "", "summary" ].include?(value)), value ]
    end

    # 1.98.0 (suggest_merges_mode): "exact" or "ann"; blank (the select's "use default" option) stores
    # "exact".
    def vector_lookup_mode(raw)
      value = raw.to_s.strip.presence || AppSettings::VECTOR_LOOKUP_MODES.first
      [ (I18n.t("system.settings.embeddings.invalid_vector_lookup_mode") unless AppSettings::VECTOR_LOOKUP_MODES.include?(value)), value ]
    end

    # 1.98.0 (the search weights): a plain decimal number, 0 to 3 (the range check follows). Blank and
    # anything `to_f` would read as 0 (abc, NaN, Infinity, 0x2, 0,5) are refused, not stored as "counts
    # nothing". Not posted (nil) is left alone.
    SEARCH_WEIGHT_FORMAT = /\A-?\d+(\.\d+)?\z/

    def search_weight(raw)
      return [ nil, raw ] if raw.nil?

      text = raw.to_s.strip
      number = Float(text, exception: false) if text.match?(SEARCH_WEIGHT_FORMAT)
      [ (I18n.t("system.settings.search.invalid_weight") unless number&.finite?), raw ]
    end

    def http_url_summary(raw)
      [ (I18n.t("system.settings.summaries.invalid_url") unless blank_or_http_url?(raw)), raw ]
    end

    def import_distance(raw)
      [ (I18n.t("system.settings.imports.invalid_observation_duplicate_max_distance") unless raw.to_f.between?(0.2, 0.5)), raw ]
    end

    # Validates the subfolder filter entry by entry (PR-0 §0.2) and stores the entries relative to
    # the scan root. A blank filter is allowed (the whole home, minus the denylist); a folder that
    # doesn't exist yet is saved and shown as missing.
    def project_scan_subfolders(raw)
      return [ nil, raw ] if raw.nil?

      roots = ScanRootPolicy.hard_roots.filter_map { |root| root[:path] unless root[:error] }
      entries = ScanRootPolicy::Subfolders.parse(raw, hard_roots: roots)
      errors = entries.select { |entry| entry[:error] }.map { |entry| "#{entry[:input]} #{entry[:error]}" }
      return [ I18n.t("system.settings.project_scans.invalid_subfolders", errors: errors.join("; ")), raw ] if errors.any?

      [ nil, ScanRootPolicy::Subfolders.join(entries.map { |entry| entry[:path] }) ]
    end

    # Dream State R1b: a comma-separated list of entity types (DependencyLikeTypes.check), stored
    # normalized ("Framework, Gem, Tool"); blank is allowed (no type is dependency-like).
    def dependency_like_types(raw) = entity_types(raw, DependencyLikeTypes, "invalid_dependency_like_types")

    # Dream State R3-1: the knowledge types, checked the same way; blank is allowed (validation then
    # checks every entity).
    def discovery_knowledge_types(raw) = entity_types(raw, DiscoveryKnowledgeTypes, "invalid_discovery_knowledge_types")

    # @param list [Class] DependencyLikeTypes or a subclass (its .check)
    # @param message [String] the review_policies message naming the refused entries
    def entity_types(raw, list, message)
      return [ nil, raw ] if raw.nil?

      refused, value = list.check(raw)
      [ (I18n.t("system.settings.review_policies.#{message}", entries: refused.join(", ")) if refused.any?), value ]
    end

    def blank_or_http_url?(raw)
      url = raw.to_s.strip
      return true if url.blank?

      uri = URI.parse(url)
      uri.is_a?(URI::HTTP) && uri.host.present?
    rescue URI::InvalidURIError
      false
    end
  end
end
