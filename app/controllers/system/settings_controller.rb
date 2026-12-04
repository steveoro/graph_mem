# frozen_string_literal: true

module System
  # System › Settings (UI-7 S3): one tab per SettingsSchema group of the Settings page, every
  # field rendered from the schema. `update` saves only the posted group (SettingsGroupUpdate);
  # an invalid value answers 422 with the tab re-rendered and nothing saved.
  class SettingsController < BaseController
    include SettingsGroupUpdate

    self.nav_section = :settings

    # The Host bridge block's DOM id (_bridge_probe.html.haml), which bridge_probe's Turbo Stream replaces.
    BRIDGE_PROBE_ID = "settings-bridge-probe"

    # GET /system/settings?tab=<group>
    def show
      AppSettings.clear_cache
      @group = settings_group
      redirect_to page_path(@group) unless @group.page == :settings
    end

    # PATCH /system/settings (tab=<group>, settings[<key>]=…)
    def update
      @group = settings_group
      return redirect_to(page_path(@group)) if save_settings_group(@group)

      if @group.page == :settings
        render :show, status: :unprocessable_content
      else
        flash[:alert] = flash.now[:alert]
        redirect_to page_path(@group)
      end
    end

    # DELETE /system/settings/legacy_scan_roots: drop the ignored pre-1.54 value.
    def clear_legacy_scan_roots
      AppSettings.where(var: "project_scan_roots").delete_all
      AppSettings.clear_cache
      flash[:notice] = t("system.settings.project_scans.legacy_cleared")
      redirect_to system_settings_path(tab: "project_scans")
    end

    # POST /system/settings/bridge_probe: asks the host bridge for its health once (agent-CLI PR4)
    # and shows the answer. Operator only (BaseController); no state kept. Turbo (the Check now button)
    # gets a stream replacing the Host bridge block in place, because it refuses a 200 page in answer to
    # a form ("Form responses must redirect to another location"); a plain form post gets Settings › Summaries.
    # HTML is listed first because a bare `Accept: */*` (curl, a script) gets the first format; Turbo's
    # Accept names the stream first, so it still gets the stream.
    def bridge_probe
      AppSettings.clear_cache
      @group = SettingsSchema.group(:summaries)
      @bridge_probe = Llm::BridgeProbe.call(chains: true)
      respond_to do |format|
        format.html { render :show }
        format.turbo_stream { render turbo_stream: turbo_stream.replace(BRIDGE_PROBE_ID, partial: "system/settings/bridge_probe") }
      end
    end

    private

    # @return [SettingsSchema::Group] the group named by `tab`, or the first Settings tab
    def settings_group
      tab = params[:tab].to_s
      SettingsSchema.groups.find { |group| group.key.to_s == tab } || SettingsSchema.groups(page: :settings).first
    end

    # @return [String] the page showing `group`, on its tab
    def page_path(group)
      case group.page
      when :settings then system_settings_path(tab: group.key)
      when :backups then system_backups_path
      when :access then system_access_path
      else system_settings_path
      end
    end
  end
end
