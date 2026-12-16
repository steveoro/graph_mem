# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Items 9 and 10: the review rows of the last WINDOW_DAYS, read only. An "outdated by a fact" pair is
  # re-run with the leaf scope (plan item 7): it stays a candidate when the observation sits on the
  # source fact's holder after the dry run, or on a Topic under it (item 3's ancestor rule keeps those
  # related), within the distance; a pair a search term found stays one (the term search stays
  # project-wide). A contradiction pair is dropped by the leaf scope unless one fact's holder is the
  # other's, or a Topic under it.
  #
  #   pairs = Pairs.load(now: Time.current)
  #   pairs.fact_ids # => Set[…], loaded as measure-only facts when inactive
  #   pairs.measure(locate) # => per-row results; `locate` maps a fact id to its node after the dry run
  class Pairs
    WINDOW_DAYS = 28
    KINDS = %w[fact_supersede contradiction].freeze
    # The measurements' bands: near at 0.15 or under (plan, "Measurements"), far above.
    NEAR = 0.15
    BARS = [ 0.20, 0.45 ].freeze
    STATUS_GROUPS = { "approved" => "approved", "dismissed" => "dismissed", "active" => "pending", "ignored" => "pending" }.freeze

    # @!attribute id [Integer] the review row
    # @!attribute kind [String]
    # @!attribute status [String] approved, dismissed, pending or other
    # @!attribute first [Integer, nil] the source fact (fact_supersede) or the first observation
    # @!attribute second [Integer, nil] the observation
    # @!attribute distance [Float, nil]
    # @!attribute term [Boolean] a search term found the pair
    Pair = Data.define(:id, :kind, :status, :first, :second, :distance, :term) do
      # @return [String] near, far or none
      def band = distance.nil? ? "none" : (distance <= NEAR ? "near" : "far")
    end

    # @param now [Time]
    # @return [Pairs]
    def self.load(now:)
      rows = MaintenanceReportRow.where(kind: KINDS, created_at: (now - WINDOW_DAYS.days)..now).order(:id).to_a
      new(rows.map { |row| pair(row) })
    end

    def self.pair(row)
      payload = row.effective_payload.to_h.deep_stringify_keys
      supersede = row.kind == "fact_supersede"
      first, second = supersede ? payload.values_at("fact_observation_id", "observation_id") : payload.values_at("observation_id_1", "observation_id_2")
      distance = supersede ? payload.dig("signals", "distance") : payload["distance"]
      Pair.new(id: row.id, kind: row.kind, status: STATUS_GROUPS.fetch(row.status, "other"), first: first&.to_i, second: second&.to_i,
               distance: distance.is_a?(Numeric) ? distance.to_f : nil, term: supersede && payload.dig("signals", "term").present?)
    end
    private_class_method :pair

    # @param pairs [Array<Pair>]
    def initialize(pairs)
      @pairs = pairs
    end

    # @return [Array<Pair>]
    attr_reader :pairs

    # @return [Set<Integer>] every fact of every pair
    def fact_ids = @pairs.flat_map { |pair| [ pair.first, pair.second ] }.compact.to_set

    # Fills in the distances the payloads lack from the stored vectors (a SELECT; nil without vectors).
    #
    # @return [self]
    def fill_distances
      return self unless EmbeddingService.vector_enabled?

      @pairs = @pairs.map do |pair|
        next pair if pair.distance || pair.first.nil? || pair.second.nil?

        pair.with(distance: stored_distance(pair.first, pair.second))
      end
      self
    end

    # @param locate [#call] fact id → [node after the dry run (TopicTree::Node), or nil when the fact is gone]
    # @param holders [Hash{Integer => Integer}] fact id → its entity id today
    # @return [Array<Hash>] per pair: `pair`, `missing`, `same_holder_today`, `in_leaf`, and per bar
    #   `today` / `leaf` (fact_supersede: still a candidate)
    def measure(locate, holders)
      @pairs.map do |pair|
        first_node = locate.call(pair.first)
        second_node = locate.call(pair.second)
        missing = first_node.nil? || second_node.nil?
        result = { pair: pair, missing: missing, same_holder_today: !missing && holders[pair.first] == holders[pair.second] }
        next result if missing

        in_leaf = pair.kind == "fact_supersede" ? in_leaf?(first_node, second_node) : in_leaf?(first_node, second_node) || in_leaf?(second_node, first_node)
        result.merge(in_leaf: in_leaf, **BARS.to_h { |bar| [ bar, candidate(pair, bar, in_leaf) ] })
      end
    end

    # @param holder [TopicTree::Node] the source fact's
    # @param other [TopicTree::Node] the observation's
    # @return [Boolean] the other sits on the holder or on a Topic under it
    def in_leaf?(holder, other)
      other.equal?(holder) || other.topic_ancestors.any? { |topic| topic.equal?(holder) } ||
        (other.topic? && other.top.equal?(holder))
    end

    private

    def candidate(pair, bar, in_leaf)
      today = pair.term || (!pair.distance.nil? && pair.distance <= bar)
      { today: today, leaf: pair.term || (today && in_leaf) }
    end

    def stored_distance(first, second)
      connection = ActiveRecord::Base.connection
      sql = "SELECT VEC_DISTANCE_COSINE(a.embedding, b.embedding) FROM memory_observations a, memory_observations b " \
            "WHERE a.id = #{Integer(first)} AND b.id = #{Integer(second)} AND a.embedded_at IS NOT NULL AND b.embedded_at IS NOT NULL"
      value = connection.select_value(sql)
      value&.to_f&.round(4)
    end
  end
end
