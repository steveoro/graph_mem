# frozen_string_literal: true

module KnowledgeConsolidationMeasure
  # The files the lead scores and reads (R4-0, "The samples"), drawn with a fixed seed and written to
  # MEASURE_DIR only: 50 facts from the two longest lists of the first project (this repository's own),
  # 20 of its answered entities and 20 themes mapped by embedding, each with its labels (and a fact's
  # kind), plus every label and the review pairs (ids only). They hold real text: never commit them.
  #
  #   samples = Samples.new(result: result, labels: labels, store: store)
  #   samples.fact_candidates.size # => what the 50 facts are drawn from
  #   paths = samples.write        # => ["/tmp/…/facts_sample.tsv", …]
  class Samples
    SEED = 1217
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
      @run = result.runs.first
    end

    # @return [Array<Array(Integer, Integer)>] [list number, fact id] of every active fact of the first
    #   project's two longest lists, drawn into the sample
    def fact_candidates
      return [] unless @run

      longest = @run.data.own_facts.sort_by { |id, ids| [ -ids.size, id ] }.first(2)
      sample(longest.each_with_index.flat_map { |(_id, ids), index| ids.map { |id| [ index + 1, id ] } }, FACTS)
    end

    # @return [Array<MemoryEntity>] the first project's answered members, drawn into the sample
    def entity_candidates
      return [] unless @run

      sample(@run.data.members.select { |entity| @result.labeller.answer(:entity, entity.id) }, ENTITIES)
    end

    # @return [Array<Vocabulary::Mapping>] every theme mapped by embedding (one per key), the sample first
    def mapping_candidates
      @mapping_candidates ||= begin
        mapped = @result.labeller.answers.values.flat_map(&:mappings).select { |mapping| mapping.how == :embedding }.uniq(&:key).sort_by(&:key)
        sample(mapped, mapped.size)
      end
    end

    # @return [Array<String>] the files written
    def write
      [ facts, entities, mappings, all_labels, pairs ]
    end

    private

    def sample(list, count) = list.sample(count, random: Random.new(SEED))

    def facts
      rows = fact_candidates.sort_by(&:last).map do |list, id|
        fact = @run.data.facts.fetch(id)
        answer = @result.labeller.answer(:fact, id)
        own = answer&.labels || []
        inherited = @result.reader.inherited(@run, fact.entity_id)
        [ list, id, @run.data.entities.fetch(fact.entity_id).name, @result.reader.kind(id), names(own.reject(&:theme?)),
          names(own.select(&:theme?)), answer ? answer.themes_answered.join(" | ") : "no answer", names(inherited), fact.text, "", "" ]
      end
      @store.write_tsv("facts_sample.tsv", %w[list fact_id entity kind aspects themes themes_answered inherited text score_labels score_kind], rows)
    end

    def entities
      rows = entity_candidates.sort_by(&:id).map do |entity|
        answer = @result.labeller.answer(:entity, entity.id)
        parent = @run.data.entities[@run.data.parent_of[entity.id]]
        [ entity.id, entity.name, entity.entity_type, parent&.name, names(answer.labels.reject(&:theme?)), names(answer.labels.select(&:theme?)),
          answer.themes_answered.join(" | "), answer.hinted.to_a.sort.join(" | "), entity.description.to_s.truncate(Prompts::DESCRIPTION_LIMIT), "" ]
      end
      @store.write_tsv("entities_sample.tsv", %w[entity_id name type parent aspects themes themes_answered hinted_labels description score], rows)
    end

    def mappings
      rows = mapping_candidates.first(LABELS).sort_by(&:theme).map do |mapping|
        [ mapping.theme, mapping.target.label, mapping.distance, mapping.second, @labels[mapping.target.key]&.uses, "" ]
      end
      @store.write_tsv("labels_sample.tsv", %w[theme mapped_onto distance second_distance uses_of_target score], rows)
    end

    def all_labels
      adopted = Labels::BARS.to_h { |bar| [ bar, @labels.adopted(bar).to_set ] }
      rows = @labels.entries.map do |entry|
        label = entry.label
        [ label.group, label.label, label.key, label.source, entry.uses, entry.facts, entry.entities, entry.holders, entry.projects,
          *Labels::BARS.map { |bar| adopted[bar].include?(entry) ? "yes" : "" }, entry.variant_of ]
      end
      @store.write_tsv("labels.tsv", %w[group label key source uses facts entities holders projects adopt_start adopt_half adopt_double variant_of], rows)
    end

    # Ids, kinds and flags only; a variant's column is "yes" when the pair stays a candidate.
    def pairs
      rows = @result.pairs.map do |row|
        pair = row[:pair]
        ways = row[:ways] || {}
        [ pair.id, pair.kind, pair.status, pair.band, pair.distance, flag(pair.term), pair.first, pair.second, *(row[:kinds] || [ nil, nil ]),
          flag(row[:fix_newer]), flag(row[:gone]), flag(row[:measured]), *LabelReader::WAYS.map { |way| flag(ways.dig(way, :share)) },
          *Pairs::BARS.flat_map { |bar| [ flag(row.dig(bar, :today)), *Pairs::VARIANTS.map { |way| flag(row.dig(bar, way)) } ] } ]
      end
      bars = Pairs::BARS.flat_map { |bar| [ "today", *Pairs::VARIANTS ].map { |way| "#{way}_le_#{format('%.2f', bar)}" } }
      @store.write_tsv("pairs.tsv", [ *%w[row_id kind status band distance term first_fact second_fact first_kind second_kind fix_newer gone measured],
                                      *LabelReader::WAYS.map { |way| "share_#{way}" }, *bars ], rows)
    end

    def flag(value) = value ? "yes" : ""

    def names(labels) = labels.map(&:label).join(" | ")
  end
end
