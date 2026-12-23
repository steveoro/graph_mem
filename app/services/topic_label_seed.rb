# frozen_string_literal: true

# The topic vocabulary's seed (Dream State R4-1a, docs/plans/done/knowledge-consolidation-plan.md item 4): the 16
# aspects (the closed list, fixed in code) and 32 themes, `source: seed`, `status: adopted`, each its own key, and since
# R4-3b their 46 built-in aliases (answer 49), `variant` rows of the group "theme", an aspect's too.
# Written by a service rather than a migration (a schema load carries no data), at the start of each pass and before
# an agent's write maps its first label (TopicLabels::AgentWrite), idempotent as RelationVerbSeed.ensure!. A seed is
# found by key, a variant's included, so a row the operator renamed, merged, ignored or restored is never written again;
# an undecided learned row with a seed's key becomes the seed, and one with an alias's key the alias.
#
#   TopicLabelSeed.ensure!                     # => 94 the first time, 0 after
#   TopicLabelSeed.seed_key?("factories")      # => true
class TopicLabelSeed
  ASPECTS = [ "architecture", "implementation", "testing", "deployment", "convention", "data model", "security",
              "performance", "configuration", "documentation", "release", "ci", "dependency", "monitoring",
              "user interface", "api" ].freeze
  THEMES = [ "factory", "fixture", "mock", "migration", "schema", "validation", "routing", "controller", "view",
             "background job", "scheduling", "cache", "search", "authentication", "authorization", "logging",
             "error handling", "email", "file upload", "localization", "command line", "container", "backup",
             "environment variable", "secret", "linting", "code review", "changelog", "versioning", "branching",
             "pull request", "upgrade" ].freeze
  SEEDS = (ASPECTS.map { |label| [ label, "aspect" ] } + THEMES.map { |label| [ label, "theme" ] }).freeze
  # Other names people and agents use for a seed.
  ALIASES = {
    "documentation" => [ "docs" ], "testing" => [ "test", "spec", "unit test", "test suite" ], "user interface" => [ "ui", "frontend" ],
    "deployment" => [ "deploy", "rollout" ], "release" => [ "release process", "release flow", "releasing" ],
    "ci" => [ "ci pipeline", "continuous integration" ], "configuration" => [ "config", "settings" ], "performance" => [ "perf" ],
    "authentication" => [ "auth", "login", "sign in" ], "authorization" => [ "permission", "access control" ],
    "background job" => [ "job", "worker" ], "scheduling" => [ "cron" ], "cache" => [ "caching" ],
    "migration" => [ "db migration", "database migration" ], "schema" => [ "db schema", "database schema" ],
    "error handling" => [ "exception handling" ], "localization" => [ "i18n", "translation", "internationalization" ],
    "command line" => [ "cli" ], "container" => [ "docker" ], "environment variable" => [ "env var" ], "secret" => [ "credentials" ],
    "linting" => [ "lint" ], "mock" => [ "stub", "test double" ], "pull request" => [ "pr" ], "code review" => [ "pr review" ],
    "versioning" => [ "version bump" ], "email" => [ "mailer" ], "file upload" => [ "attachment" ]
  }.freeze
  KEYS = SEEDS.to_set { |label, _group| TopicLabel.key_for(label) }.freeze
  ALIAS_KEYS = ALIASES.values.flatten.to_set { |name| TopicLabel.key_for(name) }.freeze

  class << self
    # @param text [String]
    # @return [Boolean] whether the text's key is a seed's or a built-in alias's
    def seed_key?(text) = KEYS.include?(TopicLabel.key_for(text)) || alias_key?(text)

    # @param text [String]
    # @return [Boolean] whether the text's key is a built-in alias's
    def alias_key?(text) = ALIAS_KEYS.include?(TopicLabel.key_for(text))

    # @return [Integer] the rows written
    def ensure!
      # By key: a renamed seed leaves two rows with source "seed" (the new form and the old key's variant).
      keys = [ *KEYS, *ALIAS_KEYS ]
      return 0 if TopicLabel.where(source: "seed", key: keys).count >= keys.size

      existing = TopicLabel.where(key: keys).index_by(&:key)
      SEEDS.count { |label, group| write(existing, label, label_group: group, status: "adopted") } + write_aliases(existing)
    end

    private

    # Each alias on its seed's row, wherever that now reads. The operator's own theme with an alias's name stays, and so
    # does one the seed was merged into.
    def write_aliases(existing)
      match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
      ALIASES.sum do |seed, names|
        target = match.label_named(seed)
        names.count do |name|
          row = existing[TopicLabel.key_for(name)]
          next false if row && (row.source == "operator" || match.canonical(target).id == row.id)

          write(existing, name, label_group: "theme", status: "variant", variant_of: target)
        end
      end
    end

    def write(existing, label, **attributes)
      row = existing[TopicLabel.key_for(label)]
      return false if row && (row.seed? || row.decided_at || row.variant? || row.ignored?)
      return row.update!(label: label, source: "seed", decided_by: nil, **attributes) if row

      TopicLabel.write_or_find!(label, source: "seed", **attributes).seed?
    end
  end
end
