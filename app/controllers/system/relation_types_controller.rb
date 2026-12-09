# frozen_string_literal: true

module System
  # Relation types (R1a), under Background jobs: the sweep's dry run and start ("Canonicalize
  # relation types", RelationTypeSweep / RelationTypeSweepJob), its run reports, and the page where
  # the operator maps, accepts or removes `relation_type_mappings` rows (RelationTypeDecision). Since
  # R3-2 that page is the Relation vocabulary, with the verbs above the types
  # (System::RelationVerbsController). Operator only, like every System page; nothing here retypes a
  # relation by itself: the sweep does.
  class RelationTypesController < BaseController
    self.nav_section = :jobs

    SCOPE = "system.relation_types"
    CHANGES_PER_PAGE = 100
    MAX_QUERY_LENGTH = 100

    # The most unmapped types listed with Map here after a new type is created, and how near their spelling must be.
    NEAR_TYPES = 10
    NEAR_SIMILARITY = 0.7

    # GET /system/jobs/relation_types: the Relation vocabulary (R3-2): the verbs, the unmapped types
    # (filtered by `q`) and the mapping rows. After a new type (`created`), the unmapped types nearest
    # it, with Map here. It writes nothing: the seed comes with the next dream-state run's counting.
    def index
      load_verbs
      @created = params[:created].presence if RelationVocabulary.learned.key?(params[:created].to_s)
      @near = near_unmapped(@created) if @created
      @query = params[:q].to_s.strip.first(MAX_QUERY_LENGTH)
      @rows = UnmappedRelationTypes.call(query: @query)
      @mappings = RelationTypeMapping.order(:variant)
      @mappings = @mappings.where("variant LIKE :q OR canonical_type LIKE :q", q: "%#{RelationTypeMapping.sanitize_sql_like(@query)}%") if @query.present?
      @canonical_types = RelationVocabulary.types.sort
    end

    # GET /system/jobs/relation_types/sweep: the dry run's counts (synchronous: one read of every
    # relation in batches, a few queries per relation that would change) and the confirm button.
    def preview
      @busy = busy_reason
      @summary = RelationTypeSweep.call(dry_run: true)
    end

    # POST /system/jobs/relation_types/sweep: queues the sweep as the operator.
    def sweep
      busy = busy_reason
      return redirect_to(system_relation_types_sweep_path, alert: t("#{SCOPE}.sweep.#{busy}")) if busy

      RelationTypeSweepJob.perform_later(actor: Current.actor)
      redirect_to system_jobs_path, notice: t("#{SCOPE}.sweep.queued")
    end

    # GET /system/jobs/relation_types/reports/:id: one sweep report, its changes paginated.
    def report
      @report = MaintenanceReport.by_type(RelationTypeSweep::REPORT_TYPE).find(params[:id])
      @changes = Kaminari.paginate_array(@report.data["changes"].to_a).page(params[:page]).per(CHANGES_PER_PAGE)
      ids = @changes.flat_map { |change| change.values_at("from_entity_id", "to_entity_id") }.compact
      @names = MemoryEntity.where(id: ids).pluck(:id, :name).to_h
    end

    # POST /system/jobs/relation_types/map (type, canonical_type; `created` keeps the Map here list open)
    def map
      decided(RelationTypeDecision.map(params[:type].to_s, params[:canonical_type].to_s))
    end

    # POST /system/jobs/relation_types/accept (type)
    def accept
      decided(RelationTypeDecision.accept(params[:type].to_s))
    end

    # DELETE /system/jobs/relation_types/mappings/:id
    def destroy_mapping
      decided(RelationTypeDecision.remove(params[:id]))
    end

    private

    def load_verbs
      @seeded = RelationVerb.exists?(source: "seed")
      @verbs = RelationVerb.order(uses: :desc, holders: :desc, verb: :asc).group_by(&:status)
      @verb_totals = RelationVerb.group(:verb).sum(:uses)
      ids = @verbs.fetch("candidate", []).flat_map { |verb| Array(verb.example_observation_ids) }
      @examples = MemoryObservation.where(id: ids).includes(:memory_entity).index_by(&:id)
      @last_count = RelationDiscoveryRun.latest
      @glosses = RelationVocabulary.learned
      @links_set = RelationLinkDigest.latest
      @links = RelationLinkDigest.links(@links_set)
    end

    def near_unmapped(type)
      UnmappedRelationTypes.call.map { |row| [ row, DidYouMean::JaroWinkler.distance(type, row.type) ] }
                           .select { |_, similarity| similarity >= NEAR_SIMILARITY }.max_by(NEAR_TYPES, &:last).map(&:first)
    end

    # @return [String, nil] why a sweep can't start now ("running", "compaction"), nil when it can
    def busy_reason
      return "running" if RelationTypeSweepJob.running?

      "compaction" if CompactionRun.dream_state_active?
    end

    def decided(result)
      back = system_relation_types_path(q: params[:q].presence, created: params[:created].presence)
      message = t("#{SCOPE}.decision.#{result.key}", type: result.type, canonical: result.canonical_type,
                                                     count: result.relations)
      return redirect_to(back, alert: message) unless result.ok

      flash[:link] = { "href" => system_relation_types_sweep_path, "label" => t("#{SCOPE}.sweep.button") } unless result.key.start_with?("removed")
      redirect_to back, notice: message
    end
  end
end
