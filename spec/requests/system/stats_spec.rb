# frozen_string_literal: true

require "rails_helper"

# System › Graph stats: one GraphStats read, rendered as the page's nine sections, each entity linked to Explore.
RSpec.describe "System › Graph stats", type: :request do
  it "answers 403 to a guest and sends a signed-out visitor to the sign-in page" do
    get system_stats_path
    expect(response).to redirect_to(operator_login_path)

    enable_guest!
    sign_in_guest
    get system_stats_path
    expect(response).to have_http_status(:forbidden)
  end

  context "as the operator" do
    before { sign_in_operator }

    let!(:project) { MemoryEntity.create!(name: "SynthProject", entity_type: "Project") }
    let!(:widget) { fs_member!(project, "SynthWidget") }
    let!(:gadget) { fs_member!(project, "SynthGadget") }

    before do
      MemoryObservation.create!(memory_entity: widget, content: "SynthFact one")
      MemoryObservation.create!(memory_entity: widget, content: "SynthFact old", status: "obsolete", obsoleted_at: Time.current)
      MemoryRelation.create!(from_entity: widget, to_entity: gadget, relation_type: "uses")
      MaintenanceReport.create!(report_type: "orphans", data: { count: 4, entities: [] })
    end

    def doc = Nokogiri::HTML(response.body)
    def section(testid) = doc.at_css("[data-testid='#{testid}']")
    def cells(testid) = section(testid).css("tbody tr").map { |row| row.css("td").map { |cell| cell.text.strip } }

    it "shows every section, in order" do
      get system_stats_path

      expect(response).to have_http_status(:ok)
      expect(doc.css(".system-page > *").map { |node| node["data-testid"] }).to eq(
        %w[stats-totals stats-facts stats-projects stats-entity-types stats-relation-types stats-most-connected stats-god-nodes
           stats-recently-updated stats-maintenance]
      )
    end

    it "shows the totals as chips" do
      get system_stats_path

      chips = section("stats-totals").css(".system-stat").to_h { |chip| [ chip.at_css(".system-stat__label").text, chip.at_css(".system-stat__value").text ] }
      expect(chips).to eq("Entities" => "3", "Facts" => "2", "Relations" => "3", "Ended relations" => "0", "Audit rows" => AuditLog.count.to_s,
                          "Orphans" => "0", "God nodes" => "0")
    end

    it "shows the fact status mix with every status, the projects with Global, and the types" do
      get system_stats_path

      expect(section("stats-facts").text).to include("Active", "Obsolete", "Superseded")
      expect(section("stats-facts").css(".system-stat__value").map(&:text)).to eq(%w[1 1 0])
      expect(cells("stats-projects")).to eq(
        [ [ "SynthProject", "3", "1", "3" ], [ "Global (no project)", "0", "0", "0" ] ]
      )
      expect(cells("stats-entity-types")).to eq([ %w[Component 2], %w[Project 1] ])
      expect(cells("stats-relation-types")).to eq([ %w[part_of 2 0], %w[uses 1 0] ])
      expect(section("stats-projects").text).to include("one between two projects counts in both")
    end

    it "links entities to Explore and projects to their Explore view; types stay plain text" do
      get system_stats_path

      expect(section("stats-projects").at_css("a")["href"]).to eq(explore_path(project_id: project.id))
      expect(section("stats-most-connected").css("a").map { |link| link["href"] }).to include(explore_path(entity_id: widget.id))
      expect(section("stats-recently-updated").css("a").map { |link| link["href"] }).to include(explore_path(entity_id: gadget.id))
      expect(doc.css(".system-page td:not(:first-child) a")).to be_empty
    end

    it "shows an empty state for god nodes, with the threshold, and a list once there is one" do
      get system_stats_path
      expect(section("stats-god-nodes-empty").text).to include("more than #{GraphStats::GOD_NODE_DEGREE_THRESHOLD} relations")

      hub = MemoryEntity.create!(name: "SynthHub", entity_type: "Hub")
      EmbeddingService.suppress_inline_embeddings do
        rows = Array.new(GraphStats::GOD_NODE_DEGREE_THRESHOLD + 1) { |i| { name: "SynthLeaf#{i}", entity_type: "Leaf", created_at: Time.current, updated_at: Time.current } }
        MemoryEntity.insert_all!(rows)
        MemoryRelation.insert_all!(MemoryEntity.where(entity_type: "Leaf").pluck(:id).map do |id|
          { from_entity_id: hub.id, to_entity_id: id, relation_type: "calls", created_at: Time.current, updated_at: Time.current }
        end)
      end

      get system_stats_path
      expect(section("stats-god-nodes-empty")).to be_nil
      expect(section("stats-god-nodes").css("a").map { |link| link["href"] }).to eq([ explore_path(entity_id: hub.id) ])
    end

    it "shows recently updated entities with time elements" do
      get system_stats_path

      times = section("stats-recently-updated").css("time")
      expect(times.size).to eq(3)
      expect(times.map { |time| time["datetime"] }).to all(match(/\A\d{4}-\d\d-\d\dT/))
    end

    it "lists the latest maintenance reports and links to Background jobs" do
      get system_stats_path

      expect(section("stats-report-orphans").css("td").map(&:text).first(2)).to eq([ "Orphans", "4" ])
      expect(section("stats-open-jobs")["href"]).to eq(system_jobs_path)
    end

    it "keeps working on an empty graph" do
      MaintenanceReport.delete_all
      MemoryRelation.delete_all
      MemoryObservation.delete_all
      MemoryEntity.update_all(project_id: nil)
      MemoryEntity.delete_all

      get system_stats_path

      expect(response).to have_http_status(:ok)
      expect(section("stats-maintenance").text).to include("No maintenance report yet.")
      expect(section("stats-entity-types").text).to include("No entities yet.")
    end

    it "marks its sidebar entry current, and Background jobs links to the page" do
      get system_stats_path
      expect(doc.at_css("[data-testid='nav-system-stats']")["aria-current"]).to eq("page")
      expect(doc.at_css("[data-testid='nav-system-background-jobs']")["aria-current"]).to be_nil

      get system_jobs_path
      expect(Nokogiri::HTML(response.body).at_css("[data-testid='background-jobs-stats-link']")["href"]).to eq(system_stats_path)
    end
  end
end
