# frozen_string_literal: true

# Synthetic stand-ins for the knowledge consolidation measuring specs
# (spec/script/knowledge_consolidation_*_spec.rb): no LLM, no embedding endpoint.
module KnowledgeConsolidationSynth
  # Distances between labels, read from a table by label (a framed label's text before its comma, a
  # topic text's last " › " part); 1.0 for any other pair. Stands in for the Embedder.
  class Distances
    # @param table [Hash{Array(String, String) => Float}]
    def initialize(table)
      @table = table.transform_keys(&:sort)
    end

    # @return [Float]
    def distance(left, right) = @table.fetch([ label(left), label(right) ].sort, 1.0)

    private

    def label(text) = text.split(",").first.split(" › ").last
  end

  # Vectors for the real Embedder: one axis per label (as Distances reads it), and a label of `near`
  # tilted towards its partner's axis, so the pair sits at the given distance.
  class Vectors
    DIMS = 256

    # @param near [Hash{String => Array(String, Float)}] label → [the label it is near, distance]
    def initialize(near = {})
      @near = near
      @axes = {}
    end

    # @param text [String]
    # @return [Array<Float>]
    def call(text)
      label = text.split(",").first.split(" › ").last
      partner, distance = @near[label]
      return axis(label) unless partner

      cosine = 1.0 - distance
      axis(partner).zip(axis(label)).map { |a, b| (cosine * a) + (Math.sqrt(1 - (cosine**2)) * b) }
    end

    private

    def axis(label)
      @axes[label] ||= Array.new(DIMS, 0.0).tap { |vector| vector[@axes.size % DIMS] = 1.0 }
    end
  end
end
