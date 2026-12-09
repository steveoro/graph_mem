# frozen_string_literal: true

class RelationshipDiscoveryStrategy
  # Phase 5's third rule (Dream State R3-2, plan item 1): a fact on one entity (the holder) that names
  # another entity of its project (the mentioned one) with no relation between the two. It counts the
  # fact's wording (MentionWording) per verb and shape; it never queues a row and never writes an edge:
  # each use is a candidate edge, which RelationLinkWriter writes for a confirmed verb (R3-3a). Deterministic, no LLM: it reads the facts' keyword
  # paths (FactKeywords), computing any pending one first, and never changes them.
  #
  # A (fact, mentioned entity) counts as a use when every check passes; else it counts under the
  # first that fails, in SKIPS order: the name no longer resolves (`stale_path`), a Project root at
  # an end, no knowledge-type end (`skipped_code_pair`, DiscoveryKnowledgeTypes), a relation between
  # the two, active or ended, either direction, any type, one `part_of` chain, a suppressed pair
  # (`relation_link|<lower id>|<higher id>`, a revert or a dismissed exception row, R3-3), a single
  # plain word as the term, a removal fact (RemovalEvidence::REMOVAL_PATTERN, R1c's input), then the
  # wording: `negated` (a negator before the name), `other_subject` or `none`.
  #
  #   result = MentionLinks.new.call(step.id, scope_entity_ids: subtree_ids)
  #   result.uses.first # => #<data Use holder_id=7, mentioned_id=9, observation_id=41, verb="add", shape="knowledge_code", ...>
  #   result.skips      # => { "skipped_related" => 2, "none" => 1 }
  class MentionLinks
    SKIPS = %w[stale_path skipped_root skipped_code_pair skipped_related skipped_ended skipped_tree skipped_suppressed
               skipped_plain_word skipped_removal negated other_subject none].freeze
    # The wordings that never count under a verb.
    NOT_A_VERB = [ MentionWording::NEGATED, MentionWording::OTHER_SUBJECT, MentionWording::NONE ].freeze
    # The knowledge types whose entities are of the issue class (Error is one too).
    ISSUE_TYPES = %w[issue error].freeze
    SUPPRESSION_REPORT_TYPE = "compaction_review"
    # The most part_of steps walked up from an entity.
    MAX_DEPTH = 50

    # One qualifying use: `type_pair` is "<holder type> > <mentioned type>".
    Use = Data.define(:holder_id, :mentioned_id, :observation_id, :verb, :shape, :passive, :type_pair)
    Result = Data.define(:uses, :skips)

    # @param pair [Array(Integer, Integer)] two entity ids, either order
    # @return [String] the pair's suppression signature, the one key a revert and a dismissed
    #   exception row write (R3-3)
    def self.pair_key(*pair) = "relation_link|#{pair.flatten.minmax.join('|')}"

    # @param knowledge_types [DiscoveryKnowledgeTypes] the setting, read once per run's job
    def initialize(knowledge_types: DiscoveryKnowledgeTypes.current)
      @knowledge_types = knowledge_types
    end

    # @param entity_id [Integer] the holder, an entity the phase visits
    # @param scope_entity_ids [Array<Integer>] its project subtree (the mentioned entities resolve there)
    # @return [Result]
    def call(entity_id, scope_entity_ids:)
      @skips = Hash.new(0)
      holder = MemoryEntity.find_by(id: entity_id)
      return result([]) if holder.nil? || holder.project_root?

      facts = FactKeywords.ensure!(holder.active_memory_observations.includes(:memory_entity).to_a)
                          .to_h { |fact| [ fact, FactKeywords.mentions(fact.keywords, holder.name) ] }.reject { |_, names| names.empty? }
      return result([]) if facts.empty?

      load_pairs(holder, facts.values.flatten.uniq, scope_entity_ids)
      result(facts.flat_map { |fact, names| uses_of(fact, names, holder) })
    end

    private

    def result(uses) = Result.new(uses: uses, skips: @skips.dup)

    def load_pairs(holder, names, scope_entity_ids)
      @entities = MemoryEntity.where(id: scope_entity_ids, name: names).where.not(id: holder.id).index_by { |entity| entity.name.downcase }
      ids = @entities.values.map(&:id)
      rows = MemoryRelation.where(from_entity_id: holder.id, to_entity_id: ids).or(MemoryRelation.where(from_entity_id: ids, to_entity_id: holder.id))
                           .pluck(:from_entity_id, :to_entity_id, :status)
      @relations = rows.group_by { |from, to, _| from == holder.id ? to : from }.transform_values { |list| list.map(&:last) }
      @suppressed = MaintenanceReportSuppression.in_force.where(report_type: SUPPRESSION_REPORT_TYPE, signature: ids.map { |id| self.class.pair_key(holder.id, id) })
                                                .pluck(:signature).to_set
      @scope_entity_ids = scope_entity_ids
      @parents = nil
    end

    def uses_of(fact, names, holder)
      mentioned = names.filter_map { |name| @entities[name.downcase] || skip("stale_path") }
      wording = nil
      removal = RemovalEvidence::REMOVAL_PATTERN.match?(fact.content.to_s)
      mentioned.filter_map do |entity|
        shape = pair_skip(holder, entity) || next
        reading = (wording ||= MentionWording.new(fact.content, [ holder, *mentioned ])).read(entity, holder: holder)
        next skip("stale_path") if reading.verb.nil?
        next skip("skipped_plain_word") unless reading.distinctive
        next skip("skipped_removal") if removal
        next skip(reading.verb) if NOT_A_VERB.include?(reading.verb)

        Use.new(holder_id: holder.id, mentioned_id: entity.id, observation_id: fact.id, verb: reading.verb, shape: shape, passive: reading.passive,
                type_pair: "#{holder.entity_type} > #{entity.entity_type}")
      end
    end

    # @return [String, nil] the pair's shape when every pair check passes; nil after counting the skip
    def pair_skip(holder, entity)
      return skip("skipped_root") if entity.entity_type == NodeOperationsStrategy::PROJECT_ENTITY_TYPE

      classes = [ klass(holder), klass(entity) ]
      return skip("skipped_code_pair") if classes == %w[code code]

      statuses = @relations.fetch(entity.id, [])
      return skip("skipped_related") if statuses.any? { |status| status != MemoryRelation::ENDED_STATUS }
      return skip("skipped_ended") if statuses.any?
      return skip("skipped_tree") if ancestors(holder.id).include?(entity.id) || ancestors(entity.id).include?(holder.id)
      return skip("skipped_suppressed") if @suppressed.include?(self.class.pair_key(holder.id, entity.id))

      classes.join("_")
    end

    # @return [String] "issue", "knowledge" or "code" (plan item 2's classes)
    def klass(entity)
      return "code" unless @knowledge_types.entity?(entity)

      ISSUE_TYPES.include?(DependencyLikeTypes.key(entity.entity_type)) ? "issue" : "knowledge"
    end

    def ancestors(entity_id)
      @parents ||= MemoryRelation.where(relation_type: RelationSemantics::CHILD_RELATION_TYPES, from_entity_id: @scope_entity_ids)
                                 .pluck(:from_entity_id, :to_entity_id).to_h
      chain = []
      current = @parents[entity_id]
      while current && chain.size < MAX_DEPTH && !chain.include?(current)
        chain << current
        current = @parents[current]
      end
      chain
    end

    def skip(key)
      @skips[key] += 1
      nil
    end
  end
end
