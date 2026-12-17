# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Items 6 and 7: the review rows of the last WINDOW_DAYS, read only, re-run under "share a theme"
  # (plan item 7): two facts pair only when they share a theme, if both have one; a fact with none pairs
  # as today. Three ways (LabelReader::WAYS): own themes; own and inherited themes; any label. An
  # "outdated" pair a search term found stays a candidate (Candidate#unrelated? lets it through); the
  # others stay one within the distance and when they pair.
  #
  #   pairs = Pairs.load(now: Time.current)
  #   pairs.fact_ids # => Set[…], loaded as measure-only facts when inactive
  #   pairs.measure(reader) # => per-row results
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

    # @param reader [LabelReader]
    # @return [Array<Hash>] per pair: `pair`, `gone` (a fact no longer exists), `measured` (a fact is in a
    #   measured project), `answered` (both facts answered); when measured, per way `{ share:, kept: }`
    #   and per bar `{ today:, <way>: }` (still a candidate)
    def measure(reader)
      existing = MemoryObservation.where(id: fact_ids.to_a).pluck(:id).to_set
      @pairs.map do |pair|
        ids = [ pair.first, pair.second ]
        gone = ids.any? { |id| id.nil? || !existing.include?(id) }
        result = { pair: pair, gone: gone, measured: !gone && ids.any? { |id| reader.located?(id) }, answered: ids.all? { |id| reader.answered?(id) } }
        next result unless result[:measured]

        ways = LabelReader::WAYS.to_h { |way| [ way, pairing(reader, pair, way) ] }
        result.merge(ways: ways, **BARS.to_h { |bar| [ bar, candidates(pair, bar, ways) ] })
      end
    end

    private

    # @return [Hash] `share` (both have keys and share one) and `kept` (they pair: share one, or either has none)
    def pairing(reader, pair, way)
      first = reader.fact_keys(pair.first, way)
      second = reader.fact_keys(pair.second, way)
      share = first.intersect?(second)
      { share: share, kept: share || first.empty? || second.empty? }
    end

    def candidates(pair, bar, ways)
      today = pair.term || (!pair.distance.nil? && pair.distance <= bar)
      { today: today, **ways.transform_values { |way| pair.term || (today && way[:kept]) } }
    end

    def stored_distance(first, second)
      connection = ActiveRecord::Base.connection
      sql = "SELECT VEC_DISTANCE_COSINE(a.embedding, b.embedding) FROM memory_observations a, memory_observations b " \
            "WHERE a.id = ? AND b.id = ? AND a.embedded_at IS NOT NULL AND b.embedded_at IS NOT NULL"
      value = connection.select_value(ActiveRecord::Base.sanitize_sql_array([ sql, Integer(first), Integer(second) ]))
      value&.to_f&.round(4)
    end
  end
end
