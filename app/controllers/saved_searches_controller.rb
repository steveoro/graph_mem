# frozen_string_literal: true

# The Search page's saved searches (SavedSearch). The page lists them (search/_saved) and so does Home; `index` is the
# command palette's list. A guest may read it; saving, renaming and deleting are the operator's.
class SavedSearchesController < ApplicationController
  allow_guest :index

  # GET /saved_searches: `[{ "name": "Alpha rules", "path": "/search?q=rule" }]`, by name
  def index
    render json: SavedSearch.listed.map { |search| { name: search.name, path: search_path(search.params) } }
  end

  # POST /saved_searches (name, search: the Search page's parameters); back to that search
  def create
    saved = SavedSearch.new(name: params[:name].to_s, search: search_params)
    if store { saved.save }
      redirect_to search_path(saved.params), notice: t("search.saved.created", name: saved.name)
    else
      redirect_to search_path(saved.params), alert: t("search.saved.not_saved", reason: reason(saved))
    end
  end

  # PATCH /saved_searches/:id (name)
  def update
    with_saved_search do |saved|
      if store { saved.update(name: params[:name].to_s) }
        { notice: t("search.saved.renamed", name: saved.name) }
      else
        { alert: t("search.saved.not_renamed", reason: reason(saved)) }
      end
    end
  end

  # DELETE /saved_searches/:id
  def destroy
    with_saved_search do |saved|
      saved.destroy!
      { notice: t("search.saved.deleted", name: saved.name) }
    end
  end

  private

  def search_params
    search = params[:search]
    search.is_a?(ActionController::Parameters) ? search.permit(*SearchController::PERMITTED) : {}
  end

  # Yields the row for its flash message, then goes back to the page the form was on.
  def with_saved_search
    saved = SavedSearch.find_by(id: params[:id])
    message = saved ? yield(saved) : { alert: t("search.saved.not_found") }
    redirect_back_or_to search_path, allow_other_host: false, status: :see_other, **message
  end

  # Two requests with one name at once: the unique key refuses the second, as the validation would.
  def store
    yield
  rescue ActiveRecord::RecordNotUnique
    false
  end

  def reason(saved) = saved.errors.map(&:message).first || t("activerecord.errors.models.saved_search.attributes.name.taken")
end
