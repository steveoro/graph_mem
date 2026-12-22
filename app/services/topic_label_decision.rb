# frozen_string_literal: true

# The operator's answer for a theme of the topic vocabulary (Dream State R4-1b, docs/plans/knowledge-consolidation-
# plan.md item 4, "The Topic vocabulary page"), from System › Background jobs › Topic vocabulary; no MCP tool changes
# the vocabulary. Each action changes `topic_labels` rows only, stamped with `decided_by` and `decided_at`, and is
# reversed by its opposite (a Rename back, Restore): no change set, and no fact, entity or assignment is written, since
# every assignment reads its label through. Aspects are fixed in code (answer 32): every action but an alias refuses one.
#
# - **rename**: a new form under the form rules. The row keeps its id and takes the form's key; its old form stays a
#   name for it (a `variant` row, `source: operator`). A form with the same key changes `label` only. A form whose key
#   is another label's (or a variant's of another label) is refused, naming that label's canonical one for a Merge. A
#   form whose key is one of the label's own variants (a Rename back) swaps the two rows' forms in one transaction;
# - **merge**: the label becomes a variant of another label, an aspect's included (read as its canonical one), never of
#   one of its own variants nor of an ignored label;
# - **add_alias** (answer 49): another name for a theme or an aspect, a `variant` row, `source: operator`. An ignored
#   label with that name becomes the alias; a name in use is refused: a theme's for a Merge of it into this label, an
#   aspect's, or another label's alias. Restore on the alias removes it;
# - **ignore**: never offered, mapped onto or read; its assignments stay, hidden;
# - **restore**: an ignored or merged label is back (`counting`, or `adopted` for a seed or the operator's own label; a
#   built-in alias is `counting`), and the count never folds it again (it is decided).
#
#   TopicLabelDecision.rename(label, "feature flag") # => #<data Result ok=true, key=:renamed, other=nil>
#   TopicLabelDecision.rename(label, "billing")      # => #<data Result ok=false, key=:taken, other=#<TopicLabel "billing">>
class TopicLabelDecision
  # @!attribute ok [Boolean]
  # @!attribute key [Symbol] the outcome (the page's message key)
  # @!attribute other [TopicLabel, nil] the label that has the name: for :taken, the one to merge into instead; for
  #   :alias_in_use, the one to merge into this label
  Result = Data.define(:ok, :key, :other)

  # The statuses each action starts from.
  FROM = { rename: %w[counting adopted], merge: %w[counting adopted], add_alias: %w[counting adopted], ignore: %w[counting adopted variant],
           restore: %w[ignored variant] }.freeze
  # A key no label can have (no letter but the prefix): frees a key for the length of a swap.
  SWAP_KEY = "~swap~%d"

  class << self
    # @param label [TopicLabel]
    # @param raw [String] the new form
    # @return [Result] :renamed, :swapped, or :unchanged, :bad_form, :taken (with `other`), :aspect, :wrong_status
    def rename(label, raw)
      decide(label, :rename) do
        form = raw.to_s.squish
        next refused(:bad_form) unless TopicLabel.clean(form)
        next refused(:unchanged) if form == label.label

        key = TopicLabel.key_for(form)
        other = TopicLabel.find_by(key: key) unless key == label.key
        next rename_to(label, form) unless other

        canonical = canonical(other)
        canonical.id == label.id ? swap(label, other) : refused(:taken, other: canonical)
      end
    end

    # @param label [TopicLabel]
    # @param into [TopicLabel, nil] the label (or one of its variants) it becomes a variant of
    # @return [Result] :merged, or :aspect, :wrong_status, :unknown_target, :own_variant, :ignored_target
    def merge(label, into)
      decide(label, :merge) do
        next refused(:unknown_target) unless into

        target = canonical(into)
        next refused(:own_variant) if target.id == label.id
        next refused(:ignored_target) if target.ignored?

        save(label, :merged, status: "variant", variant_of_id: target.id)
      end
    end

    # @param label [TopicLabel] a theme, or an aspect
    # @param raw [String] the other name
    # @return [Result] :aliased, or :bad_form, :already_alias, :alias_aspect, :alias_in_use, :alias_of_other (the last two
    #   with `other`), :wrong_status
    def add_alias(label, raw)
      decide(label, :add_alias, aspects: true) do
        form = raw.to_s.squish
        next refused(:bad_form) unless TopicLabel.clean(form)

        row = TopicLabel.find_by(key: TopicLabel.key_for(form))
        variant = { status: "variant", variant_of_id: label.id }
        next save(row || TopicLabel.new(label_group: "theme", source: "operator"), :aliased, label: form, **variant) if row.nil? || (row.ignored? && row.theme?)

        reads_as = canonical(row)
        next refused(:already_alias) if reads_as.id == label.id
        next refused(:alias_aspect) if row.aspect?

        row.variant? ? refused(:alias_of_other, other: reads_as) : refused(:alias_in_use, other: row)
      end
    end

    # @param label [TopicLabel]
    # @return [Result] :ignored, or :aspect, :wrong_status
    def ignore(label) = decide(label, :ignore) { save(label, :ignored, status: "ignored", variant_of_id: nil) }

    # @param label [TopicLabel]
    # @return [Result] :restored, or :aspect, :wrong_status
    def restore(label)
      decide(label, :restore) do
        seed = label.seed? && !TopicLabelSeed.alias_key?(label.label)
        status = seed || label.source == "operator" ? "adopted" : "counting"
        save(label, :restored, status: status, variant_of_id: nil)
      end
    end

    # @param label [TopicLabel]
    # @return [TopicLabel] the end of its variant chain
    def canonical(label) = TopicLabelMatch.new(project_id: nil, cloud_capable: false).canonical(label)

    private

    def decide(label, action, aspects: false)
      TopicLabel.transaction do
        label.lock!
        next refused(:aspect) if label.aspect? && !aspects
        next refused(:wrong_status) unless FROM.fetch(action).include?(label.status)

        yield
      end
    end

    # The row takes the new form (and its key); a new key leaves the old form behind as a variant row.
    def rename_to(label, form)
      old = label.label
      same_key = TopicLabel.key_for(form) == label.key
      save(label, :renamed, label: form)
      TopicLabel.create!(label: old, label_group: label.label_group, status: "variant", source: "operator", variant_of: label, **stamp) unless same_key
      Result.new(ok: true, key: :renamed, other: nil)
    end

    # A Rename back onto one of the label's own variants: the two rows swap forms, so both names keep finding it.
    def swap(label, variant)
      old = label.label
      variant.lock!
      variant.update_columns(key: format(SWAP_KEY, variant.id))
      save(label, :swapped, label: variant.label)
      variant.update!(label: old, **stamp)
      Result.new(ok: true, key: :swapped, other: nil)
    end

    def save(label, key, **attributes)
      label.update!(**attributes, **stamp)
      Rails.logger.info("[TopicLabelDecision] #{key} #{label.label} (##{label.id}) by #{Current.actor || 'unknown'}")
      Result.new(ok: true, key: key, other: nil)
    end

    def stamp = { decided_by: Current.actor, decided_at: Time.current }

    def refused(key, other: nil) = Result.new(ok: false, key: key, other: other)
  end
end
