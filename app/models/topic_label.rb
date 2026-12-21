# frozen_string_literal: true

# One label of the topic vocabulary (Dream State R4-1a, docs/plans/knowledge-consolidation-plan.md item 4):
# an aspect (one of TopicLabelSeed::ASPECTS, closed and fixed in code) or a theme (open). `key` is what every
# lookup compares; it is set from `label` before every validation, so no path writes one without the other.
# A variant reads as the end of its `variant_of` chain; an ignored label is never read. Rows are never deleted.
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

  # @return [Array<Integer>] the projects whose answers or agents used its own words
  def own_projects = Array(own_project_ids).map(&:to_i)

  private

  def label_form
    errors.add(:label, "must be 1-#{MAX_LENGTH} characters with a letter and no | , or ;") unless label.nil? || self.class.clean(label)
  end

  def variant_link
    if variant?
      errors.add(:variant_of, "must be set for a variant") if variant_of.nil?
      errors.add(:variant_of, "must be in the same group") if variant_of && variant_of.label_group != label_group
      errors.add(:variant_of, "can't be itself") if variant_of_id && variant_of_id == id
    elsif variant_of_id
      errors.add(:variant_of, "is only set on a variant")
    end
  end
end
