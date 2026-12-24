# frozen_string_literal: true

# A search of the Search page kept under a name (docs/plans/done/ranking-undo-and-ui-plan.md, item 6): the page's own URL
# parameters, checked as the page checks them. The operator saves, renames and deletes them; a guest reads the list.
#
#   search = SavedSearch.create!(name: "Alpha rules", search: { q: "rule", types: [ "BestPractice" ] })
#   search.params # => { "q" => "rule", "types" => [ "BestPractice" ] }, for search_path
class SavedSearch < ApplicationRecord
  MAX = 50
  NAME_LENGTH = 80

  attribute :params, :json

  normalizes :name, with: ->(name) { name.squish }

  validates :name, length: { in: 1..NAME_LENGTH, message: :length }, uniqueness: { case_sensitive: false, message: :taken }
  validate :search_runs
  validate :room_for_one_more, on: :create

  scope :listed, -> { order(:name) }

  # @param params [Hash, ActionController::Parameters] the Search page's parameters; unknown ones, the page number and
  #   the defaults are dropped
  def search=(params)
    checked = GraphSearch::Page.check(params)
    @search_error = checked.error
    self.params = checked.url_params
  end

  private

  def search_runs = (errors.add(:base, @search_error) if @search_error)

  def room_for_one_more = (errors.add(:base, :full, max: MAX) if self.class.count >= MAX)
end
