# frozen_string_literal: true

require "rails_helper"

# UI-7 S6: System › Activity, every change set newest first (50 a page), Undo only while undoable.
RSpec.describe "System › Activity", type: :request do
  def change_set(summary, **attributes)
    ChangeSet.create!({ uuid: SecureRandom.uuid, kind: "graph.write", actor: "agent:synth-client", summary: summary,
                        undo_strategy: "audit", undoable_until: 1.day.from_now }.merge(attributes))
  end

  it "answers 403 to a guest and sends a signed-out visitor to the sign-in page" do
    get system_activity_path
    expect(response).to redirect_to(operator_login_path)

    enable_guest!
    sign_in_guest
    get system_activity_path
    expect(response).to have_http_status(:forbidden)
  end

  context "as the operator" do
    before { sign_in_operator }

    it "lists change sets newest first, with Undo only for an undoable one" do
      old = change_set("wrote 2 observations to SynthWidget", created_at: 2.hours.ago, undoable_until: 1.hour.ago)
      undone = change_set("renamed Gadget Project", created_at: 1.hour.ago, undone_at: 10.minutes.ago)
      fresh = change_set("merged SynthWidget Twin into SynthWidget")

      get system_activity_path

      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      expect(doc.css("[data-testid^='activity-row-']").map { |row| row["data-testid"] })
        .to eq([ fresh, undone, old ].map { |set| "activity-row-#{set.uuid}" })
      expect(doc.at_css("[data-testid='activity-undo-#{fresh.uuid}']")).to be_present
      expect(doc.at_css("[data-testid='activity-undo-#{old.uuid}']")).to be_nil
      expect(doc.at_css("[data-testid='activity-row-#{undone.uuid}']").text).to include("undone")
      expect(doc.at_css("[data-testid='activity-row-#{fresh.uuid}'] form")["action"]).to eq(undo_change_path(fresh.uuid))
      expect(doc.at_css("[data-testid='activity-audit-log-link']")["href"]).to eq(system_audit_log_path)
    end

    it "shows the actor, the claim on a second line, and the kind in words" do
      mcp = change_set(nil, actor: "mcp:graph_write", actor_claim: "client=synth-client-a · <b>synth</b>")
      nameless = change_set(nil, kind: "review.apply", actor: nil)

      get system_activity_path

      doc = Nokogiri::HTML(response.body)
      row = doc.at_css("[data-testid='activity-row-#{mcp.uuid}']")
      expect(row.text).to include("Graph write", "graph.write", "mcp:graph_write")
      expect(row.at_css("[data-testid='activity-claim']").text).to eq("claimed: client=synth-client-a · <b>synth</b>")
      expect(row.at_css("b")).to be_nil
      expect(doc.at_css("[data-testid='activity-row-#{nameless.uuid}']").text).to include("Review apply", "unknown")
    end

    it "says why a relation type sweep's change set can't be undone (R1a)" do
      sweep = change_set("relation types canonicalized: 3 retyped", kind: "dream.relation_types", actor: "compaction:7",
                                                                   undo_strategy: "none", undoable_until: nil,
                                                                   not_undoable_reason: "relation_canonicalization")

      get system_activity_path

      row = Nokogiri::HTML(response.body).at_css("[data-testid='activity-row-#{sweep.uuid}']")
      expect(row.at_css("[data-testid='activity-undo-#{sweep.uuid}']")).to be_nil
      expect(row.at_css("[data-testid='activity-not-undoable']").text)
        .to eq("not undoable: relation types canonicalized: reverse by hand from the sweep report or the audit rows")
      expect(row.text).to include("dream.relation_types")
    end

    it "pages 50 change sets at a time" do
      ChangeSet.insert_all!(Array.new(51) do |index|
        { uuid: SecureRandom.uuid, kind: "graph.write", actor: "agent:synth-client", summary: "synthetic change #{index}",
          undo_strategy: "audit", created_at: index.minutes.ago, updated_at: Time.current }
      end)

      get system_activity_path
      expect(Nokogiri::HTML(response.body).css("[data-testid^='activity-row-']").size).to eq(50)

      get system_activity_path(page: 2)
      expect(Nokogiri::HTML(response.body).css("[data-testid^='activity-row-']").size).to eq(1)
    end

    describe "filters" do
      let!(:write) { change_set("wrote SynthWidget", kind: "graph.write", actor: "mcp:codex", tool_name: "graph_write") }
      let!(:edit) { change_set("edited SynthWidget", kind: "graph.edit", actor: "mcp:claude", tool_name: "graph_edit") }
      let!(:bare) { change_set("bare mcp actor", kind: "graph.write", actor: "mcp", tool_name: "graph_write") }
      let!(:run7) { change_set("compaction run 7", kind: "compaction.auto_merge", actor: "compaction:7", tool_name: nil) }
      let!(:run70) { change_set("compaction run 70", kind: "compaction.auto_merge", actor: "compaction:70", tool_name: nil) }
      let!(:operator) { change_set("renamed Gadget", kind: "merge", actor: "operator:synth@127.0.0.1", tool_name: nil) }
      let!(:lookalike) { change_set("not a family match", kind: "merge", actor: "mcpx:other", tool_name: nil) }

      def doc = Nokogiri::HTML(response.body)
      def listed = doc.css("[data-testid^='activity-row-']").map { |row| row["data-testid"].delete_prefix("activity-row-") }
      def uuids(*sets) = sets.map(&:uuid)

      it "offers sorted distinct kinds (in words), tools and actor families, each with an Any" do
        get system_activity_path

        selects = doc.css("[data-testid='activity-filters'] select").to_h { |select| [ select["name"], select.css("option").map(&:text) ] }
        expect(selects["kind"]).to eq([ "Any", "Compaction auto-merge", "Graph edit", "Graph write", "Merge" ])
        expect(selects["tool"]).to eq([ "Any", "graph_edit", "graph_write" ])
        expect(selects["actor"]).to eq([ "Any", "compaction", "mcp", "mcpx", "operator" ])
        expect(doc.at_css("[data-testid='activity-filter-count']")).to be_nil
      end

      it "filters by kind and by tool, exactly" do
        get system_activity_path(kind: "graph.write")
        expect(listed).to match_array(uuids(write, bare))

        get system_activity_path(tool: "graph_edit")
        expect(listed).to eq(uuids(edit))

        get system_activity_path(kind: "graph.write", tool: "graph_edit")
        expect(listed).to be_empty
      end

      it "matches an actor value without a colon as a family, and one with a colon exactly" do
        get system_activity_path(actor: "mcp")
        expect(listed).to match_array(uuids(write, edit, bare))

        get system_activity_path(actor: "compaction")
        expect(listed).to match_array(uuids(run7, run70))

        get system_activity_path(actor: "compaction:7")
        expect(listed).to eq(uuids(run7))
        expect(doc.at_css("#activity_filter_actor option[selected]").text).to eq("compaction:7")
      end

      it "treats LIKE wildcards in an actor value literally" do
        %w[% mc_ m%].each do |actor|
          get system_activity_path(actor: actor)
          expect(listed).to be_empty, actor
        end
      end

      it "combines the filters and shows the count line" do
        get system_activity_path(actor: "mcp", kind: "graph.write")

        expect(listed).to match_array(uuids(write, bare))
        expect(doc.at_css("[data-testid='activity-filter-count']").text).to eq("2 of 7 change sets")
        expect(doc.at_css("#activity_filter_kind option[selected]")["value"]).to eq("graph.write")
        expect(doc.at_css("#activity_filter_actor option[selected]")["value"]).to eq("mcp")
      end

      it "ignores blank filters and params that are not filters" do
        get system_activity_path(kind: "", actor: "", tool: "", other: "x")

        expect(listed.size).to eq(7)
        expect(doc.at_css("[data-testid='activity-filter-count']")).to be_nil
      end

      it "says so when nothing matches, and Reset links to the unfiltered feed" do
        get system_activity_path(kind: "merge", tool: "graph_edit")

        expect(doc.at_css("[data-testid='activity-empty']").text).to include("No change set matches these filters")
        expect(doc.at_css("[data-testid='activity-filter-count']").text).to eq("0 of 7 change sets")
        expect(doc.at_css("#btn-activity-reset")["href"]).to eq(system_activity_path)
      end

      it "keeps the filters in the page links" do
        ChangeSet.insert_all!(Array.new(51) do |index|
          { uuid: SecureRandom.uuid, kind: "graph.write", actor: "mcp:synth-client", tool_name: "graph_write", summary: "synthetic change #{index}",
            undo_strategy: "audit", created_at: index.minutes.from_now, updated_at: Time.current }
        end)

        get system_activity_path(actor: "mcp", tool: "graph_write")
        expect(listed.size).to eq(50)
        next_href = doc.at_css("a[rel='next']")["href"]
        expect(Rack::Utils.parse_nested_query(URI(next_href).query)).to eq("actor" => "mcp", "tool" => "graph_write", "page" => "2")

        get next_href
        expect(listed.size).to eq(3)
        expect(doc.at_css("[data-testid='activity-filter-count']").text).to eq("53 of 58 change sets")
      end
    end
  end
end
