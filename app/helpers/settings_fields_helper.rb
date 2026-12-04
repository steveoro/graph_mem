# frozen_string_literal: true

# The inputs of a SettingsSchema field (UI-7 S3), used by system/settings/_field. Every input is
# named `settings[<key>]`, has the id `setting_<key>` and the testid `setting-<key>`.
module SettingsFieldsHelper
  # @param field [SettingsSchema::Field]
  # @return [Object] the value to show: the posted one after a refused save, else the stored one
  def settings_field_value(field)
    return @posted_settings[field.key] if @posted_settings&.key?(field.key)

    AppSettings.public_send(field.key)
  end

  # @param field [SettingsSchema::Field]
  # @param value [Object] see {#settings_field_value}
  # @return [ActiveSupport::SafeBuffer] the input for the field's type (or its `input`)
  def settings_field_input(field, value)
    name = "settings[#{field.key}]"
    options = { id: "setting_#{field.key}", class: "ui-input", disabled: field.readonly, data: { testid: "setting-#{field.key}" },
                aria: { describedby: "setting_#{field.key}_help" } }
    return settings_slider(field, value, options) if field.input == :slider

    case field.input || field.type
    when :select
      select_tag name, options_for_select([ [ t("system.settings.blank_option"), "" ] ] + field.choices.map { |choice| [ choice, choice ] }, value), options
    when :textarea then text_area_tag name, value, options.merge(rows: 3)
    when :integer, :float
      number_field_tag name, value, options.merge(min: field.range&.min, max: field.range&.max, step: field.type == :float ? "any" : 1)
    else text_field_tag name, value, options.merge(placeholder: (t("system.settings.blank_uses_env") if field.fallback))
    end
  end

  # The info tooltip of a field (Decision N3 of docs/plans/done/mariadb-vector-search-plan.md): a real
  # button after the label ("i"; it never submits) and the tip, linked by aria-describedby. The tip
  # stays in the DOM with `hidden` toggled by settings_tip_controller.js: shown on hover and keyboard
  # focus, pinned by a click or tap, hidden by Escape, on blur and by a click elsewhere.
  #
  # @param field [SettingsSchema::Field]
  # @return [ActiveSupport::SafeBuffer, nil] nil unless `system.settings.fields.<key>.tooltip` exists
  def settings_field_tip(field)
    text_key = "system.settings.fields.#{field.key}.tooltip"
    return unless I18n.exists?(text_key)

    settings_info_tip(id: "setting_#{field.key}_tip", label: t("system.settings.info_button", label: t(field.label)),
                      testid: field.key) { t(text_key) }
  end

  # The info button and tip markup shared by a field's tooltip and the usage card's breakdown (see
  # {#settings_field_tip}): a real button (never submits) described by the tip, which stays in the DOM
  # with `hidden` toggled by settings_tip_controller.js, so a screen reader reads it either way.
  #
  # @param id [String] the tip's DOM id (the button's aria-describedby)
  # @param label [String] the button's accessible name
  # @param testid [String] suffix of the `setting-tip-button-` and `setting-tip-` test ids
  # @param extra_class [String, nil] a modifier class for the wrapper (`system-info--cell`)
  # @yieldreturn [String, ActiveSupport::SafeBuffer] the tip's content
  # @return [ActiveSupport::SafeBuffer]
  def settings_info_tip(id:, label:, testid:, extra_class: nil, &content)
    tag.span(class: [ "system-info", extra_class ].compact, data: { controller: "settings-tip", action: settings_tip_actions(:wrapper) }) do
      safe_join([
        tag.button("i", type: "button", class: "system-info__button", aria: { label: label, describedby: id, expanded: "false" },
                        data: { settings_tip_target: "button", action: settings_tip_actions(:button), testid: "setting-tip-button-#{testid}" }),
        tag.span(capture(&content), id: id, class: "system-info__tip", role: "tooltip", hidden: true,
                                    data: { settings_tip_target: "tip", testid: "setting-tip-#{testid}" })
      ])
    end
  end

  # @param field [SettingsSchema::Field] a boolean field
  # @param value [Object] see {#settings_field_value}
  # @return [Boolean]
  def settings_field_checked?(field, value)
    @posted_settings&.key?(field.key) ? SettingsSchema.cast(field, value) : value == true
  end

  private

  def settings_tip_actions(part)
    if part == :wrapper
      "mouseenter->settings-tip#show mouseleave->settings-tip#leave keydown.esc@document->settings-tip#hide click@document->settings-tip#outside"
    else
      "click->settings-tip#toggle focus->settings-tip#show blur->settings-tip#hide"
    end
  end

  def settings_slider(field, value, options)
    tag.div(class: "system-slider", data: { controller: "import-threshold" }) do
      safe_join([
        range_field_tag("settings[#{field.key}]", value, options.merge(min: field.range.min, max: field.range.max, step: 0.01,
                                                                        data: options[:data].merge(action: "input->import-threshold#sync",
                                                                                                   import_threshold_target: "slider"))),
        tag.output(format("%.2f", value.to_f), class: "system-slider__value",
                                               data: { import_threshold_target: "output", testid: "import-observation-duplicate-distance-value" })
      ])
    end
  end
end
