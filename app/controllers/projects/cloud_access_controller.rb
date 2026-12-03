# frozen_string_literal: true

module Projects
  # Turns cloud access on or off for one project (agent-CLI PR2): whether its data, anonymized,
  # may go to a cloud model. Also records, while it is on, the folder of the project's last completed
  # scan as the one cloud scans may come from ("Allow scans from <folder>", 2026-12-03). The only place
  # `cloud_allowed` (and its `cloud_root`, the folder cloud scans must come from) can be set:
  # operator only (BaseController), in a change set of kind
  # `project.cloud_access`, audited by Auditable and undoable like any audited change.
  class CloudAccessController < BaseController
    # PATCH /projects/cloud_access/:id with allowed=true|false; turning it on also sends root, the
    # folder the confirm showed ("" for none)
    # @return [void] redirects to the Projects page (with an alert, and no change, when a scan
    #   finished since the confirm changed the folder); 404 for anything but a Project root, 422
    #   for another `allowed` value
    def update
      project = MemoryEntity.find_by!(id: params[:id], entity_type: NodeOperationsStrategy::PROJECT_ENTITY_TYPE, project_id: nil)
      allowed = { "true" => true, "false" => false }[params[:allowed].to_s]
      return head :unprocessable_content if allowed.nil?

      # Cloud scans must come from the folder of the project's last completed scan (nil: none yet),
      # recorded as its realpath (PR4): Llm::CloudGate refuses a recorded folder with a symlink on it.
      root = allowed ? Llm::Scope.recorded_folder(project.last_scan_root) : nil
      # The folder must be the one the confirm showed: a scan finished since then needs a fresh look.
      return redirect_to(projects_path, alert: t("projects.cloud_access.root_changed", project: project.name)) if allowed && params[:root].to_s != root.to_s

      # 2026-12-03: "Allow scans from <folder>" re-sends allowed=true while Cloud is on, to record the
      # last completed scan's folder; it gets its own summary and notice.
      scans_only = allowed && project.cloud_allowed && root.present?
      state = allowed ? "on" : "off"
      summary = scans_only ? t("projects.cloud_access.summary_scans", project: project.name, root: root) : t("projects.cloud_access.summary_#{state}", project: project.name)
      # touch: false keeps updated_at a content timestamp (validations and callbacks still run), so the
      # toggle doesn't make the project look newer than a graph_mem-sql import's copy of it.
      ChangeSet.record(kind: "project.cloud_access", subject: project, summary: summary) do
        project.assign_attributes(cloud_allowed: allowed, cloud_root: root)
        project.save!(touch: false)
      end
      redirect_to projects_path, notice: notice(project, allowed, root, scans_only)
    end

    private

    def notice(project, allowed, root, scans_only)
      return t("projects.cloud_access.scans_from", project: project.name, root: root) if scans_only

      notice = t("projects.cloud_access.#{allowed ? 'on' : 'off'}", project: project.name)
      notice += " #{root ? t('projects.cloud_access.root', root: root) : t('projects.cloud_access.no_root')}" if allowed
      notice
    end
  end
end
