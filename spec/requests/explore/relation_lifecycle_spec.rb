# frozen_string_literal: true

require "rails_helper"

# Relation lifecycle, R2-3: the entity panel's ended rows, dates, End… and Reactivate, and Explore's
# add-relation dates (an ended relation added again comes back active). Synthetic data.
RSpec.describe "Explore › relation lifecycle", type: :request do
  let!(:project) { fs_project!("SynthApp") }
  let!(:library) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Gem") }
  let!(:uses) { MemoryRelation.create!(from_entity: project, to_entity: library, relation_type: "depends_on", valid_from: Time.utc(2025, 6, 1)) }
  let!(:uses_parser) { MemoryRelation.create!(from_entity: project, to_entity: parser, relation_type: "depends_on") }

  def end_relation(relation, reason:, valid_until: nil, panel: project)
    post end_relation_explore_relation_path(relation), params: { reason: reason, valid_until: valid_until, panel_id: panel.id }, headers: stream_headers
  end

  def panel_doc = Nokogiri::HTML(turbo_stream_for("update", "entity-panel")&.inner_html.to_s)

  it_behaves_like "an operator-only Explore write", -> { end_relation(uses, reason: "SynthLib was removed") }
  it_behaves_like "an operator-only Explore write", -> { post reactivate_explore_relation_path(uses), headers: stream_headers }

  context "as the operator" do
    before { sign_in_operator }

    it "ends a relation with its reason and valid until, in an undoable explore.relation_end change set" do
      end_relation(uses, reason: "SynthLib was replaced by SynthParser", valid_until: "2026-03-31")

      expect(response).to have_http_status(:ok)
      expect(toast_text).to include("Ended 'SynthApp depends_on SynthLib'.")
      expect(uses.reload).to have_attributes(status: "ended", ended_reason: "SynthLib was replaced by SynthParser", valid_until: Date.new(2026, 3, 31).in_time_zone)
      set = ChangeSet.sole
      expect(set).to have_attributes(kind: "explore.relation_end", undo_strategy: "audit")
      expect(graph_changed_payload["changed"]).to contain_exactly(project.id.to_s, library.id.to_s)

      ended = panel_doc.css("[data-testid='entity-panel-ended-row']").sole
      expect(ended.at_css("[data-testid='entity-panel-ended-on']").text).to eq("ended #{Date.current}: SynthLib was replaced by SynthParser")
      expect(ended.at_css("[data-testid='entity-panel-relation-dates']").text).to eq("from 2025-06-01 · until 2026-03-31")
      expect(panel_doc.css("[data-testid='entity-panel-outgoing'] [data-testid='entity-panel-relation-row']").map { |row| row["data-relation-id"].to_i })
        .to eq([ uses_parser.id ])

      expect(ChangeSetUndo.call(set.uuid, actor: "operator:synth@127.0.0.1")).to be_ok
      expect(uses.reload).to be_active
    end

    it "refuses an end without a reason, a bad day, an ended relation, and a part_of" do
      end_relation(uses, reason: " ")
      expect(response).to have_http_status(:unprocessable_content)
      expect(toast_text).to include("Say why the relation ended.")
      expect(panel_doc.at_css("details[data-testid='entity-panel-end-relation'][open] [data-testid='entity-panel-form-error']")).to be_present

      [ "31/03/2026", "99999-01-01", "0999-12-31" ].each do |value|
        end_relation(uses, reason: "gone", valid_until: value)
        expect(response).to have_http_status(:unprocessable_content), value
        expect(toast_text).to include("Dates are days, as YYYY-MM-DD.")
      end

      widget = fs_member!(project, "SynthWidget")
      end_relation(MemoryRelation.find_by!(from_entity_id: widget.id, relation_type: "part_of"), reason: "gone", panel: widget)
      expect(toast_text).to include("a part_of is never ended")

      RelationLifecycle.end!(uses, reason: "SynthLib was removed")
      end_relation(uses, reason: "again")
      expect(toast_text).to include("'SynthApp depends_on SynthLib' is already ended.")
      expect(ChangeSet.count).to eq(0)
    end

    it "reactivates an ended relation from the panel of either end" do
      RelationLifecycle.end!(uses, reason: "SynthLib was removed", valid_until: Time.utc(2026, 3, 31))

      post reactivate_explore_relation_path(uses, panel_id: library.id), headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect(toast_text).to include("Reactivated 'SynthApp depends_on SynthLib'.")
      expect(uses.reload).to have_attributes(status: "active", ended_at: nil, valid_until: nil)
      expect(ChangeSet.sole.kind).to eq("explore.relation_reactivate")
      expect(panel_doc.at_css("[data-testid='entity-panel-body']")["data-entity-id"]).to eq(library.id.to_s)
      expect(panel_doc.at_css("[data-testid='entity-panel-ended']")).to be_nil
    end

    it "shows End… on active rows but a part_of, and Reactivate on ended ones, in the panel" do
      widget = fs_member!(project, "SynthWidget")
      RelationLifecycle.end!(uses, reason: "SynthLib was removed")

      get entity_panel_path(project)

      doc = Nokogiri::HTML(response.body)
      rows = doc.css("[data-testid='entity-panel-relation-row']").index_by { |row| row["data-relation-id"].to_i }
      part_of = MemoryRelation.find_by!(from_entity_id: widget.id, relation_type: "part_of")
      expect(rows.keys).to contain_exactly(uses_parser.id, part_of.id)
      expect(rows[uses_parser.id].at_css("[data-testid='entity-panel-end-relation']")).to be_present
      expect(rows[part_of.id].at_css("[data-testid='entity-panel-end-relation']")).to be_nil
      expect(doc.at_css("[data-testid='entity-panel-ended'] h3").text).to eq("Ended relations (1)")
      expect(doc.at_css("[data-testid='entity-panel-ended-row'] [data-testid='entity-panel-reactivate']")).to be_present
    end

    it "takes the dialog's dates on add, and reactivates an ended relation added again" do
      get new_explore_relation_path(from_id: library.id, to_id: parser.id), headers: { "Turbo-Frame" => "explore-dialog" }
      expect(Nokogiri::HTML(response.body).css("input[type='date']").map { |input| input["name"] }).to eq(%w[valid_from valid_until])

      post explore_relations_path, params: { from_id: library.id, to_id: parser.id, relation_type: "relates_to", valid_from: "2026-01-15" },
                                   headers: stream_headers
      expect(response).to have_http_status(:ok)
      expect(MemoryRelation.find_by!(from_entity_id: library.id, to_entity_id: parser.id).valid_from).to eq(Date.new(2026, 1, 15).in_time_zone)

      RelationLifecycle.end!(uses, reason: "SynthLib was removed")
      post explore_relations_path, params: { from_id: project.id, to_id: library.id, relation_type: "depends_on" }, headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect(toast_text).to include("Reactivated 'SynthApp depends_on SynthLib' (it had ended: SynthLib was removed).")
      expect(uses.reload).to be_active
      expect(ChangeSet.order(:id).last.kind).to eq("explore.relation_reactivate")
    end
  end
end
