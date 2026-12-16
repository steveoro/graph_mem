# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # Label vectors for the mapping and the topic reuse (plan items 2 and 3). Labels are new text, so
  # they have no stored vector: each text is embedded once through the given callable
  # (EmbeddingService#embed, the copy's embedding endpoint), then read from the scratch cache, so a
  # rerun doesn't ask again. The first failure turns embedding off for the rest of the run.
  #
  #   embedder = Embedder.new(embed: ->(text) { EmbeddingService.instance.embed(text) }, store: store, model: "nomic-embed-text")
  #   embedder.distance("testing, a topic of a software project", "tests, a topic of a software project") # => 0.04
  class Embedder
    # @return [Integer] texts embedded by a request, read from the cache, and left without a vector
    attr_reader :requests, :cached, :missing

    # @param embed [#call, nil] text → Array<Float> or nil; nil turns embedding off (--no-embed)
    # @param store [ScratchStore]
    # @param model [String] part of the cache key
    def initialize(embed:, store:, model:)
      @embed = embed
      @store = store
      @model = model.to_s
      @vectors = {}
      @requests = @cached = @missing = 0
    end

    # @return [Boolean] whether vectors can still be had
    def enabled? = !@embed.nil?

    # @param text [String]
    # @return [Array<Float>, nil]
    def vector(text)
      return @vectors[text] if @vectors.key?(text)

      key = ScratchStore.key("vector", @model, text)
      found = @store.cached(:vectors)[key]
      if found
        @cached += 1
      elsif @embed
        @requests += 1
        found = @embed.call(text)
        found.is_a?(Array) && found.any? ? @store.remember(:vectors, key, found) : (@embed = nil)
      end
      found = nil unless found.is_a?(Array) && found.any?
      @missing += 1 unless found
      @vectors[text] = found
    end

    # @param left [String]
    # @param right [String]
    # @return [Float, nil] the cosine distance (1 - similarity), rounded to 4 places; nil without both vectors
    def distance(left, right)
      a = vector(left)
      b = vector(right)
      return nil unless a && b && a.size == b.size

      norm = Math.sqrt(a.sum { |x| x * x }) * Math.sqrt(b.sum { |y| y * y })
      return nil if norm.zero?

      (1.0 - (a.zip(b).sum { |x, y| x * y } / norm)).round(4)
    end
  end
end
