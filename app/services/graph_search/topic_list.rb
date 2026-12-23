# frozen_string_literal: true

class GraphSearch
  # `search` with `list_topics: true` (mode "topic_list"; Dream State R4-3a, docs/plans/done/knowledge-consolidation-plan.md
  # item 5): the labels in use, from every project, not the entities that carry them. With no query the most used
  # first, a project's own before the rest. With one, the labels its words match, by three channels in this order:
  # "key" (the query's key is one of the label's), "name" (every word of one key is a word of the other) and "near"
  # (by meaning: within LOOKUP_DISTANCE, on the vectors the passes cached, so a lookup embeds its query only). A
  # variant's form matches and is listed on its canonical row; an ignored label is never shown. A seed the vocabulary
  # doesn't hold yet is listed from its constant, with its aliases and no counts: this read tool writes no row.
  #
  #   GraphSearch::TopicList.call(query: "release dates", project_id: 12, page: 1, per_page: 20)
  #   # => { mode: "topic_list", results: [ { label: "release", group: "aspect", uses: 140, projects: 6, facts: 22,
  #   #      entities: 3, match: "name" }, … ], pagination: { … }, retrieval: { semantic: true } }
  class TopicList
    # How far a label may be from the query to match by meaning, and the most that do (R4-3a's kickoff numbers).
    LOOKUP_DISTANCE = 0.25
    LOOKUP_NEAR = 5
    REFUSED = "`list_topics` finds labels and takes only `query`, `project_id`, `page` and `per_page`; to find what carries a label, " \
              "pass `topics` instead."
    NOTHING_FOUND = "No label matches these words; try other words, or `list_topics: true` with no `query` for the labels most used."
    NEAR_SKIPPED = "the embedding service gave no vector for the query, so no label was matched by meaning"

    # One label with its forms (its own and its variants').
    Topic = Struct.new(:label, :variants, :count, :match, :distance, :gap) do
      def forms = [ label, *variants ]
    end

    # @param query [String, nil]
    # @param project_id [Integer, nil] a validated Project root's id: rows gain its `facts` and `entities`
    # @param page [Integer] validated, >= 1
    # @param per_page [Integer] validated, 1-100
    # @return [Hash] `{ mode: "topic_list", results:, pagination:, retrieval: }`, with a `next_move` when nothing matches
    def self.call(query:, project_id:, page:, per_page:) = new(query, project_id).call(page, per_page)

    def initialize(query, project_id)
      @query = query
      @effective = TopicLabels::Effective.new
      @counts = project_id && TopicLabels::ProjectMap.new(project_id, effective: @effective).counts
      @topics = topics
    end

    # @return [Hash]
    def call(page, per_page)
      found = @query ? matches : listed
      response = { mode: "topic_list", results: found.drop((page - 1) * per_page).first(per_page).map { |topic| row(topic) },
                   pagination: { total_topics: found.size, per_page: per_page, current_page: page, total_pages: [ (found.size.to_f / per_page).ceil, 1 ].max },
                   retrieval: retrieval }
      response[:next_move] = NOTHING_FOUND if found.empty?
      response
    end

    private

    # @return [Array<Topic>] every label read as itself, and the seeds the vocabulary doesn't hold
    def topics
      rows = @effective.labels
      held = rows.to_set(&:key)
      variants = rows.select(&:variant?).group_by { |row| @effective.read(row)&.id }
      found = rows.select { |row| @effective.read(row)&.id == row.id }.map do |label|
        Topic.new(label: label, variants: variants.fetch(label.id, []), count: @counts&.fetch(label, nil))
      end
      found + TopicLabelSeed::SEEDS.filter_map do |form, group|
        next if held.include?(TopicLabel.key_for(form))

        names = TopicLabelSeed::ALIASES.fetch(form, []).map { |name| unwritten(name, "theme") }.reject { |name| held.include?(name.key) }
        Topic.new(label: unwritten(form, group), variants: names)
      end
    end

    def unwritten(form, group) = TopicLabel.new(key: TopicLabel.key_for(form), label: form, label_group: group, status: "adopted", source: "seed")

    # With no query. A project with no label yet gets the seeds and the adopted ones: no other project's undecided words.
    def listed
      topics = @counts&.empty? ? @topics.reject { |topic| topic.label.status == "counting" } : @topics
      topics.sort_by { |topic| by_use(topic) }
    end

    def by_use(topic) = [ -(topic.count&.facts || 0), -topic.label.uses, topic.label.label ]

    # @return [Array<Topic>] the matching labels, by channel; within "name" the fewest other words first
    def matches
      key = TopicLabel.key_for(@query)
      by_words = @topics.select { |topic| match_words(topic, key) }.sort_by { |topic| [ topic.gap, *by_use(topic) ] }
      by_words + near(@topics.reject(&:match))
    end

    def match_words(topic, key)
      words = key.split
      gaps = topic.forms.filter_map do |form|
        other = form.key.split
        (words - other).size + (other - words).size if words.any? && ((words - other).empty? || (other - words).empty?)
      end
      return false if gaps.empty?

      topic.match = topic.forms.any? { |form| form.key == key } ? "key" : "name"
      topic.gap = topic.match == "key" ? -1 : gaps.min
      true
    end

    # @return [Array<Topic>] the nearest LOOKUP_NEAR of the other labels, by their nearest form
    def near(topics)
      vector = @effective.query_vector(@query)
      return [] unless (@semantic = !vector.nil?)

      cached = @effective.cached_distances(vector, topics.flat_map(&:forms).map(&:label))
      topics.each { |topic| topic.distance = topic.forms.filter_map { |form| cached[form.label] }.min }
      topics.select { |topic| topic.distance && topic.distance <= LOOKUP_DISTANCE }.sort_by { |topic| [ topic.distance, topic.label.label ] }
            .first(LOOKUP_NEAR).each { |topic| topic.match = "near" }
    end

    def retrieval
      return {} unless @query

      @semantic ? { semantic: true } : { semantic: false, near_skipped: NEAR_SKIPPED }
    end

    def row(topic)
      label = topic.label
      { label: label.label, group: label.label_group, uses: (label.uses if label.persisted?), projects: (label.projects if label.persisted?),
        facts: @counts && (topic.count&.facts || 0), entities: @counts && (topic.count&.entities || 0),
        variants: topic.variants.map(&:label).sort.presence, match: topic.match, distance: topic.distance&.round(4) }.compact
    end
  end
end
