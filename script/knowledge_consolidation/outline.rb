# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # One long list's outline by its facts' own labels (plan item 5, `topic_outline`): a row per own label,
  # a fact with two labels in both. An aspect row over the bar (ReportBars::LARGEST_ROW) is broken down
  # by its facts' own themes: a sub-row per theme, a fact with two themes in both, and a "(no theme)"
  # sub-row for its facts with none. The bar then holds for the theme rows, the sub-rows and the aspect
  # rows not over it (Steve, 2026-12-18). "No own label" counts answered facts only: an unanswered fact
  # is counted apart, never as one with no label.
  #
  #   outline = Outline.new([ 7, 8, 9 ], labeller, bar: 40)
  #   outline.counts         # => { "testing" => 2, "factory" => 2 }
  #   outline.largest_aspect # => 2
  #   outline.judged         # => 2: the largest row the bar holds for
  #   outline.none           # => 0 answered facts with no own label
  class Outline
    # @return [Hash{String => Integer}] facts per own label key (aspects and themes)
    attr_reader :counts

    # @return [Integer] the list's facts
    attr_reader :facts

    # @return [Integer] the facts the pass answered
    attr_reader :answered

    # @return [Integer] the answered facts with no own label
    attr_reader :none

    # @param ids [Array<Integer>] the list's facts
    # @param labeller [Labeller]
    # @param bar [Integer] the largest row's bar: an aspect row over it is broken down
    def initialize(ids, labeller, bar:)
      @bar = bar
      @facts = ids.size
      own = ids.filter_map { |id| labeller.answer(:fact, id)&.labels }
      @answered = own.size
      @none = own.count(&:empty?)
      @counts = own.flat_map { |labels| labels.map(&:key) }.tally
      @aspects = own.flat_map { |labels| labels.reject(&:theme?).map(&:key) }.tally
      @themes = own.flat_map { |labels| labels.select(&:theme?).map(&:key) }.tally
      @sub_rows = broken_down.flat_map { |key| sub_rows(own, key) }
    end

    # @return [Integer] the facts the pass didn't answer
    def unanswered = @facts - @answered

    # @return [Integer] the largest aspect row, broken down or not (0 without one)
    def largest_aspect = @aspects.values.max.to_i

    # @return [Integer] the largest theme row (0 without one)
    def largest_theme = @themes.values.max.to_i

    # @return [Integer, nil] the largest sub-row of a broken-down aspect row; nil when none is broken down
    def largest_sub_row = @sub_rows.max

    # @return [Integer] the aspect rows over the bar, broken down
    def over_bar = broken_down.size

    # @return [Integer] the largest of the theme rows, the sub-rows and the aspect rows not over the bar
    def judged = [ *@themes.values, *@sub_rows, *@aspects.values.select { |count| count <= @bar } ].max.to_i

    private

    def broken_down = @aspects.select { |_key, count| count > @bar }.keys

    # @return [Array<Integer>] the facts per theme, and with no theme, of the facts that carry the aspect
    def sub_rows(own, aspect)
      held = own.select { |labels| labels.any? { |label| label.key == aspect } }
      held.flat_map { |labels| (themes = labels.select(&:theme?).map(&:key)).empty? ? [ nil ] : themes }.tally.values
    end
  end
end
