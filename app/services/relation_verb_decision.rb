# frozen_string_literal: true

# The operator's answer for a verb (Dream State R3-2, plan item 3), from the Relation vocabulary page;
# no MCP tool confirms a verb. Nothing here writes an edge.
#
# - **confirm**: a candidate takes a mapping (by default its suggestion) and becomes `confirmed`;
#   never part_of or relates_to, nor a variant of either (answer 31: ownership stays with agents, the
#   scan and the orphan phase);
# - **change**: a new mapping, a code type, a learned one or a new type (RelationVocabulary.create_type);
#   a candidate is confirmed with it, a confirmed or suspended verb keeps its status, and an ignored one
#   is confirmed again with `resumed_at` set now (1.100.2: the edges and removals of its earlier mapping
#   don't count against the new one, as after resume);
# - **ignore**: a candidate, or (1.100.2) a confirmed or suspended verb that isn't a seed verb, is counted,
#   never applied (`ignored`). Its mapping (`relation_type`, `direction`) is cleared: only confirmed and
#   suspended rows carry one, and a learned type is removable from Mappings once no verb maps to it
#   (RelationTypeDecision.remove). Nothing already written changes: the learned type stays, and so do the
#   edges the verb wrote. A seed verb keeps Suspend only;
# - **suspend** / **resume**: a confirmed verb stops, and starts again with `resumed_at` set now.
#
#   RelationVerbDecision.confirm(row) # => #<data Result ok=true, key=:confirmed>
class RelationVerbDecision
  Result = Data.define(:ok, :key)
  # The statuses each action starts from.
  FROM = { confirm: %w[candidate], change: %w[candidate confirmed suspended ignored], ignore: %w[candidate confirmed suspended],
           suspend: %w[confirmed], resume: %w[suspended] }.freeze
  # The statuses #change confirms (the others keep theirs).
  CONFIRMED_BY_CHANGE = %w[candidate ignored].freeze

  class << self
    # @param row [RelationVerb]
    # @param relation_type [String, nil] default: the suggestion
    # @param direction [String, nil] "from" or "to"; default: the suggestion's
    # @return [Result] :confirmed, or :wrong_status, :no_type, :refused_type (part_of, relates_to or a
    #   variant of either, answer 31), :unknown_type, :bad_direction
    def confirm(row, relation_type: nil, direction: nil)
      decide(row, :confirm) do
        mapping(row, relation_type || row.suggested_type, direction || row.suggested_direction, status: "confirmed")
      end
    end

    # @param row [RelationVerb]
    # @param relation_type [String, nil] an existing type, or nil with `new_type`
    # @param direction [String]
    # @param new_type [String, nil] a type to create, with `gloss`
    # @param gloss [String, nil]
    # @return [Result] :confirmed (a candidate or an ignored verb) or :changed, a refusal of #confirm, or one of
    #   RelationVocabulary.create_type
    def change(row, relation_type:, direction:, new_type: nil, gloss: nil)
      decide(row, :change) do
        if new_type.present?
          created = RelationVocabulary.create_type(new_type, gloss: gloss)
          next Result.new(ok: false, key: created.key) unless created.ok

          relation_type = created.type
        end
        mapping(row, relation_type, direction, status: CONFIRMED_BY_CHANGE.include?(row.status) ? "confirmed" : row.status)
      end
    end

    # @param row [RelationVerb]
    # @return [Result] :ignored, :wrong_status, or :seed_verb for a seed verb (it keeps Suspend)
    def ignore(row)
      decide(row, :ignore) do
        next Result.new(ok: false, key: :seed_verb) if row.source == "seed"

        save(row, :ignored, status: "ignored", relation_type: nil, direction: nil)
      end
    end

    # @param row [RelationVerb]
    # @return [Result] :suspended or :wrong_status
    def suspend(row) = decide(row, :suspend) { save(row, :suspended, status: "suspended") }

    # @param row [RelationVerb]
    # @return [Result] :resumed or :wrong_status
    def resume(row) = decide(row, :resume) { save(row, :resumed, status: "confirmed", resumed_at: Time.current) }

    private

    def decide(row, action)
      row.with_lock do
        next Result.new(ok: false, key: :wrong_status) unless FROM.fetch(action).include?(row.status)

        yield
      end
    end

    def mapping(row, relation_type, direction, status:)
      return Result.new(ok: false, key: :no_type) if relation_type.blank?
      return Result.new(ok: false, key: :refused_type) if RelationVocabulary.refused?(relation_type)
      return Result.new(ok: false, key: :unknown_type) unless RelationVocabulary.include?(relation_type)
      return Result.new(ok: false, key: :bad_direction) unless RelationVerb::DIRECTIONS.include?(direction)

      confirming = status == "confirmed" && CONFIRMED_BY_CHANGE.include?(row.status)
      stamp = confirming ? { confirmed_by: Current.actor, confirmed_at: Time.current } : {}
      stamp[:resumed_at] = Time.current if confirming && row.status == "ignored"
      save(row, confirming ? :confirmed : :changed, status: status, relation_type: relation_type, direction: direction, **stamp)
    end

    def save(row, key, **attributes)
      row.update!(attributes)
      Rails.logger.info("[RelationVerbDecision] #{key} #{row.verb} (#{row.shape}) by #{Current.actor || 'unknown'}")
      Result.new(ok: true, key: key)
    end
  end
end
