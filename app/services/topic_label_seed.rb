# frozen_string_literal: true

# The topic vocabulary's seed (Dream State R4-1a, docs/plans/knowledge-consolidation-plan.md item 4): the 16
# aspects (the closed list, fixed in code) and 32 themes, `source: seed`, `status: adopted`, each its own key.
# Written by a service rather than a migration (a schema load carries no data), at the start of each pass and before
# an agent's write maps its first label (TopicLabels::AgentWrite), idempotent as RelationVerbSeed.ensure!. A seed is found by key, a variant's included, so a row the operator
# renamed, merged or ignored is never written again; an undecided learned row with a seed's key becomes the seed.
#
#   TopicLabelSeed.ensure!                     # => 48 the first time, 0 after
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
  KEYS = SEEDS.to_set { |label, _group| TopicLabel.key_for(label) }.freeze

  class << self
    # @param text [String]
    # @return [Boolean] whether the text's key is a seed's
    def seed_key?(text) = KEYS.include?(TopicLabel.key_for(text))

    # @return [Integer] the rows written
    def ensure!
      # By key: a renamed seed leaves two rows with source "seed" (the new form and the old key's variant).
      return 0 if TopicLabel.where(source: "seed", key: KEYS.to_a).count >= SEEDS.size

      existing = TopicLabel.where(key: SEEDS.map { |label, _group| TopicLabel.key_for(label) }).index_by(&:key)
      SEEDS.count do |label, group|
        row = existing[TopicLabel.key_for(label)]
        next false if row && (row.seed? || row.decided_at || row.variant? || row.ignored?)

        write(row, label, group)
      end
    end

    private

    def write(row, label, group)
      attributes = { label_group: group, status: "adopted", source: "seed" }
      return row.update!(label: label, **attributes) if row

      TopicLabel.write_or_find!(label, **attributes).seed?
    end
  end
end
