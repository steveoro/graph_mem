# frozen_string_literal: true

# One label of the topic vocabulary (Dream State R4-1a, docs/plans/done/knowledge-consolidation-plan.md item 4):
# an aspect (one of TopicLabelSeed::ASPECTS, closed and fixed in code) or a theme (open). `key` is what every
# lookup compares; it is set from `label` before every validation, so no path writes one without the other.
# A variant (an alias, on the page) reads as the end of its `variant_of` chain; an ignored label is never read. A theme
# row may be a variant of an aspect ("docs" of "documentation", answer 49), an aspect of nothing. Rows are never deleted.
#
# `decided_at` says the operator decided on the label, and `decided_by` who; every rule reads `decided_at`.
# `decided_by` alone is the pass that asked whether the word means an existing label (KnowledgeConsolidation::Aliases):
# on a variant it found that alias, on any other label the answer was none. Such a label isn't decided, and isn't asked
# about again. A fold by the count or the seed clears it, so a variant with it is always an alias the pass found.
#
#   TopicLabel.clean(" Test  Factories ") # => "test factories"
#   TopicLabel.key_for("User factories")  # => "user factory"
#   TopicLabel.create!(label: "retry policy", label_group: "theme", status: "counting", source: "learned").key # => "retry policy"
class TopicLabel < ApplicationRecord
  GROUPS = %w[aspect theme].freeze
  STATUSES = %w[counting adopted variant ignored].freeze
  SOURCES = %w[seed learned agent operator].freeze
  MAX_LENGTH = 40
  # They separate lists in prompts and on the page: never inside a label.
  SEPARATORS = [ "|", ",", ";" ].freeze

  serialize :own_project_ids, coder: JSON

  belongs_to :variant_of, class_name: "TopicLabel", optional: true
  has_many :topic_assignments, dependent: nil

  before_validation { self.key = self.class.key_for(label) unless label.nil? }

  validates :label, presence: true
  validates :key, presence: true, uniqueness: { case_sensitive: true }
  validates :label_group, inclusion: { in: GROUPS }
  validates :status, inclusion: { in: STATUSES }
  validates :source, inclusion: { in: SOURCES }
  validate :label_form
  validate :variant_link

  scope :themes, -> { where(label_group: "theme") }

  # The form rules (plan item 2): lowercased, trimmed and squeezed; 1-MAX_LENGTH characters with a letter
  # and no separator.
  #
  # @param raw [Object] an answer's or a writer's label
  # @return [String, nil] the clean form; nil when the rules refuse it
  def self.clean(raw)
    return nil unless raw.is_a?(String)

    form = raw.downcase.gsub(/[[:space:]]+/, " ").strip
    return nil unless form.length.between?(1, MAX_LENGTH) && form.match?(/\p{L}/)

    SEPARATORS.any? { |separator| form.include?(separator) } ? nil : form
  end

  # @param text [String]
  # @return [String] the key a label is looked up by: FactKeywords::LlmWords.key of the squeezed form
  #   (lowercase, "_" and "-" dropped, the last word singular)
  def self.key_for(text) = FactKeywords::LlmWords.key(text.to_s.squish)

  # Writes a label's row, or finds the one another writer (the pass, an agent's call, the seed) put there since the
  # vocabulary was read, committed or not: the unique key refuses the second row, or the validation sees the first.
  #
  # @param form [String] a clean form
  # @param attributes [Hash] the row's other columns
  # @return [TopicLabel] #previously_new_record? tells whether this call wrote it
  def self.write_or_find!(form, **attributes)
    key = key_for(form)
    create_or_find_by!(key: key) { |row| row.assign_attributes(label: form, **attributes) }
  rescue ActiveRecord::RecordInvalid => e
    find_by(key: key) || raise(e)
  end

  # @return [Boolean]
  def aspect? = label_group == "aspect"

  # @return [Boolean]
  def theme? = label_group == "theme"

  # @return [Boolean]
  def seed? = source == "seed"

  # @return [Boolean]
  def ignored? = status == "ignored"

  # @return [Boolean]
  def variant? = status == "variant"

  # @return [Boolean] an alias the pass found, which the operator hasn't decided on since
  def found_by_pass? = variant? && decided_at.nil? && decided_by.present?

  # @return [Array<Integer>] the projects whose answers or agents used its own words
  def own_projects = Array(own_project_ids).map(&:to_i)

  # A project's answer or agent used the label's own words: it joins #own_projects, which the cloud rule reads
  # (TopicLabelMatch), without waiting for the next count. A seed needs none.
  #
  # @param project_id [Integer]
  # @return [void]
  def used_by!(project_id)
    return if seed? || own_projects.include?(project_id)

    update_columns(own_project_ids: (own_projects + [ project_id ]).sort)
  end

  private

  def label_form
    errors.add(:label, "must be 1-#{MAX_LENGTH} characters with a letter and no | , or ;") unless label.nil? || self.class.clean(label)
  end

  def variant_link
    if variant?
      errors.add(:variant_of, "must be set for a variant") if variant_of.nil?
      errors.add(:variant_of, "is never set on an aspect") if aspect?
      errors.add(:variant_of, "can't be itself") if variant_of_id && variant_of_id == id
    elsif variant_of_id
      errors.add(:variant_of, "is only set on a variant")
    end
  end
end
