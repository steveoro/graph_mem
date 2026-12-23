# frozen_string_literal: true

require "rails_helper"

# UI-5b C2: /review (operator only).
RSpec.describe "Review & Fix", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:widget) { MemoryEntity.create!(name: "SynthWidget", entity_type: "Component") }
  let!(:beta) { MemoryEntity.create!(name: "Beta Service", entity_type: "Component") }
  let(:turbo) { { "Accept" => "text/vnd.turbo-stream.html" } }

  def seed(*items)
    CompactionReviewService.seed_report(report_type: "compaction_review", source: "test",
                                        items: items.map { |item| item.merge(id: SecureRandom.uuid) })
  end

  def proposal(from = widget, to = beta, type: "depends_on")
    seed({ kind: "relationship_proposal", from_entity_id: from.id, to_entity_id: to.id, relation_type: type,
           confidence_band: "high", score: 14 }).sole
  end

  context "as the operator" do
    before { sign_in_operator }

    it "renders every view, the group frame, the detail pane and the previews" do
      row = proposal
      %w[attention kind project errors scan resolved policies].each do |view|
        get review_path(view: view)
        expect(response).to have_http_status(:ok), view
      end
      get review_path(q: "SynthWidget")
      expect(response.body).to include("Results for")
      get review_group_path(key: row.group_key)
      expect(response.body).to include(row.row_uuid)
      get review_row_path(row.row_uuid)
      expect(response.body).to include('data-testid="review-detail-card"', "Creates &#39;SynthWidget&#39; depends_on &#39;Beta Service&#39;")
      get review_row_preview_path(row.row_uuid)
      expect(response.body).to include('data-testid="review-preview-card"')
      get review_group_preview_path(key: row.group_key, op: "apply")
      expect(response.body).to include('data-testid="group-preview-card"')
    end

    it "applies a row with an Undo toast, and the Undo button reverts it" do
      row = proposal

      post review_row_apply_path(row.row_uuid), headers: turbo

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('target="toasts"', 'data-testid="toast-undo-button"', "remove", "maintenance_report_row_#{row.id}")
      uuid = ChangeSet.find(row.reload.change_set_id).uuid
      post undo_change_path(uuid), headers: { "HTTP_REFERER" => review_path }
      expect(row.reload.status).to eq("active")
    end

    it "says why when the action can't be undone" do
      stub_const("ChangeSet::MAX_SNAPSHOT_BYTES", 10)
      row = seed({ kind: "delete_entity", entity_id: beta.id, reason: "synthetic" }).sole

      post review_row_apply_path(row.row_uuid), headers: turbo

      expect(response.body).to include("can&#39;t be undone: too large to snapshot")
      expect(response.body).not_to include("toast-undo")
    end

    it "offers Undo after an entity delete, and the entity comes back" do
      row = seed({ kind: "delete_entity", entity_id: beta.id, reason: "synthetic" }).sole

      post review_row_apply_path(row.row_uuid), headers: turbo
      expect(response.body).to include('data-testid="toast-undo-button"')
      expect(MemoryEntity.exists?(beta.id)).to be(false)

      post undo_change_path(ChangeSet.find(row.reload.change_set_id).uuid), headers: { "HTTP_REFERER" => review_path }
      expect(MemoryEntity.exists?(beta.id)).to be(true)
      expect(row.reload.status).to eq("active")
    end

    it "dismisses, snoozes, restores and edits a row" do
      row = proposal
      post review_row_snooze_path(row.row_uuid), params: { days: 7 }, headers: turbo
      expect(row.reload.status).to eq("ignored")
      post review_row_dismiss_path(row.row_uuid), params: { reason: "synthetic" }, headers: turbo
      expect(row.reload.status).to eq("dismissed")
      post review_row_restore_path(row.row_uuid), headers: turbo
      expect(row.reload.status).to eq("active")
      patch review_row_path(row.row_uuid), params: { relation_type: "relates_to" }, headers: turbo
      expect(response).to have_http_status(:ok)
      expect(row.reload.effective_payload["relation_type"]).to eq("relates_to")
    end

    describe "refresh after a row action (1.86.2)" do
      def streams = Nokogiri::HTML5.fragment(response.body).css("turbo-stream").map { |node| [ node["action"], node["target"] ] }
      def stream_html(action, target) = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[action='#{action}'][target='#{target}']").to_html

      it "clears the detail pane, removes the emptied group card and updates the rail after applying its last row" do
        row = proposal
        dom = ApplicationController.helpers.review_group_dom_id(row.group_key)

        post review_row_apply_path(row.row_uuid), headers: turbo

        expect(streams).to include([ "update", "review-detail" ], [ "remove", dom ], [ "replace", "review-rail-count-attention" ],
                                   [ "replace", "review-rail-count-kind" ], [ "replace", "review-rail-count-errors" ],
                                   [ "replace", "review-rail-count-scan" ])
        expect(stream_html("update", "review-detail")).to include('data-testid="review-detail-done"')
      end

      # Only the card's counts: a whole-card replace would close the group's open row list (Graphy).
      it "updates the group card's counts, not the card, when one of two rows is dismissed" do
        row = proposal
        other = proposal(beta, widget)
        other.update_column(:group_key, row.group_key)

        post review_row_dismiss_path(row.row_uuid), headers: turbo

        dom = ApplicationController.helpers.review_group_dom_id(row.group_key)
        expect(streams).to include([ "update", "#{dom}-meta" ])
        expect(streams).not_to include([ "replace", dom ], [ "remove", dom ])
        expect(stream_html("update", "#{dom}-meta")).to include("<template>1 suggestion\n")
      end

      it "leaves the detail pane and the group card alone on Save, and streams only the toast on a failure" do
        row = proposal
        patch review_row_path(row.row_uuid), params: { relation_type: "relates_to" }, headers: turbo
        expect(streams).to eq([ [ "update", "toasts" ] ])

        post review_row_dismiss_path(SecureRandom.uuid), headers: turbo
        expect(response).to have_http_status(:not_found)
        expect(streams).to eq([ [ "update", "toasts" ] ])
      end

      it "streams the rail counts after a group action" do
        row = proposal

        post review_group_dismiss_path, params: { key: row.group_key, row_uuids: [ row.row_uuid ] }, headers: turbo

        expect(streams).to include([ "remove", ApplicationController.helpers.review_group_dom_id(row.group_key) ], [ "replace", "review-rail-count-kind" ])
        expect(stream_html("replace", "review-rail-count-kind")).to include("hidden")
      end
    end

    describe "the inbox-zero line of the last maintenance run (R3-3b, answer 25)" do
      def last_run_line = Nokogiri::HTML5(response.body).at_css("[data-testid='review-last-maintenance-run']")

      after { OperationProgress.where(operation_type: "scheduled_run").delete_all }

      it "shows when the scheduled run finished and how many of its steps were done, only once one has finished" do
        get review_path
        expect(response.body).to include('data-testid="review-inbox-zero"')
        expect(last_run_line).to be_nil

        steps = %w[ChangeSetPruneJob FactKeywordsJob ReviewPolicyJob].map { |entry| ScheduledRun::Step.new(entry: entry, schedule: nil) }
        row = ScheduledRunJob.start!(steps: steps, trigger: "idle")
        get review_path
        expect(last_run_line).to be_nil # running: not finished

        finished = Time.zone.local(2026, 12, 9, 15, 30)
        details = row.details.merge("steps" => row.details["steps"].zip(%w[done skipped done]).map { |step, outcome| step.merge("outcome" => outcome) })
        row.update!(status: "completed", finished_at: finished, details: details)
        get review_path
        expect(last_run_line.text.squish).to eq("Last maintenance run #{I18n.l(finished, format: :short)}, 2 of 3 steps done")
        expect(response.body).not_to include("Next compaction run")

        # Graphy #238: a newer idle run, paused because this very visit is activity, leaves the completed one shown.
        newer = ScheduledRunJob.start!(steps: steps, trigger: "idle")
        ScheduledRunJob.stop!(newer, live: false, for_activity: true)
        expect(ScheduledRunJob.current).to eq(newer)
        get review_path
        expect(last_run_line.text.squish).to eq("Last maintenance run #{I18n.l(finished, format: :short)}, 2 of 3 steps done")
      end
    end

    describe "GET /review/live (1.86.2)" do
      def live_streams = Nokogiri::HTML5.fragment(response.body).css("turbo-stream").map { |node| [ node["action"], node["target"] ] }
      def live_active = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[target='review-live-state'] template").inner_html[/data-active="(\w+)"/, 1]

      it "streams the rail counts and the policy-run state, and the run list only on the Policies view" do
        proposal
        get review_live_path, headers: turbo

        expect(response).to have_http_status(:ok)
        expect(live_streams).to contain_exactly(%w[replace review-rail-count-attention], %w[replace review-rail-count-kind],
                                                %w[replace review-rail-count-errors], %w[replace review-rail-count-scan],
                                                %w[replace review-live-state])
        expect(live_active).to eq("false")

        allow(ReviewPolicyJob).to receive(:running?).and_return(true)
        get review_live_path(view: "policies"), headers: turbo
        expect(live_active).to eq("true")
        expect(live_streams).to include(%w[update review-policy-runs])
        expect(response.body).to include("No policy run yet.")
      end

      it "never counts a poll as activity, and still expires an idle session" do
        get review_path
        seen = session[:last_seen_at]

        travel 10.minutes do
          get review_live_path, headers: turbo
          expect(response).to have_http_status(:ok)
          expect(session[:last_seen_at]).to eq(seen)
        end

        travel SessionAuthentication::OPERATOR_IDLE_TIMEOUT + 1.minute do
          get review_live_path, headers: turbo
          expect(response).to redirect_to(operator_login_path)
        end
      end
    end

    it "shows a relation_retype row with its card and the membership move it previews (R1a)" do
      project = MemoryEntity.create!(name: "Alpha Project", entity_type: "Project")
      variant = MemoryRelation.create!(from_entity: widget, to_entity: project, relation_type: "synth_placeholder")
      variant.update_column(:relation_type, "child_of")
      RelationTypeSweep.call
      row = MaintenanceReportRow.find_by!(kind: "relation_retype")

      get review_row_path(row.row_uuid)

      expect(response).to have_http_status(:ok)
      card = Nokogiri::HTML5.fragment(response.body)
      expect(card.at_css("[data-testid='relation-retype-summary']").text)
        .to eq("Relation ##{variant.id}: 'SynthWidget' child_of 'Alpha Project' should be part_of.")
      expect(response.body).to include("SynthWidget child_of → part_of Alpha Project",
                                       "Replaces &#39;SynthWidget&#39; child_of &#39;Alpha Project&#39; (##{variant.id})")

      post review_row_apply_path(row.row_uuid), headers: turbo
      expect(response).to have_http_status(:ok)
      expect(widget.reload.project_id).to eq(project.id)
    end

    it "previews a suggestion-only orphan row under its top live suggestion, with Apply on the confirm card (1.86.2)" do
      orphan = MemoryEntity.create!(name: "synth-orphan-task", entity_type: "Task")
      gone = MemoryEntity.create!(name: "synth-gone-project", entity_type: "Project")
      alpha = MemoryEntity.create!(name: "synth-alpha-project", entity_type: "Project")
      row = seed({ kind: "orphan_parent", entity_id: orphan.id, entity_name: orphan.name, entity_type: "Task",
                   suggested_parents: [ { project_id: gone.id, project_name: gone.name, score: 0.9 },
                                        { project_id: alpha.id, project_name: alpha.name, score: 0.7 } ] }).sole
      gone.destroy!

      get review_row_path(row.row_uuid)
      expect(response.body).to include("Moves &#39;synth-orphan-task&#39; (1 entity) under &#39;synth-alpha-project&#39;")
      suggestions = Nokogiri::HTML5.fragment(response.body).css("[data-testid='orphan-suggestion']").map { |li| li.text.squish }
      expect(suggestions).to eq([ "synth-gone-project (score 0.9) (gone)", "synth-alpha-project (score 0.7) (default)" ])
      expect(response.body).to include(%(value="#{alpha.id}"))

      get review_row_preview_path(row.row_uuid)
      expect(response.body).to include('data-testid="preview-confirm"')
      # Apply posts the parent the card previewed, so it can't move under another suggestion meanwhile.
      confirm = Nokogiri::HTML5.fragment(response.body).at_css("form:has([data-testid='preview-confirm'])")
      expect(confirm.at_css("input[name='parent_id']")["value"]).to eq(alpha.id.to_s)

      alpha.destroy!
      post review_row_apply_path(row.row_uuid), params: { parent_id: confirm.at_css("input[name='parent_id']")["value"] }, headers: turbo
      expect(response).to have_http_status(:unprocessable_content)
      expect(MemoryRelation.where(from_entity_id: orphan.id, relation_type: "part_of")).not_to exist
    end

    it "keeps one side of a contradiction" do
      kept = MemoryObservation.create!(memory_entity: widget, content: "SynthWidget is fast.")
      other = MemoryObservation.create!(memory_entity: beta, content: "SynthWidget is not fast.")
      row = seed({ kind: "contradiction", observation_id_1: kept.id, observation_id_2: other.id, confidence: 0.9 }).sole

      get review_row_path(row.row_uuid)
      expect(response.body).to include('data-testid="keep-this-1"', "Both are right")
      post review_row_apply_path(row.row_uuid), params: { keep_observation_id: kept.id }, headers: turbo

      expect(response).to have_http_status(:ok)
      expect(other.reload.status).to eq("obsolete")
    end

    it "offers Move and Keep for a relation_retype row whose child already has a parent, through the confirm card" do
      project = MemoryEntity.create!(name: "Alpha Service", entity_type: "Project")
      gadget = MemoryEntity.create!(name: "SynthGadget", entity_type: "Component")
      [ widget, gadget ].each do |entity|
        MemoryRelation.create!(from_entity: entity, to_entity: project, relation_type: "part_of")
        ProjectMembership.sync!(entity)
      end
      variant = MemoryRelation.create!(from_entity: widget, to_entity: gadget, relation_type: "synth_placeholder")
      variant.update_column(:relation_type, "Is Part Of")
      RelationTypeSweep.call
      row = MaintenanceReportRow.find_by!(kind: "relation_retype")

      get review_row_path(row.row_uuid)
      card = Nokogiri::HTML5.fragment(response.body)
      expect(card.at_css("[data-testid='relation-retype-has-parent']").text).to include("SynthWidget is already part_of Alpha Service")
      expect(card.at_css("[data-testid='relation-retype-move']").text).to eq("Move under SynthGadget…")
      expect(card.at_css("[data-testid='relation-retype-keep']").text).to eq("Keep Alpha Service…")
      expect(response.body).not_to include("Apply…")

      get review_row_preview_path(row.row_uuid, parent_choice: "move")
      expect(response.body).to include("Moves &#39;SynthWidget&#39; from &#39;Alpha Service&#39; under &#39;SynthGadget&#39;",
                                       "Stays in project &#39;Alpha Service&#39;")
      confirm = Nokogiri::HTML5.fragment(response.body).at_css("form:has([data-testid='preview-confirm'])")
      expect(confirm.at_css("input[name='parent_choice']")["value"]).to eq("move")

      post review_row_apply_path(row.row_uuid), params: { parent_choice: "move" }, headers: turbo
      expect(response).to have_http_status(:ok)
      expect(MemoryRelation.where(from_entity_id: widget.id, relation_type: "part_of").pluck(:to_entity_id)).to eq([ gadget.id ])
    end

    it "keeps the parent of a relation_retype row from the card's Keep choice" do
      project = MemoryEntity.create!(name: "Alpha Service", entity_type: "Project")
      gadget = MemoryEntity.create!(name: "SynthGadget", entity_type: "Component")
      fs_member!(project, widget)
      variant = MemoryRelation.create!(from_entity: widget, to_entity: gadget, relation_type: "synth_placeholder")
      variant.update_column(:relation_type, "Is Part Of")
      RelationTypeSweep.call
      row = MaintenanceReportRow.find_by!(kind: "relation_retype")

      get review_row_preview_path(row.row_uuid, parent_choice: "keep")
      expect(response.body).to include("Keeps &#39;SynthWidget&#39; part_of &#39;Alpha Service&#39;", "No membership change")
      post review_row_apply_path(row.row_uuid), params: { parent_choice: "keep" }, headers: turbo

      expect(response).to have_http_status(:ok)
      expect(variant.reload.relation_type).to eq("relates_to")
    end

    it "runs group actions, answering 409 when the group changed since the preview" do
      row = proposal
      preview = ReviewGroupActions.preview(group_key: row.group_key, op: "apply")
      post review_group_apply_path, params: { key: row.group_key, token: "stale", row_uuids: [ row.row_uuid ] }, headers: turbo
      expect(response).to have_http_status(:conflict)
      expect(response.body).to include("Review the preview again")

      post review_group_apply_path, params: { key: row.group_key, token: preview[:token], row_uuids: [ row.row_uuid ] }, headers: turbo
      expect(response).to have_http_status(:ok)
      expect(row.reload.status).to eq("approved")
    end

    it "answers 422 for a refused action and for a destructive group apply" do
      row = proposal
      CompactionReviewService.dismiss(row.row_uuid)
      post review_row_snooze_path(row.row_uuid), headers: turbo
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Only active or snoozed suggestions can be snoozed")

      merge = seed({ kind: "entity_merge", entity_a: { entity_id: widget.id }, entity_b: { entity_id: beta.id }, cosine_distance: 0.1 }).sole
      token = ReviewGroupActions.preview(group_key: merge.group_key, op: "apply")[:token]
      post review_group_apply_path, params: { key: merge.group_key, token: token, row_uuids: [ merge.row_uuid ] }, headers: turbo
      expect(response).to have_http_status(:unprocessable_content)
      expect(MemoryEntity.exists?(widget.id)).to be(true)
    end

    it "answers 404 for an unknown row" do
      post review_row_apply_path(SecureRandom.uuid), headers: turbo

      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("That suggestion no longer exists.")
    end

    it "answers 404 in the frame for a GET of a missing row" do
      get review_row_path(SecureRandom.uuid), headers: { "Turbo-Frame" => "review-detail" }

      expect(response).to have_http_status(:not_found)
      expect(response.body).to include('<turbo-frame id="review-detail">', "That suggestion no longer exists.")
    end

    it "answers 422 with the applier's reason when the graph changed under the row" do
      row = proposal
      beta.destroy!

      post review_row_apply_path(row.row_uuid), headers: turbo

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).not_to include("That suggestion no longer exists.")
      expect(row.reload.status).to eq("active")
    end

    it "shows an alert when the suggest-merges import fails" do
      allow_any_instance_of(SuggestMergesTool).to receive(:call).and_raise(StandardError, "synthetic outage")

      post review_import_suggest_merges_path, headers: turbo

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Import failed: synthetic outage")
    end

    it "answers 503 when the membership lock is busy or the database reports a transient lock error" do
      row = proposal
      allow(CompactionReviewService).to receive(:apply).and_raise(ProjectMembership::LockTimeout, "synthetic")
      post review_row_apply_path(row.row_uuid), headers: turbo
      expect(response).to have_http_status(:service_unavailable)

      allow(CompactionReviewService).to receive(:apply).and_raise(ActiveRecord::Deadlocked, "synthetic")
      post review_row_apply_path(row.row_uuid), headers: turbo
      expect(response).to have_http_status(:service_unavailable)
      expect(response.body).to include("Retry shortly.")
    end

    it "redirects an HTML action back with 303" do
      row = proposal

      post review_row_dismiss_path(row.row_uuid), params: { return_to: "/review?view=kind" }

      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to("/review?view=kind")
    end

    it "queues a policy run and imports suggest-merges" do
      expect { post review_run_policies_path, params: { view: "policies" }, headers: turbo }
        .to have_enqueued_job(ReviewPolicyJob).with(trigger: "manual")
      expect(response.body).to include("Review policies queued; the numbers update when the run finishes.")
      rail = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[action='replace'][target='review-rail'] template")
      expect(rail.inner_html).to include('id="review-live-state"', 'data-active="true"', "/review/live?view=policies")
      allow_any_instance_of(SuggestMergesTool).to receive(:call).and_return(suggestions: [
        { entity_a: { entity_id: widget.id, name: widget.name }, entity_b: { entity_id: beta.id, name: beta.name }, cosine_distance: 0.1 }
      ])
      expect { post review_import_suggest_merges_path, headers: turbo }.to change { MaintenanceReportRow.where(kind: "entity_merge").count }.by(1)
    end

    it "lists resolved rows with Undo, or Restore and the reason when the set can't be undone" do
      undoable = proposal
      CompactionReviewService.dismiss(undoable.row_uuid)
      gone = seed({ kind: "delete_entity", entity_id: beta.id }).sole
      CompactionReviewService.apply(gone.row_uuid)
      ChangeSet.find(gone.reload.change_set_id).update!(undo_strategy: "none", not_undoable_reason: "hard_delete") # as before 1.103.0

      get review_path(view: "resolved")

      expect(response.body).to include('data-testid="resolved-undo"', 'data-testid="resolved-not-undoable"', "can&#39;t be undone: deleted for good")
    end

    it "lists scan_review rows under Scan review and filters By kind" do
      scan = CompactionReviewService.seed_report(report_type: "scan_review", source: "test",
                                                 items: [ { id: SecureRandom.uuid, kind: "delete_entity", entity_id: beta.id, reason: "gone" } ]).sole
      compaction = proposal

      card_kinds = -> { Nokogiri::HTML(response.body).css("[data-testid='review-group'] .ui-badge").map(&:text) }
      get review_path(view: "scan")
      expect(card_kinds.call).to eq([ "Delete entity" ])
      get review_path(view: "kind", kind: "relationship_proposal")
      expect(card_kinds.call).to eq([ "Relationship proposal" ])
      expect([ scan.reload.status, compaction.reload.status ]).to eq(%w[active active])
    end

    it "sends an HTML action back to /review when return_to isn't a review page" do
      row = proposal

      post review_row_dismiss_path(row.row_uuid), params: { return_to: "dashboard" }

      expect(response).to redirect_to(review_path)
      expect(row.reload.status).to eq("dismissed")
    end

    it "requires the CSRF token" do
      row = proposal
      ActionController::Base.allow_forgery_protection = true

      post review_row_dismiss_path(row.row_uuid), headers: turbo

      expect(response).to have_http_status(:unprocessable_content)
      expect(row.reload.status).to eq("active")
    ensure
      ActionController::Base.allow_forgery_protection = false
    end
  end

  it "answers a guest with 403 on /review and writes nothing" do
    row = proposal
    enable_guest!
    sign_in_guest

    get review_path
    expect(response).to have_http_status(:forbidden)
    expect { post review_row_dismiss_path(row.row_uuid), headers: turbo }.not_to change { row.reload.status }
    expect(response).to have_http_status(:forbidden)
  end

  it "sends a signed-out visitor to the sign-in page" do
    get review_path

    expect(response).to redirect_to(operator_login_path)
  end

  it "sends a signed-out live poll to sign-in without storing it as the way back (1.86.2)" do
    get review_live_path, headers: turbo

    expect(response).to redirect_to(operator_login_path)
    expect(session[:operator_return_to]).to be_nil
  end

  it "answers a guest's live poll with 403 (1.86.2)" do
    enable_guest!
    sign_in_guest

    get review_live_path, headers: turbo

    expect(response).to have_http_status(:forbidden)
  end
end
