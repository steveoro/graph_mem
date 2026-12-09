# frozen_string_literal: true

module System
  # The verbs of the Relation vocabulary page (Dream State R3-2, plan item 3): Confirm, Change…,
  # Ignore, Suspend and Resume (RelationVerbDecision). Operator only, like every System page; no MCP
  # tool confirms a verb, and nothing here writes an edge.
  class RelationVerbsController < BaseController
    self.nav_section = :jobs

    SCOPE = "system.relation_types.verbs"

    # GET /system/jobs/relation_types/verbs/:id/edit: Change… (the types nearest the verb first, or a new type)
    def edit
      @verb = RelationVerb.find(params[:id])
      @types = RelationVerbSuggestion.new.ordered_types(@verb)
      @direction = @verb.direction || @verb.suggested_direction || "from"
    end

    # PATCH /system/jobs/relation_types/verbs/:id (relation_type, direction; or new_type and gloss)
    def update
      verb = RelationVerb.find(params[:id])
      result = RelationVerbDecision.change(verb, relation_type: params[:relation_type].presence, direction: params[:direction].to_s,
                                                 new_type: params[:new_type].presence, gloss: params[:gloss])
      return decided(verb, result) if result.ok

      redirect_to system_edit_relation_verb_path(verb), alert: message(verb, result)
    end

    # POST /system/jobs/relation_types/verbs/:id/confirm (the suggestion)
    def confirm = decided_on { |verb| RelationVerbDecision.confirm(verb) }

    # POST /system/jobs/relation_types/verbs/:id/ignore
    def ignore = decided_on { |verb| RelationVerbDecision.ignore(verb) }

    # POST /system/jobs/relation_types/verbs/:id/suspend
    def suspend = decided_on { |verb| RelationVerbDecision.suspend(verb) }

    # POST /system/jobs/relation_types/verbs/:id/resume
    def resume = decided_on { |verb| RelationVerbDecision.resume(verb) }

    private

    def decided_on
      verb = RelationVerb.find(params[:id])
      decided(verb, yield(verb))
    end

    def decided(verb, result)
      created = verb.reload.relation_type if params[:new_type].present? && result.ok
      back = system_relation_types_path(created: created, anchor: created ? "map-here" : "relation-verbs")
      redirect_to back, (result.ok ? :notice : :alert) => message(verb, result)
    end

    # Names the type the verb now maps to, or the one refused.
    def message(verb, result)
      type = result.ok ? verb.reload.relation_type : params[:new_type].presence || params[:relation_type].presence || verb.suggested_type
      t("#{SCOPE}.decision.#{result.key}", verb: verb.verb, shape: helpers.relation_shape_label(verb.shape), type: type)
    end
  end
end
