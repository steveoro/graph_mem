# frozen_string_literal: true

class MemoryObservation < ApplicationRecord
  include Auditable
  include EmbeddingColumn
  include SourceFact

  EMBEDDING_FIELDS = %w[content source tags].freeze
  ACTIVE_STATUS = "active"
  OBSOLETE_STATUS = "obsolete"
  SUPERSEDED_STATUS = "superseded"
  STATUSES = [ ACTIVE_STATUS, OBSOLETE_STATUS, SUPERSEDED_STATUS ].freeze
  MUTABLE_FIELDS = %i[content confidence source valid_from valid_until tags perspective].freeze
  # C3a world/experience split (Hindsight port): `world` = external fact,
  # `experience` = work-log entry. Closed two-value vocabulary — validated
  # by inclusion, NOT the soft suggestion() pattern used for entity_type /
  # relation_type (see migration comment).
  PERSPECTIVES = %w[world experience].freeze

  class InactiveObservationError < StandardError; end

  belongs_to :memory_entity, counter_cache: true
  belongs_to :superseded_by,
             class_name: "MemoryObservation",
             optional: true,
             inverse_of: :superseded_observations
  has_many :superseded_observations,
           class_name: "MemoryObservation",
           foreign_key: :superseded_by_id,
           dependent: :nullify,
           inverse_of: :superseded_by

  serialize :tags, coder: JSON
  # 1.77.0: the fact's keyword path (FactKeywords): the project root, the entity that holds the
  # fact, then each project entity it mentions in text order. Never embedded; `keywords_at` NULL
  # means pending.
  serialize :keywords, coder: JSON
  # 1.83.0: 1–3 words naming what a fact that mentions no entity is about (FactKeywords::LlmWords).
  # Never merged with `keywords`, never embedded; `llm_keywords_at` NULL means pending.
  serialize :llm_keywords, coder: JSON

  scope :active, -> { where(status: ACTIVE_STATUS) }
  scope :inactive, -> { where.not(status: ACTIVE_STATUS) }

  # `with_embedding`/`missing_embedding` track the `embedded_at` stamp
  # EmbeddingService#store_vector sets when a real vector is written —
  # NOT the vector itself (a new row gets the zero-vector placeholder: the
  # NOT NULL column's default, which the BEFORE INSERT trigger also puts in
  # place of a NULL; see EmbeddingColumn).
  scope :with_embedding, -> { where.not(embedded_at: nil) }
  scope :missing_embedding, -> { where(embedded_at: nil) }
  scope :keywords_pending, -> { where(keywords_at: nil) }
  scope :llm_words_pending, -> { where(llm_keywords_at: nil) }

  validates :content, presence: true
  validates :confidence, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1 }, allow_nil: true
  validates :trust_score, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1 }, allow_nil: true
  validates :status, inclusion: { in: STATUSES }
  validates :perspective, inclusion: { in: PERSPECTIVES }, allow_nil: true
  validate :validity_range_is_ordered
  validate :tags_are_strings
  validate :keywords_are_strings
  validate :llm_keywords_are_strings
  validate :lifecycle_state_is_consistent, unless: :restoring_audited_state

  # Set by ChangeSetUndo::AuditInverse only, when it undoes a lifecycle_corruption repair (1.86.0):
  # that undo writes back the inconsistent state the repair replaced, so the lifecycle checks
  # (lifecycle_state_is_consistent, and outdated_by on an active row) are skipped for that save.
  # Every other validation still runs.
  # @return [Boolean, nil]
  attr_accessor :restoring_audited_state

  before_save :assign_trust_score
  after_create :set_initial_embedding
  after_commit :refresh_embedding, on: [ :update ], if: :embedding_fields_changed?
  before_update :invalidate_stale_embedding,
                if: -> { (changes_to_save.keys & EMBEDDING_FIELDS).any? }
  # New text or a new owner (an entity merge moves facts), new keywords: the owner is part of the
  # path, so the stamp is cleared and FactKeywordsJob recomputes it.
  before_update :invalidate_keywords, if: -> { will_save_change_to_content? || will_save_change_to_memory_entity_id? }
  after_commit :request_fact_keywords, on: %i[create update], if: -> { keywords_at.nil? && active? }

  # The REST output leaves out the vector and, for now (1.77.0), the keyword path: an API change of
  # its own once review rows use it.
  def as_json(options = {})
    super(options.merge(except: Array(options[:except]) | %i[embedding keywords keywords_at llm_keywords llm_keywords_at]))
  end

  def assign_trust_score
    self.trust_score = ObservationTrustRanker.rank(self)
  end

  def active?
    status == ACTIVE_STATUS
  end

  # @param other [MemoryObservation]
  # @return [Boolean] written before `other` (the id decides between two of the same time)
  def older_than?(other)
    ([ created_at, id ] <=> [ other.created_at, other.id ]).negative?
  end

  # @return [Array<String>] the entities the fact mentions besides its own and its project: its
  #   keyword path after its own entity (1.77.0, FactKeywords); [] while pending or without any
  def keyword_mentions
    FactKeywords.mentions(keywords, memory_entity&.name)
  end

  # @return [Array<String>] the LLM words a reader is shown (1.83.0): only for a fact that names no
  #   entity, once computed, with the setting on; [] otherwise
  def shown_llm_words
    return [] unless llm_keywords_at.present? && Array(llm_keywords).any? && FactKeywords::LlmWords.enabled?
    return [] if keywords_at.present? && keyword_mentions.any?

    Array(llm_keywords)
  end

  def obsolete?
    status == OBSOLETE_STATUS
  end

  def superseded?
    status == SUPERSEDED_STATUS
  end

  # @param reason [String, nil]
  # @param outdated_by [MemoryObservation, nil] the source fact that retired it (same project)
  # @return [MemoryObservation] self
  def mark_obsolete!(reason: nil, outdated_by: nil)
    return self unless active?

    update!(
      status: OBSOLETE_STATUS,
      obsoleted_at: Time.current,
      obsolescence_reason: reason.presence,
      superseded_by: nil,
      outdated_by: outdated_by
    )
    self
  end

  def update_active!(attributes = nil, **extra_attributes)
    raise InactiveObservationError, "Inactive observations cannot be updated." unless active?

    update!(normalize_mutable_attributes(attributes, extra_attributes))
    self
  end

  # Creates the replacement on the same entity and points this row at it.
  #
  # @param attributes [Hash, nil] MUTABLE_FIELDS of the replacement (the rest is copied)
  # @param reason [String, nil]
  # @param outdated_by [MemoryObservation, nil] the source fact that outdated it (same project)
  # @return [MemoryObservation] the replacement
  def supersede!(attributes = nil, reason: nil, outdated_by: nil, **extra_attributes)
    replacement = nil

    self.class.transaction do
      lock!
      raise InactiveObservationError, "Inactive observations cannot be superseded." unless active?

      replacement = self.class.create!(replacement_attributes.merge(normalize_mutable_attributes(attributes, extra_attributes)))
      update!(
        status: SUPERSEDED_STATUS,
        obsoleted_at: Time.current,
        obsolescence_reason: reason.presence,
        superseded_by: replacement,
        outdated_by: outdated_by
      )
    end

    replacement
  end

  # Supersedes this row by an observation that already exists, without creating a copy (1.86.0):
  # a fact supersede whose replacement text is the fact's own text points at the fact itself.
  #
  #   old.supersede_with!(fact, reason: "Outdated by source fact #12", outdated_by: fact)
  #
  # @param existing [MemoryObservation] the active observation that replaces this one (same entity, not self)
  # @param reason [String, nil]
  # @param outdated_by [MemoryObservation, nil] the source fact that outdated it (same project)
  # @return [MemoryObservation] existing
  # @raise [InactiveObservationError] when this row or `existing` is no longer active
  # @raise [ActiveRecord::RecordInvalid] when `existing` is on another entity or is this row
  def supersede_with!(existing, reason: nil, outdated_by: nil)
    self.class.transaction do
      lock!
      raise InactiveObservationError, "Inactive observations cannot be superseded." unless active?
      raise InactiveObservationError, "The replacement ##{existing.id} is not active." unless existing.reload.active?

      update!(
        status: SUPERSEDED_STATUS,
        obsoleted_at: Time.current,
        obsolescence_reason: reason.presence,
        superseded_by: existing,
        outdated_by: outdated_by
      )
    end

    existing
  end

  private

  def embedding_fields_changed?
    (previous_changes.keys & EMBEDDING_FIELDS).any?
  end

  def validity_range_is_ordered
    return if valid_from.blank? || valid_until.blank? || valid_until >= valid_from

    errors.add(:valid_until, "must be on or after valid_from")
  end

  def tags_are_strings
    return if tags.is_a?(Array) && tags.all? { |tag| tag.is_a?(String) }

    errors.add(:tags, "must be an array of strings")
  end

  def keywords_are_strings
    return if keywords.is_a?(Array) && keywords.all? { |keyword| keyword.is_a?(String) }

    errors.add(:keywords, "must be an array of strings")
  end

  def invalidate_keywords
    self.keywords_at = nil
    self.llm_keywords_at = nil
  end

  def llm_keywords_are_strings
    return if llm_keywords.is_a?(Array) && llm_keywords.all? { |word| word.is_a?(String) }

    errors.add(:llm_keywords, "must be an array of strings")
  end

  def request_fact_keywords
    FactKeywordsJob.request!
  rescue StandardError => e
    Rails.logger.warn "MemoryObservation#request_fact_keywords failed for id=#{id}: #{e.message}"
  end

  def lifecycle_state_is_consistent
    if active?
      errors.add(:obsoleted_at, "must be blank for active observations") if obsoleted_at.present?
      errors.add(:superseded_by, "must be blank for active observations") if superseded_by.present?
    elsif obsoleted_at.blank?
      errors.add(:obsoleted_at, "must be present for inactive observations")
    end

    if superseded? && superseded_by.blank?
      errors.add(:superseded_by, "must be present for superseded observations")
    elsif !superseded? && superseded_by.present?
      errors.add(:superseded_by, "is only valid for superseded observations")
    end

    return if superseded_by.blank?

    errors.add(:superseded_by, "cannot reference itself") if superseded_by.equal?(self) || superseded_by_id == id
    if superseded_by.memory_entity_id != memory_entity_id
      errors.add(:superseded_by, "must belong to the same entity")
    end
  end

  def replacement_attributes
    {
      memory_entity: memory_entity,
      content: content,
      confidence: confidence,
      source: source,
      valid_from: valid_from,
      valid_until: valid_until,
      perspective: perspective,
      tags: tags.dup
    }
  end

  def normalize_mutable_attributes(attributes, extra_attributes)
    base = attributes || {}
    base = base.to_h if base.respond_to?(:to_h)
    base = base.symbolize_keys if base.respond_to?(:symbolize_keys)

    base.merge(extra_attributes.symbolize_keys).slice(*MUTABLE_FIELDS)
  end

  def set_initial_embedding
    return if EmbeddingService.inline_embeddings_suppressed?
    # Under the membership lock: embedded when the outermost lock block exits (InlineDeferral).
    return if EmbeddingService.defer_inline_embedding(self)

    EmbeddingService.embed_observation(self)
  rescue StandardError => e
    Rails.logger.warn "MemoryObservation#set_initial_embedding failed: #{e.message}"
  end

  # Any write to embedded text invalidates the stored vector. Clear the stamp
  # inside the same UPDATE — even when the in-memory copy is already nil — so a
  # stamp written between our load and this save cannot survive it. Only
  # EmbeddingService#store_vector sets embedded_at (via compare-and-set).
  def invalidate_stale_embedding
    self.embedded_at = nil
    attribute_will_change!("embedded_at")
  end

  def refresh_embedding
    # Suppressed (bulk imports): the stamp was already cleared by
    # invalidate_stale_embedding — the deferred backfill re-embeds this row.
    return if EmbeddingService.inline_embeddings_suppressed?
    return if EmbeddingService.defer_inline_embedding(self)

    EmbeddingService.embed_observation(self)
  rescue StandardError => e
    Rails.logger.warn "MemoryObservation#refresh_embedding failed for id=#{id}: #{e.message}"
  end
end
