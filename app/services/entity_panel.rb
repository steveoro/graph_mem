# frozen_string_literal: true

# What the entity panel shows (UI-3 P4, editable for the operator since UI-4b): the entity, its
# project, its observations by trust (paged; never an embedding call), its active relations both
# ways, grouped by type, its ended relations under their own heading (R2-3), and its recent change sets.
#
#   panel = EntityPanel.new(entity, include_obsolete: false, page: 1)
#   EntityPanel.new(entity, focus: fact) # 1.100.2: the page the fact sits on, obsolete ones shown when it is one
#   panel.observations       # => first 10 active observations, highest trust first
#   panel.relations[:outgoing] # => { "depends_on" => [<MemoryRelation>, ...] } (active, 20 per type at most)
#   panel.ended_relations    # => the latest ended relations, both ways (20 at most; ended_count counts them all)
#   panel.recent_changes     # => the last 5 change sets anchored on the entity
#   panel.topic_labels       # => R4-1b: its labels, own then inherited (TopicLabels::Effective::Entry)
#   panel.fact_topic_labels  # => { fact_id => its own labels } for this page's facts
class EntityPanel
  OBSERVATIONS_PER_PAGE = 10
  RELATIONS_PER_TYPE = 20
  # Relations loaded per direction before grouping; the counts still cover them all.
  RELATIONS_LOAD_LIMIT = 500
  RECENT_CHANGES = 5

  attr_reader :entity, :include_obsolete, :focus

  # @param entity [MemoryEntity]
  # @param include_obsolete [Boolean] also obsolete and superseded observations
  # @param page [Integer, String] observation page, 1-based; anything else is 1, and past the end
  #   it is the last page (so a huge page never becomes a huge OFFSET)
  # @param focus [MemoryObservation, nil] one of the entity's facts to open the panel at (1.100.2, a "show in
  #   graph" link): its page replaces `page`, and obsolete ones are shown when it is one
  def initialize(entity, include_obsolete: false, page: 1, focus: nil)
    @entity = entity
    @focus = focus if focus&.memory_entity_id == entity.id
    @include_obsolete = include_obsolete || (@focus.present? && !@focus.active?)
    @requested_page = @focus ? page_of(@focus) : [ page.to_s.match?(/\A\d+\z/) ? page.to_i : 1, 1 ].max
  end

  # @return [Integer] the page shown, between 1 and the last page
  def page
    @page ||= [ @requested_page, last_page ].min
  end

  # @return [Array<ChangeSet>] the newest change sets anchored on this entity
  def recent_changes
    @recent_changes ||= ChangeSet.where(subject_type: "MemoryEntity", subject_id: entity.id)
                                 .order(created_at: :desc, id: :desc).limit(RECENT_CHANGES).to_a
  end

  # @return [Integer] how often agents opened the entity by id in the last EntityRead::SHOWN_DAYS days (1.103.0)
  def opened_count
    @opened_count ||= EntityRead.opened_count(entity.id)
  end

  # @return [String, nil] the Project root's name for a member
  def project_name
    entity.project&.name
  end

  # @return [Array<MemoryObservation>] this page, by trust (then confidence, then newest first)
  def observations
    @observations ||= observation_scope.includes(:memory_entity, :outdated_by).order(trust_score: :desc, confidence: :desc, created_at: :desc, id: :desc)
                                       .offset((page - 1) * OBSERVATIONS_PER_PAGE).limit(OBSERVATIONS_PER_PAGE + 1).to_a
    @observations.first(OBSERVATIONS_PER_PAGE)
  end

  # The page `observation` sits on in this panel's ordering (trust desc, confidence desc with
  # NULLs last, then the newest): one COUNT of the observations ahead of it, compared in SQL so the float
  # columns are never round-tripped through Ruby.
  #
  # @param observation [MemoryObservation] one of this entity's observations, in the panel's scope
  # @return [Integer] 1-based page
  def page_of(observation)
    target = MemoryObservation.sanitize_sql_array([ "INNER JOIN memory_observations target ON target.id = ?", observation.id ])
    ahead = observation_scope.joins(target).where(<<~SQL.squish).count
      memory_observations.trust_score > target.trust_score
      OR (memory_observations.trust_score = target.trust_score AND (
        (target.confidence IS NULL AND memory_observations.confidence IS NOT NULL)
        OR memory_observations.confidence > target.confidence
        OR (memory_observations.confidence <=> target.confidence AND (memory_observations.created_at > target.created_at
          OR (memory_observations.created_at = target.created_at AND memory_observations.id > target.id)))))
    SQL
    (ahead / OBSERVATIONS_PER_PAGE) + 1
  end

  # @return [Boolean] whether another observation page follows
  def more_observations?
    observations
    @observations.size > OBSERVATIONS_PER_PAGE
  end

  # @return [Integer] obsolete and superseded observations (for the "Show obsolete" toggle)
  def inactive_observation_count
    @inactive_observation_count ||= entity.memory_observations.inactive.count
  end

  # @return [Hash{Symbol => Hash{String => Array<MemoryRelation>}}] :outgoing and :incoming, active only
  def relations
    @relations ||= {
      outgoing: grouped(MemoryRelation.active.where(from_entity_id: entity.id).includes(:to_entity)),
      incoming: grouped(MemoryRelation.active.where(to_entity_id: entity.id).includes(:from_entity))
    }
  end

  # @return [Hash{Symbol => Hash{String => Integer}}] active relation counts per direction and type
  def relation_counts
    @relation_counts ||= {
      outgoing: MemoryRelation.active.where(from_entity_id: entity.id).group(:relation_type).count,
      incoming: MemoryRelation.active.where(to_entity_id: entity.id).group(:relation_type).count
    }
  end

  # @return [Array<MemoryRelation>] the latest ended relations both ways, both ends loaded
  def ended_relations
    @ended_relations ||= ended_scope.includes(:from_entity, :to_entity).order(ended_at: :desc, id: :desc).limit(RELATIONS_PER_TYPE).to_a
  end

  # @return [Integer] every ended relation of the entity, both ways
  def ended_count
    @ended_count ||= ended_scope.count
  end

  # @return [Array<TopicLabels::Effective::Entry>] the entity's labels (R4-1b): its own, then its part_of
  #   ancestors', each from the nearest entity that carries it
  def topic_labels
    @topic_labels ||= labels_reader.entities([ entity.id ])[entity.id]
  end

  # @return [Hash{Integer => Array<TopicLabels::Effective::Entry>}] each fact of this page's own labels
  def fact_topic_labels
    @fact_topic_labels ||= labels_reader.facts(observations, inherited: false)
  end

  # @return [Hash{Integer => String}] the names of the ancestors the inherited labels come from
  def label_carriers
    @label_carriers ||= MemoryEntity.where(id: topic_labels.reject(&:own?).map(&:from)).pluck(:id, :name).to_h
  end

  # @return [Array<String>] the forms the operator's add offers: adopted and counting labels, both groups
  def label_choices
    TopicLabel.where(status: %w[adopted counting]).order(:label_group, :label).pluck(:label)
  end

  private

  def labels_reader
    @labels_reader ||= TopicLabels::Effective.new
  end

  def last_page
    return @requested_page if @requested_page == 1

    [ (observation_scope.count + OBSERVATIONS_PER_PAGE - 1) / OBSERVATIONS_PER_PAGE, 1 ].max
  end

  def ended_scope
    MemoryRelation.ended.where(from_entity_id: entity.id).or(MemoryRelation.ended.where(to_entity_id: entity.id))
  end

  def observation_scope
    include_obsolete ? entity.memory_observations : entity.memory_observations.active
  end

  def grouped(scope)
    scope.order(:relation_type, :id).limit(RELATIONS_LOAD_LIMIT).group_by(&:relation_type)
         .transform_values { |list| list.first(RELATIONS_PER_TYPE) }
  end
end
