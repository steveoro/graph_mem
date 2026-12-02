# frozen_string_literal: true

# Labels for change sets on Home › Recent activity and System › Activity (audit actor, 1.65.0).
module ChangeSetsHelper
  # @param kind [String] a ChangeSet kind, e.g. "graph.write"
  # @return [String] its label: `change_sets.kinds.<kind>` when the locale has one, else the kind
  #   in words ("graph.write" → "Graph write")
  def change_set_kind_label(kind)
    t("change_sets.kinds.#{kind}", default: kind.to_s.tr("._", "  ").squish.capitalize)
  end

  # @param set [ChangeSet]
  # @param fallback [String] what to show when the set has no actor
  # @return [String] the actor (what the server knows), never the claim
  def change_set_actor_label(set, fallback)
    set.actor.presence || fallback
  end

  # Write provenance (relation lifecycle plan, answer 12; R2-3): a write's request id, cut to its first
  # characters (the whole id in the title), linked to the audit rows of the change set its writes share.
  # Internal only: never MCP output.
  #
  # @param request_id [String, nil] the HTTP X-Request-Id (or a generated one), or a stdio call's uuid
  # @param change_set_id [Integer, nil]
  # @return [ActiveSupport::SafeBuffer, String] the link, or "—" when there is no request id
  def provenance_request_link(request_id, change_set_id)
    return "—" if request_id.blank?

    short = request_id.length > 8 ? "#{request_id.first(8)}…" : request_id
    return tag.span(short, title: request_id, class: "system-mono") unless change_set_id

    link_to short, system_audit_log_path(change_set_id: change_set_id, since_days: "all"), title: request_id,
                                                                                          class: "system-mono", data: { testid: "provenance-request" }
  end

  # @param claim [String, nil] an actor_claim (self-reported, display only)
  # @return [String, nil] "claimed: …", escaped by the caller's template like any string
  def actor_claim_label(claim)
    t("change_sets.claimed", claim: claim) if claim.present?
  end
end
