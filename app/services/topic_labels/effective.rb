# frozen_string_literal: true

require "set"

module TopicLabels
  # The labels an entity or a fact reads (Dream State R4-1b, docs/plans/done/knowledge-consolidation-plan.md item 1),
  # computed on read, nothing stored: an entity's own labels plus those of every `part_of` ancestor up to its
  # Project root (active edges only, a visited set against a cycle); a fact's own labels plus its entity's. Own and
  # inherited add up; each label says where it comes from, "own" or the id of the nearest entity that carries it.
  # A variant reads as its canonical label and an ignored one not at all (TopicLabelMatch#read, no cloud rule: this
  # is the operator's and the tools' read). One instance caches the vocabulary, the walk and the entities' own
  # labels for one request.
  #
  #   effective = TopicLabels::Effective.new
  #   effective.entities([ layout.id ])[layout.id]
  #   # => [#<data Entry label=#<TopicLabel "view">, from="own", source="pass">,
  #   #     #<data Entry label=#<TopicLabel "implementation">, from=12, source="operator">]
  #   effective.facts([ fact ], inherited: false)[fact.id]  # its own labels only
  #   effective.matches([ layout.id, model.id ], label)      # => { layout.id => :inherited }
  class Effective
    # @!attribute label [TopicLabel] the label as read (canonical)
    # @!attribute from [String, Integer] "own", or the id of the nearest entity that carries it
    # @!attribute source [String] the strongest origin of the rows behind it (pass, agent or operator)
    Entry = Data.define(:label, :from, :source) do
      # @return [Boolean]
      def own? = from == "own"

      # @return [Hash] `{ label:, group:, from: }`, the shape the read tools will show
      def to_h = { label: label.label, group: label.label_group, from: from }
    end

    def initialize
      @match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
      @parents = {}
      @entity_labels = {}
    end

    # How many facts carry each label, a variant's rows counted as its canonical label's, so a fact with both counts once.
    # Read by position (`pluck`): a grouped `count` finds its key by a name made of the whole SQL expression, which
    # MariaDB cuts, so past 8 variants every key was nil.
    #
    # @param rows [ActiveRecord::Relation<TopicAssignment>] assignments of facts
    # @param labels [Hash{Integer => TopicLabel}] the label each row's id reads as
    # @param by [String, nil] a column to split the counts by first
    # @return [Hash{Integer => Integer}, Hash{Array => Integer}] facts by canonical label id, or by [ the column's value, id ]
    def self.count_facts(rows, labels, by: nil)
      column = TopicAssignment.arel_table[:topic_label_id]
      variants = labels.reject { |id, label| id == label.id }
      canonical = variants.empty? ? column : variants.reduce(Arel::Nodes::Case.new(column)) { |node, (id, label)| node.when(id).then(label.id) }.else(column)
      keys = [ *by, canonical ]
      rows.group(*keys).pluck(*keys, Arel.sql("COUNT(DISTINCT topic_assignments.memory_observation_id)"))
          .to_h { |*key, facts| [ by ? key : key.sole, facts ] }
    end

    # @return [Hash{Array => Integer}] .count_facts over the whole vocabulary
    def count_facts(rows, by: nil) = self.class.count_facts(rows, labels.to_h { |label| [ label.id, read(label) ] }.compact, by: by)

    # @return [Array<TopicLabel>] every row of the vocabulary, whatever its status
    def labels = @match.labels

    # @param query [String] words, not a label
    # @return [Array<Float>, nil] their vector in the labels' frame; nil without the embedding service
    def query_vector(query) = @match.vector(query)

    # @param vector [Array<Float>]
    # @param forms [Array<String>]
    # @return [Hash{String => Float}] the cosine distance of each form that has a cached vector; nothing is embedded
    def cached_distances(vector, forms) = @match.cached_vectors(forms).transform_values { |other| @match.distance(vector, other) }

    # @param label [TopicLabel]
    # @return [TopicLabel, nil] the label as read: its canonical label; nil when that is ignored
    def read(label) = @match.read(label)

    # @param label_id [Integer] a vocabulary row's id
    # @return [TopicLabel, nil] the label that row is read as (#read); nil for an ignored or unknown one
    def canonical(label_id) = (row = @match.label(label_id)) && read(row)

    # @param name [String] a label's name, or a variant's
    # @return [TopicLabel, nil] the label its key reads as (#read); nil for an ignored or unknown one
    def find(name) = (row = @match.label_named(name)) && read(row)

    # @param label [TopicLabel] a canonical label
    # @return [Array<Integer>] the ids of every row that reads as it (itself and its variants)
    def folding_ids(label) = @match.labels.select { |row| read(row)&.id == label.id }.map(&:id)

    # @param ids [Array<Integer>] entity ids
    # @return [Hash{Integer => Array<Entry>}] each entity's labels: its own (aspects first), then its ancestors',
    #   nearest first, each label once
    def entities(ids)
      chains = chains(ids)
      own = entity_labels(chains.values.flatten.uniq)
      chains.transform_values do |chain|
        found = {}
        chain.each_with_index do |carrier, depth|
          own.fetch(carrier).each { |label, source| found[label.id] ||= Entry.new(label, depth.zero? ? "own" : carrier, source) }
        end
        found.values
      end
    end

    # @param facts [Array<MemoryObservation>]
    # @param inherited [Boolean] also the entity's labels (own and inherited, from the entity's id or the ancestor's)
    # @return [Hash{Integer => Array<Entry>}] each fact's labels, its own first
    def facts(facts, inherited: true)
      own = own_labels(:memory_observation_id, facts.map(&:id))
      entity = inherited ? entities(facts.map(&:memory_entity_id).uniq) : {}
      facts.to_h do |fact|
        found = {}
        own.fetch(fact.id, []).each { |label, source| found[label.id] ||= Entry.new(label, "own", source) }
        entity.fetch(fact.memory_entity_id, []).each do |entry|
          found[entry.label.id] ||= entry.with(from: entry.own? ? fact.memory_entity_id : entry.from)
        end
        [ fact.id, found.values ]
      end
    end

    # Explore's topic filter: how each entity carries a label.
    #
    # @param ids [Array<Integer>] entity ids
    # @param label [TopicLabel] a canonical label
    # @return [Hash{Integer => Symbol}] :own, :inherited (from a part_of ancestor) or :facts (one of its active facts
    #   carries it as its own label); an entity that carries it no way is absent
    def matches(ids, label)
      folding = folding_ids(label)
      chains = chains(ids)
      carriers = TopicAssignment.where(memory_entity_id: chains.values.flatten.uniq, topic_label_id: folding).distinct.pluck(:memory_entity_id).to_set
      holders = TopicAssignment.joins(:memory_observation).merge(MemoryObservation.active)
                               .where(memory_observations: { memory_entity_id: ids }, topic_label_id: folding)
                               .distinct.pluck("memory_observations.memory_entity_id").to_set
      chains.each_with_object({}) do |(id, chain), found|
        how = if carriers.include?(id) then :own
        elsif chain.drop(1).any? { |ancestor| carriers.include?(ancestor) } then :inherited
        elsif holders.include?(id) then :facts
        end
        found[id] = how if how
      end
    end

    # Every entity that carries a label, own or inherited, in the whole graph: the ones assigned it and their
    # `part_of` descendants, one query per level.
    #
    # @param label_ids [Array<Integer>] vocabulary row ids (#folding_ids)
    # @return [Array<Integer>] entity ids
    def carriers(label_ids)
      ids = TopicAssignment.where(topic_label_id: label_ids).where.not(memory_entity_id: nil).distinct.pluck(:memory_entity_id)
      frontier = ids
      until frontier.empty?
        frontier = MemoryRelation.active.where(relation_type: "part_of", to_entity_id: frontier).distinct.pluck(:from_entity_id) - ids
        ids |= frontier
      end
      ids
    end

    # @param id [Integer] an entity id
    # @return [Array<Integer>] its part_of ancestors, nearest first (active edges; a cycle stops the walk)
    def ancestors(id) = chain(id).drop(1)

    private

    # Loads every entity's parents first, so the walk costs one query per level and not one per entity.
    #
    # @return [Hash{Integer => Array<Integer>}] each entity's chain
    def chains(ids)
      load_parents(ids)
      ids.index_with { |id| chain(id) }
    end

    # @return [Array<Integer>] the entity, then its ancestors
    def chain(id)
      load_parents([ id ])
      chain = [ id ]
      while (parent = @parents[chain.last]) && !chain.include?(parent)
        chain << parent
      end
      chain
    end

    # One query per level of the walk, for every entity not seen yet.
    def load_parents(ids)
      frontier = ids.uniq - @parents.keys
      until frontier.empty?
        found = MemoryRelation.active.where(relation_type: "part_of", from_entity_id: frontier).order(:id).pluck(:from_entity_id, :to_entity_id).to_h
        frontier.each { |id| @parents[id] = found[id] }
        frontier = found.values.uniq - @parents.keys
      end
    end

    # One query for the entities not seen yet.
    #
    # @return [Hash{Integer => Array<Array(TopicLabel, String)>}] #own_labels of at least these entities
    def entity_labels(ids)
      missing = ids - @entity_labels.keys
      @entity_labels.merge!(missing.index_with([]), own_labels(:memory_entity_id, missing))
    end

    # @return [Hash{Integer => Array<Array(TopicLabel, String)>}] per target id, each label as read with its
    #   strongest origin, aspects first, then by form
    def own_labels(column, ids)
      return {} if ids.empty?

      rows = TopicAssignment.where(column => ids).pluck(column, :topic_label_id, :source)
      rows.group_by(&:first).transform_values do |list|
        best = {}
        list.each do |_target, label_id, source|
          next unless (label = canonical(label_id))

          best[label] = source if best[label].nil? || TopicAssignment.stronger?(source, best[label])
        end
        best.sort_by { |label, _source| [ label.aspect? ? 0 : 1, label.label ] }
      end
    end
  end
end
