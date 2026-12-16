# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The files the lead scores and reads (R4-0, "The samples"), drawn with a fixed seed and written to
  # MEASURE_DIR only: 50 facts from the two longest lists, 20 entity placements of the first project
  # (this repository's own), 20 labels mapped onto the vocabulary by embedding, every label, and the
  # review pairs of items 9 and 10 (ids only). They hold real text: never commit them.
  #
  #   paths = Samples.new(result: result, labels: labels, store: store).write # => ["/tmp/…/facts_sample.tsv", …]
  class Samples
    SEED = 1216
    FACTS = 50
    ENTITIES = 20
    LABELS = 20

    # @param result [Runner::Result]
    # @param labels [Labels]
    # @param store [ScratchStore]
    def initialize(result:, labels:, store:)
      @result = result
      @labels = labels
      @store = store
    end

    # @return [Array<String>] the files written
    def write
      [ facts, entities, mapped_labels, all_labels, pairs ]
    end

    private

    def sample(list, count) = list.sample(count, random: Random.new(SEED))

    def facts
      run = @result.runs.first
      lists = Array(run&.over&.first(2))
      candidates = lists.each_with_index.flat_map { |(_entity, ids), index| ids.map { |id| [ index + 1, id ] } }
      rows = sample(candidates, FACTS).sort_by(&:last).map { |list, id| fact_row(run, list, id) }
      @store.write_tsv("facts_sample.tsv", %w[list fact_id kind path path_asked_again landed_in how text score_topic score_kind], rows)
    end

    def fact_row(run, list, id)
      fact = run.data.facts.fetch(id)
      answer = run.answers[id]
      holder = run.tree.holder_of(id)
      again = run.tree.path_of(id)
      [ list, id, fact.experience? ? "work_log" : answer&.dig(:kind), join(answer&.dig(:path)), again == answer&.dig(:path) ? "" : join(again),
        holder&.name, answer ? run.tree.first_moves.fetch(id, :stays) : "no answer", fact.text, "", "" ]
    end

    def entities
      run = @result.runs.first
      rows = Array(run&.placement&.rows).reject { |row| row.how == :excluded }
      rows = sample(rows, ENTITIES).sort_by { |row| row.entity.id }.map do |row|
        [ row.entity.id, row.entity.name, row.entity.entity_type, join(row.path), row.target || "(stays under the root)", row.how,
          row.entity.description.to_s.truncate(Prompts::DESCRIPTION_LIMIT), "" ]
      end
      @store.write_tsv("entities_sample.tsv", %w[entity_id name type path placed_under how description score], rows)
    end

    def mapped_labels
      by_embedding = @labels.entries.select { |entry| entry.mapping.how == :embedding }
      rows = sample(by_embedding, LABELS).sort_by { |entry| [ entry.group, entry.label ] }.map do |entry|
        [ entry.group, entry.label, entry.mapping.target, entry.mapping.distance, entry.mapping.second, entry.uses, "" ]
      end
      @store.write_tsv("labels_sample.tsv", %w[group label mapped_onto distance second_distance uses score], rows)
    end

    def all_labels
      adopted = Labels::BARS.to_h { |bar| [ bar, @labels.adopted(bar).to_set ] }
      rows = @labels.entries.map do |entry|
        mapping = entry.mapping
        [ entry.group, entry.label, mapping.key, entry.uses, entry.holders, entry.projects, mapping.how, mapping.target, mapping.nearest,
          mapping.distance, mapping.second, *Labels::BARS.map { |bar| adopted[bar].include?(entry) ? "yes" : "" }, entry.variant_of ]
      end
      @store.write_tsv("labels.tsv", %w[group label key uses holders projects mapping target nearest_seed distance second_distance
                                        adopt_start adopt_half adopt_double variant_of], rows)
    end

    def pairs
      rows = @result.pairs.map do |row|
        pair = row[:pair]
        [ pair.id, pair.kind, pair.status, pair.band, pair.distance, pair.term ? "yes" : "", pair.first, pair.second, row[:missing] ? "yes" : "",
          row[:same_holder_today] ? "yes" : "", row[:in_leaf] ? "yes" : "", *Pairs::BARS.flat_map { |bar| [ flag(row.dig(bar, :today)), flag(row.dig(bar, :leaf)) ] } ]
      end
      @store.write_tsv("pairs.tsv", %w[row_id kind status band distance term first_fact second_fact missing same_holder_today in_leaf
                                       today_le_0.20 leaf_le_0.20 today_le_0.45 leaf_le_0.45], rows)
    end

    def flag(value) = value ? "yes" : ""

    def join(path) = Array(path).join(Vocabulary::PATH_SEPARATOR)
  end
end
