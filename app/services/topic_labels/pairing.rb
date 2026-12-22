# frozen_string_literal: true

module TopicLabels
  # Whether two facts may pair for "outdated" or "contradiction", by their themes (Dream State R4-2,
  # docs/plans/knowledge-consolidation-plan.md item 7). The one place the rule lives: FactSupersede::Candidates (its
  # `resolutions` mode too), FactSupersede::ContradictionFallback, ContradictionDetector and ReviewPolicies::ThemeCheck
  # all ask it, only with knowledge consolidation on (.build).
  #
  # - Two facts that both have a theme pair only when they share one that counts. A fact's themes are its own (never
  #   its entity's), whoever gave them, each read as its canonical label; an ignored one and an aspect don't count.
  # - A fact with no theme pairs as it did before.
  # - The near bypass (answer 34): two facts within NEAR_BYPASS_DISTANCE pair whatever their themes.
  # - A theme that is too common doesn't count (answer 46): one on more than `pairing_theme_max_percent` percent of
  #   the source fact's project's active facts that have a label. No limit at 100, under THEME_LIMIT_MIN_FACTS such
  #   facts, or for a source fact with no project. A fact whose themes are all too common still has themes: it pairs
  #   within the bypass only.
  #
  # One instance reads the vocabulary, the limit and each project's shares once: pass it around in a loop, and #load
  # the facts first, so no pair costs a query.
  #
  #   pairing = TopicLabels::Pairing.build               # => nil with knowledge consolidation off
  #   pairing.load([ fact, *observations ])
  #   pairing.pairs?(fact, observation, distance: 0.14)  # => false: "host allowlist" and "backup"
  class Pairing
    NEAR_BYPASS_DISTANCE = 0.10
    THEME_LIMIT_MIN_FACTS = 20
    NO_LIMIT = 100
    # Why a pair was refused, for the review rows and the stale scan's outcomes.
    REASON = "the facts share no theme"

    # @return [Pairing, nil] nil with knowledge consolidation off (its callers then pair as before R4-2)
    def self.build = KnowledgeConsolidation.enabled? ? new : nil

    def initialize
      @themes = {}
      @too_common = {}
    end

    # Reads the facts' own themes in one query (again for a fact already read).
    #
    # @param facts [Array<MemoryObservation>]
    # @return [self]
    def load(facts)
      ids = facts.map(&:id)
      held = ids.empty? ? {} : TopicAssignment.where(memory_observation_id: ids).pluck(:memory_observation_id, :topic_label_id).group_by(&:first)
      ids.each { |id| @themes[id] = held.fetch(id, []).filter_map { |_id, label_id| theme_id(label_id) }.to_set }
      self
    end

    # @param source [MemoryObservation] the source fact, or the newer one of two that have none (its project's limit
    #   applies); its entity loaded
    # @param other [MemoryObservation]
    # @param distance [Float, nil] their cosine distance (nil: not found by vector, so not near)
    # @return [Boolean]
    def pairs?(source, other, distance:)
      mine = themes(source)
      theirs = themes(other)
      return true if mine.empty? || theirs.empty?
      return true if distance && distance <= NEAR_BYPASS_DISTANCE

      shared = mine & theirs
      shared.any? && !shared.subset?(too_common(source.fact_project_id))
    end

    private

    def themes(fact)
      load([ fact ]) unless @themes.key?(fact.id)
      @themes.fetch(fact.id)
    end

    # @return [Integer, nil] the canonical theme's id; nil for an aspect or an ignored label
    def theme_id(label_id)
      label = canonical[label_id]
      label.id if label&.theme?
    end

    # @return [Hash{Integer => TopicLabel}] every label that counts, by the id of each row that reads as it
    def canonical
      @canonical ||= begin
        match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
        match.labels.to_h { |label| [ label.id, match.read(label) ] }.compact
      end
    end

    # @return [Set<Integer>] the themes over the project's limit
    def too_common(project_id)
      return Set.new if project_id.nil? || limit >= NO_LIMIT

      @too_common[project_id] ||= over_limit(project_id)
    end

    # Facts are counted once per canonical label, so a fact that carries a label and its variant counts once.
    def over_limit(project_id)
      labelled = TopicAssignment.joins(memory_observation: :memory_entity).merge(MemoryObservation.active)
                                .merge(MemoryEntity.where(project_id: project_id).or(MemoryEntity.where(id: project_id)))
                                .where(topic_label_id: canonical.keys)
      total = labelled.distinct.count(:memory_observation_id)
      return Set.new if total < THEME_LIMIT_MIN_FACTS

      labelled.group(canonical_column).distinct.count(:memory_observation_id)
              .select { |id, facts| facts * 100 > limit * total && canonical[id]&.theme? }.keys.to_set
    end

    # @return [Arel::Nodes::Node, Arel::Attribute] topic_label_id, a variant's read as its canonical label's
    def canonical_column
      column = TopicAssignment.arel_table[:topic_label_id]
      variants = canonical.reject { |id, label| id == label.id }
      return column if variants.empty?

      variants.reduce(Arel::Nodes::Case.new(column)) { |node, (id, label)| node.when(id).then(label.id) }.else(column)
    end

    def limit = @limit ||= AppSettings.review_number(:pairing_theme_max_percent)
  end
end
