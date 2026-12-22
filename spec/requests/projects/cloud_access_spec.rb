# frozen_string_literal: true

require "rails_helper"

# Agent-CLI PR2, step U: the Projects page "Cloud" column, the only place cloud_allowed is set.
# 2026-12-03: an on/off switch, a line saying what goes to the cloud, and "Allow scans from <folder>".
RSpec.describe "Projects › Cloud access", type: :request do
  let!(:project) { MemoryEntity.create!(name: "Gadget Project", entity_type: "Project") }
  let!(:widget) { fs_member!(project, "SynthWidget", "Component") }

  def toggle(entity, allowed, root: nil) = patch projects_cloud_access_path(entity), params: { allowed: allowed, root: root }.compact

  def complete_scan(root, status: "completed")
    OperationProgress.create!(operation_type: "project_scan", operation_id: SecureRandom.uuid, status: status,
                              details: { "project_root" => root, "project_entity_id" => project.id })
  end

  def page = Nokogiri::HTML(response.body)

  def cell = page.at_css("[data-testid='project-cloud-#{project.id}']")

  def line = cell.at_css("[data-testid='project-cloud-line-#{project.id}']").text.squish

  def allow_scans = cell.at_css("[data-testid='project-cloud-allow-scans-#{project.id}']")

  context "as the operator" do
    before { sign_in_operator }

    after { AppSettings.clear_cache }

    it "shows an off switch by default, with what stays local, the confirm, and the note" do
      get projects_path

      switch = cell.at_css("button[role='switch']")
      expect(switch.attributes.transform_values(&:value)).to include("aria-checked" => "false", "aria-label" => "Cloud for Gadget Project")
      expect(switch.text.squish).to eq("Off")
      expect(line).to eq("Nothing from this project goes to a cloud model: its summaries, judge calls, topic labels and scans use Ollama when their chain lists it.")
      expect(cell.at_css("form")["data-turbo-confirm"]).to eq(
        "Turn Cloud on for Gadget Project? Its data, anonymized, may then go to the cloud providers of the Settings › Summaries chains: " \
        "summaries, judge calls and topic labels. Scans stay local: it has no completed scan yet. After one, allow its folder here."
      )
      expect(page.at_css("[data-testid='projects-cloud-note']").text).to include("No chain in Settings › Summaries names a cloud provider")

      AppSettings.llm_chain_scan = "devin,ollama"
      AppSettings.llm_chain_judge = "claude"
      get projects_path
      expect(page.at_css("[data-testid='projects-cloud-note']").text).to include("Chains naming a cloud provider now: scan, judge.")
    end

    it "turns it on and off, each in a project.cloud_access change set with an audit row" do
      expect { toggle(project, "true") }.to change(ChangeSet, :count).by(1).and change { AuditLog.where(auditable: project).count }.by(1)
      expect(response).to redirect_to(projects_path)
      expect(flash[:notice]).to eq("Cloud access is on for Gadget Project. Its scans stay local: it has no completed scan yet. " \
                                   "After one, allow its folder on this page.")
      expect(project.reload.cloud_allowed).to be(true)
      expect(ChangeSet.last).to have_attributes(kind: "project.cloud_access", summary: "allowed cloud access for 'Gadget Project'")
      expect(AuditLog.where(auditable: project).last.changed_fields).to include("cloud_allowed" => { "from" => false, "to" => true })

      toggle(project, "false")
      expect(project.reload.cloud_allowed).to be(false)
      expect(flash[:notice]).to eq("Cloud access is off for Gadget Project.")
    end

    it "records the folder of the project's last completed scan, shows it, and clears it when turned off" do
      complete_scan("/path/to/gadget")
      complete_scan("/path/to/other", status: "failed")

      get projects_path
      form = Nokogiri::HTML(response.body).at_css("[data-testid='project-cloud-#{project.id}'] form")
      expect(form["data-turbo-confirm"]).to end_with("summaries, judge calls and topic labels. Scans too, but only from /path/to/gadget.")
      expect(Rack::Utils.parse_query(URI(form["action"]).query)).to include("allowed" => "true", "root" => "/path/to/gadget")
      toggle(project, "true", root: "/path/to/gadget")
      expect(project.reload.cloud_root).to eq("/path/to/gadget")
      expect(flash[:notice]).to end_with("Cloud scans only from /path/to/gadget.")
      get projects_path
      expect(cell.at_css("button[role='switch']")["aria-checked"]).to eq("true")
      expect(line).to eq("Summaries, judge calls and topic labels: cloud. Scans: cloud, only from /path/to/gadget.")
      expect(allow_scans).to be_nil

      toggle(project, "false")
      expect(project.reload).to have_attributes(cloud_allowed: false, cloud_root: nil)
    end

    it "offers to allow the last scan's folder while on, and records it in its own change set" do
      toggle(project, "true")
      get projects_path
      expect(line).to eq("Summaries, judge calls and topic labels: cloud. Scans: local (Ollama), no scanned folder allowed yet.")
      expect(allow_scans).to be_nil

      complete_scan("/path/to/gadget")
      get projects_path
      expect(allow_scans.text.squish).to eq("Allow scans from /path/to/gadget")
      form = allow_scans.ancestors("form").first
      expect(form["data-turbo-confirm"]).to start_with("Let scans of /path/to/gadget send Gadget Project's data, anonymized")
      expect(Rack::Utils.parse_query(URI(form["action"]).query)).to include("allowed" => "true", "root" => "/path/to/gadget")

      expect { toggle(project, "true", root: "/path/to/gadget") }.to change(ChangeSet, :count).by(1)
      expect(project.reload).to have_attributes(cloud_allowed: true, cloud_root: "/path/to/gadget")
      expect(flash[:notice]).to eq("Cloud scans for Gadget Project now come only from /path/to/gadget.")
      expect(ChangeSet.last.summary).to eq("allowed cloud scans from /path/to/gadget for 'Gadget Project'")

      complete_scan("/path/to/gadget-clone")
      get projects_path
      expect(line).to eq("Summaries, judge calls and topic labels: cloud. Scans: cloud only from /path/to/gadget; the last scan's folder, " \
                         "/path/to/gadget-clone, stays local.")
      expect(allow_scans.text.squish).to eq("Allow scans from /path/to/gadget-clone")
    end

    it "changes nothing when a scan finished after the confirm showed the folder" do
      complete_scan("/path/to/gadget")
      get projects_path
      complete_scan("/path/to/another/gadget")

      expect { toggle(project, "true", root: "/path/to/gadget") }.not_to change(ChangeSet, :count)
      expect(response).to redirect_to(projects_path)
      expect(flash[:alert]).to start_with("Cloud access for Gadget Project was not changed")
      expect(project.reload).to have_attributes(cloud_allowed: false, cloud_root: nil)

      toggle(project, "true")
      expect(project.reload.cloud_allowed).to be(false)
    end

    it "answers 404 for a member or an unknown id, and 422 for another value" do
      toggle(widget, "true")
      expect(response).to have_http_status(:not_found)
      toggle(MemoryEntity.maximum(:id) + 1, "true")
      expect(response).to have_http_status(:not_found)
      toggle(project, "yes")
      expect(response).to have_http_status(:unprocessable_content)
      expect(project.reload.cloud_allowed).to be(false)
    end
  end

  it "refuses a guest (403)" do
    enable_guest!
    sign_in_guest
    toggle(project, "true")

    expect(response).to have_http_status(:forbidden)
    expect(project.reload.cloud_allowed).to be(false)
  end
end
