# frozen_string_literal: true

module System
  # The Topic vocabulary page (Dream State R4-1b, docs/plans/done/knowledge-consolidation-plan.md item 4), under
  # Background jobs next to the Relation vocabulary: every label by group and status, with its counts (the last
  # pass's TopicLabelCount), its aliases (the variants that read as it) and, for a variant, its canonical label. Themes
  # take Rename, Merge into, Add alias, Ignore and Restore (TopicLabelDecision); aspects are fixed in code and take an
  # alias only. Operator only, like every System page; no MCP tool changes the vocabulary, and nothing here writes a
  # change set or an assignment.
  class TopicLabelsController < BaseController
    self.nav_section = :jobs

    SCOPE = "system.topic_labels"
    STATUS_ORDER = %w[adopted counting variant ignored].freeze

    helper_method :label_counts

    # GET /system/jobs/topic_labels (merge=<id>&into=<id>: after a refused Rename or alias, the Merge it offers)
    def index
      labels = TopicLabel.order(uses: :desc, label: :asc).to_a
      by_id = labels.index_by(&:id)
      match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
      @aspects = labels.select(&:aspect?).sort_by { |label| TopicLabelSeed::ASPECTS.index(label.label) || TopicLabelSeed::ASPECTS.size }
      @themes = labels.select(&:theme?).group_by(&:status)
      @canonical = labels.select(&:variant?).to_h { |label| [ label.id, match.canonical(label) ] }
      @aliases = @canonical.group_by { |_id, label| label.id }.transform_values { |rows| rows.map { |id, _label| by_id[id].label }.sort }
      @targets = labels.select { |label| %w[adopted counting].include?(label.status) }.map(&:label).sort
      @counted_at = labels.filter_map(&:counted_at).max
      @offer = by_id[params[:merge].to_i] && by_id[params[:into].to_i] && { label: by_id[params[:merge].to_i], into: by_id[params[:into].to_i] }
    end

    # PATCH /system/jobs/topic_labels/:id (label: the new form)
    def rename
      label = TopicLabel.find(params[:id])
      result = TopicLabelDecision.rename(label, params[:label].to_s)
      form = params[:label].to_s.squish.truncate(60)
      offer = result.key == :taken ? { merge: label.id, into: result.other.id, form: form } : {}
      decided(label, result, offer: offer, form: form)
    end

    # POST /system/jobs/topic_labels/:id/merge (into: a label's form or its variant's; into_id from a Merge offer)
    def merge
      label = TopicLabel.find(params[:id])
      into = params[:into_id].present? ? TopicLabel.find_by(id: params[:into_id]) : TopicLabel.find_by(key: TopicLabel.key_for(params[:into].to_s))
      result = TopicLabelDecision.merge(label, into)
      decided(label, result, into: into && TopicLabelDecision.canonical(into).label)
    end

    # POST /system/jobs/topic_labels/:id/add_alias (alias: the other name)
    def add_alias
      label = TopicLabel.find(params[:id])
      result = TopicLabelDecision.add_alias(label, params[:alias].to_s)
      form = params[:alias].to_s.squish.truncate(60)
      offer = result.key == :alias_in_use ? { merge: result.other.id, into: label.id, form: form } : {}
      decided(label, result, offer: offer, form: form)
    end

    # POST /system/jobs/topic_labels/:id/ignore
    def ignore = decided_on { |label| TopicLabelDecision.ignore(label) }

    # POST /system/jobs/topic_labels/:id/restore
    def restore = decided_on { |label| TopicLabelDecision.restore(label) }

    private

    # @param label [TopicLabel]
    # @return [String] "14 uses · 5 holders · 2 projects", each word in the right number
    def label_counts(label)
      parts = %i[uses holders projects].to_h do |column|
        value = label.public_send(column)
        [ column, t("system.topic_labels.index.#{column}", count: value, n: ActiveSupport::NumberHelper.number_to_delimited(value)) ]
      end
      t("system.topic_labels.index.counts", **parts)
    end

    def decided_on
      label = TopicLabel.find(params[:id])
      decided(label, yield(label))
    end

    def decided(label, result, offer: {}, **values)
      message = t("#{SCOPE}.decision.#{result.key}", label: label.reload.label, other: result.other&.label, **values)
      redirect_to system_topic_labels_path(**offer, anchor: offer.any? ? "merge-offer" : "topic-label-#{label.id}"),
                  (result.ok ? :notice : :alert) => message
    end
  end
end
