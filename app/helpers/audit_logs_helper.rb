# frozen_string_literal: true

module AuditLogsHelper
  AUDITABLE_TYPES = %w[MemoryEntity MemoryObservation MemoryRelation AppSettings].freeze
  AUDIT_ACTIONS = %w[create update delete].freeze

  def audit_log_since_days_options
    [
      [ t("operator.audit_logs.since_days_options.days_7"), 7 ],
      [ t("operator.audit_logs.since_days_options.days_30"), 30 ],
      [ t("operator.audit_logs.since_days_options.days_90"), 90 ],
      [ t("operator.audit_logs.since_days_options.all"), "all" ]
    ]
  end

  def audit_log_action_options
    [ [ t("operator.audit_logs.filters.all_actions"), "" ] ] +
      AUDIT_ACTIONS.map { |action| [ t("operator.audit_logs.actions.#{action}"), action ] }
  end

  def audit_log_auditable_type_options
    [ [ t("operator.audit_logs.filters.all_types"), "" ] ] +
      AUDITABLE_TYPES.map { |type| [ type, type ] }
  end

  def audit_log_action_badge(action)
    css = case action.to_s
    when "create" then "ui-badge--completed"
    when "update" then "ui-badge--running"
    when "delete" then "ui-badge--failed"
    else "ui-badge--idle"
    end

    content_tag(:span, t("operator.audit_logs.actions.#{action}", default: action.to_s.humanize),
                class: "ui-badge #{css}")
  end

  # The audited record: an entity links to Explore, a fact (1.100.2) gets its "show in graph" link after its
  # text (GraphLinksHelper); a gone record is its label alone.
  #
  # @param log [AuditLog]
  # @return [ActiveSupport::SafeBuffer, String]
  def audit_log_record_label(log)
    label = "#{log.auditable_type}##{log.auditable_id}"

    if log.auditable_type == "MemoryEntity"
      entity_graph_link(log.auditable_id, name: label)
    elsif log.auditable.present?
      fact = fact_graph_link(log.auditable) if log.auditable.is_a?(MemoryObservation)
      safe_join([ label, tag.br, content_tag(:span, audit_log_auditable_name(log.auditable), class: "system-hint"), (" " if fact), fact ].compact)
    else
      label
    end
  end

  def audit_log_actor_label(actor)
    actor.presence || t("operator.audit_logs.unknown_actor")
  end

  def audit_log_reason_label(reason)
    reason.presence || t("operator.audit_logs.unknown_reason")
  end

  def audit_log_changed_fields_json(log)
    return "{}" if log.changed_fields.blank?

    JSON.pretty_generate(log.changed_fields)
  end

  private

  def audit_log_auditable_name(record)
    case record
    when MemoryEntity then record.name
    when MemoryObservation then record.content.to_s.truncate(80)
    when MemoryRelation then "#{record.relation_type}: #{record.from_entity&.name} → #{record.to_entity&.name}"
    when AppSettings then record.var
    else record.id.to_s
    end
  end
end
