# frozen_string_literal: true

require "rails_helper"

# Saved searches: saved, renamed and deleted by the operator on the Search page, listed there and on Home.
# A guest reads the list. Synthetic data.
RSpec.describe "Saved searches", type: :request do
  let!(:alpha) { MemoryEntity.create!(name: "Alpha Service", entity_type: "Project") }
  let!(:widget) { fs_member!(alpha, "SynthWidget", "Component") }

  def html = Nokogiri::HTML(response.body)
  def saved!(name, **params) = SavedSearch.create!(name: name, search: { q: "synth" }.merge(params))

  context "as the operator" do
    before { sign_in_operator }

    it "saves the search on the page with its filters, and lists it as a link to the same search" do
      get search_path, params: { q: "synth", mode: "text", types: [ "Component" ], match: [ "", "name" ], page: 1 }
      form = html.at_css("form[data-testid='save-search-form']")
      fields = form.css("input[name^='search[']").map { |input| [ input["name"], input["value"] ] }
      expect(fields).to contain_exactly([ "search[q]", "synth" ], [ "search[mode]", "text" ], [ "search[types][]", "Component" ],
                                        [ "search[match][]", "name" ])
      expect(form["action"]).to eq(saved_searches_path)

      post saved_searches_path, params: { name: "Synth components", search: { q: "synth", mode: "text", types: [ "Component" ], match: [ "name" ] } }

      same_search = search_path(q: "synth", mode: "text", types: [ "Component" ], match: [ "name" ])
      expect(response).to redirect_to(same_search)
      follow_redirect!
      expect(flash[:notice]).to eq("Search saved as “Synth components”.")
      link = html.at_css("[data-testid='saved-search-link']")
      expect([ link.text, link["href"] ]).to eq([ "Synth components", same_search ])
    end

    it "offers no form without a query, or for a search that couldn't run" do
      [ {}, { q: "synth", project_id: 0 } ].each do |params|
        get search_path, params: params
        expect(html.at_css("[data-testid='save-search-form']")).to be_nil, params.to_s
      end
    end

    it "says why a search isn't saved, and stays on it" do
      saved!("Taken")

      post saved_searches_path, params: { name: "taken", search: { q: "widget" } }
      expect(response).to redirect_to(search_path(q: "widget"))
      expect(flash[:alert]).to eq("Not saved: a saved search has this name already.")

      post saved_searches_path, params: { name: "Bad filter", search: { q: "widget", project_id: "0" } }
      expect(flash[:alert]).to eq("Not saved: project_id must be the id of a Project entity.")
      post saved_searches_path, params: { name: "No search" }
      expect(flash[:alert]).to eq("Not saved: Query term cannot be blank.")
      post saved_searches_path, params: { name: { a: 1 }, search: "synth" }
      expect(response).to redirect_to(search_path)
      expect(SavedSearch.pluck(:name)).to eq([ "Taken" ])
    end

    it "refuses the second of two requests that save one name at once, as the unique key does" do
      saved!("Taken")
      allow(SavedSearch).to receive(:new).and_wrap_original do |original, *args, **options|
        original.call(*args, **options).tap { |search| search.define_singleton_method(:valid?) { |*| true } } # checked before the other was saved
      end

      post saved_searches_path, params: { name: "Taken", search: { q: "widget" } }

      expect(response).to redirect_to(search_path(q: "widget"))
      expect(flash[:alert]).to eq("Not saved: a saved search has this name already.")
      expect(SavedSearch.count).to eq(1)
    end

    it "renames and deletes one, and goes back to the search it was done from" do
      search = saved!("Old name")
      other = saved!("Other")
      from = search_url(q: "widget")

      patch saved_search_path(search), params: { name: "New name" }, headers: { "Referer" => from }
      expect(response).to redirect_to(from)
      expect(flash[:notice]).to eq("Renamed to “New name”.")

      patch saved_search_path(search), params: { name: "other" }
      expect(flash[:alert]).to eq("Not renamed: a saved search has this name already.")
      expect(search.reload.name).to eq("New name")

      delete saved_search_path(search), headers: { "Referer" => from }
      expect(response).to redirect_to(from)
      expect(flash[:notice]).to eq("“New name” deleted.")
      expect(SavedSearch.all).to eq([ other ])

      delete saved_search_path(search)
      expect(response).to redirect_to(search_path)
      expect(flash[:alert]).to eq("That saved search no longer exists.")
    end

    it "escapes a name wherever it's listed" do
      saved!("<b>synth</b>")

      get search_path
      expect(html.at_css("[data-testid='saved-search-link']").text).to eq("<b>synth</b>")
      get home_section_path(:searches)
      expect(html.at_css("[data-testid='saved-search-link']").text).to eq("<b>synth</b>")
    end

    it "shows them on Home, as links only" do
      get home_section_path(:searches)
      expect(html.text).to include("No saved search yet")

      saved!("Synth components", types: [ "Component" ])
      get home_section_path(:searches)
      link = html.at_css("[data-testid='saved-search-link']")
      expect(link["href"]).to eq(search_path(q: "synth", types: [ "Component" ]))
      expect(link["data-turbo-frame"]).to eq("_top")
      expect(html.css("form, button")).to be_empty
    end

    it "answers the command palette's list as JSON" do
      saved!("Synth components", types: [ "Component" ])

      get saved_searches_path, headers: { "Accept" => "application/json" }

      expect(response.parsed_body).to eq([ { "name" => "Synth components", "path" => search_path(q: "synth", types: [ "Component" ]) } ])
    end
  end

  context "as a guest" do
    before do
      enable_guest!
      sign_in_guest
    end

    it "lists them and changes none" do
      search = saved!("Synth components")

      get search_path, params: { q: "synth" }
      expect(html.at_css("[data-testid='saved-search-link']").text).to eq("Synth components")
      expect(html.at_css("[data-testid='save-search-form']")).to be_nil
      expect(html.css("form[action^='#{saved_searches_path}']")).to be_empty

      get saved_searches_path, headers: { "Accept" => "application/json" }
      expect(response.parsed_body.size).to eq(1)

      post saved_searches_path, params: { name: "Guest", search: { q: "synth" } }
      expect(response).to have_http_status(:forbidden)
      patch saved_search_path(search), params: { name: "Guest" }
      expect(response).to have_http_status(:forbidden)
      delete saved_search_path(search)
      expect(response).to have_http_status(:forbidden)
      expect(SavedSearch.pluck(:name)).to eq([ "Synth components" ])
    end
  end
end
