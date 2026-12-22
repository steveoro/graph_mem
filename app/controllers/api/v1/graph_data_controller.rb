# frozen_string_literal: true

module Api
  module V1
    # The canvas's read endpoint (Explore, and Search's "Show as graph"); guest-readable. Every
    # branch returns at most MAX_NODES entities and only the relations among them, with a fixed
    # number of queries: the nodes, one grouped count of active observations, the relations.
    # Reads are bounded too: no branch plucks more than MAX_NODES + 1 ids per query. When the cap
    # applies the body also carries "truncated": true and "total": N; a neighbourhood stops reading
    # at the cap, so its total is a lower bound and the body adds "total_is_minimum": true.
    # Ended relations (R2-3) are history: left out, and not walked, unless `include_ended` is set
    # (Explore's "Show ended relations"); an ended edge's data then carries status "ended",
    # ended_at and ended_reason.
    # A `topic` (Dream State R4-1b: a label's id or name, read as its canonical label) marks each node
    # that carries it with `topic_match` ("own", "inherited" from a part_of ancestor, or "facts": one of
    # its active facts carries it), and the body adds `topic`; `topic_mode=filter` keeps only those
    # entities and their part_of ancestors in the view (TopicLabels::Effective).
    class GraphDataController < BaseController
      # "Show as graph" (UI-3) sends one page of search results; UI-4b's Explore reuses it.
      MAX_IDS = EntityIdList::MAX
      IDS_ERROR = "ids must be 1 to #{MAX_IDS} comma-separated entity ids.".freeze
      MAX_NODES = 2_000
      DEPTHS = [ 1, 2 ].freeze
      DEPTH_ERROR = "depth must be 1 or 2."
      PROJECT_ERROR = "project_id must be a project root's id."
      NODE_COLUMNS = %i[id name entity_type aliases memory_observations_count].freeze
      TOPIC_MODES = %w[highlight filter].freeze
      TOPIC_ERROR = "topic must be a label's id or name; an ignored label matches nothing."
      TOPIC_MODE_ERROR = "topic_mode must be highlight or filter."

      # GET /api/v1/graph_data(?ids=1,2,3 | ?project_id= | ?scoped_entity_id= | ?entity_id=[&depth=1|2] | ?root_only=true)
      #   [&include_ended=1][&topic=<label id or name>[&topic_mode=highlight|filter]]
      def index
        return render_error(DEPTH_ERROR) if params.key?(:depth) && depth.nil?
        return render_error(TOPIC_ERROR) if params[:topic].present? && topic.nil?
        return render_error(TOPIC_MODE_ERROR) if params[:topic_mode].present? && !TOPIC_MODES.include?(params[:topic_mode])

        if params.key?(:ids)
          render_ids_graph(params[:ids])
        elsif params[:project_id].present?
          render_project_graph(params[:project_id])
        elsif params[:scoped_entity_id].present?
          render_scoped_subgraph(params[:scoped_entity_id])
        elsif params[:entity_id].present?
          render_subgraph(params[:entity_id])
        elsif params[:root_only] == "true"
          render_root_graph
        else
          render_full_graph
        end
      end

      private

      # @return [Integer, nil] 1 or 2 (1 when absent), nil when invalid
      def depth
        return 1 unless params.key?(:depth)

        value = params[:depth].to_s
        value.to_i if value.match?(/\A\d\z/) && DEPTHS.include?(value.to_i)
      end

      # The given entities and the relations among them only (no hop expansion); unknown ids
      # are skipped. 422 unless ids is 1 to MAX_IDS positive integers, comma-separated.
      def render_ids_graph(raw)
        ids = EntityIdList.parse(raw, max: MAX_IDS)
        return render_error(IDS_ERROR) unless ids

        nodes = load_nodes(ids)
        render_graph_data(nodes, { focus_entity_ids: nodes.map { |node| node.id.to_s } })
      end

      def render_full_graph
        ids = MemoryEntity.order(:id).limit(MAX_NODES + 1).pluck(:id)
        total = MemoryEntity.count if ids.size > MAX_NODES
        render_capped(ids, total: total)
      end

      def render_root_graph
        scope = MemoryEntity.where(entity_type: [ NodeOperationsStrategy::PROJECT_ENTITY_TYPE, nil ])
        ids = scope.order(:id).limit(MAX_NODES + 1).pluck(:id)
        render_capped(ids, total: (scope.count if ids.size > MAX_NODES))
      end

      # A project root and its part_of subtree (ProjectSubtree's walk, bounded by MAX_NODES).
      def render_project_graph(raw)
        id = EntityIdList.id(raw.to_s)
        root = id && MemoryEntity.find_by(id: id, entity_type: NodeOperationsStrategy::PROJECT_ENTITY_TYPE, project_id: nil)
        return render_error(PROJECT_ERROR) unless root

        subtree = ProjectSubtree.resolve(root.id, max_entities: MAX_NODES)
        total = MemoryEntity.where(project_id: root.id).count + 1 if subtree.truncated?
        render_capped(subtree.entity_ids, total: total, truncated: subtree.truncated?, options: { focus_entity_id: root.id.to_s })
      end

      # An entity and its direct part_of children.
      def render_scoped_subgraph(scoped_entity_id)
        root_entity = MemoryEntity.find(scoped_entity_id)
        children = MemoryRelation.where(relation_type: "part_of", to_entity_id: root_entity.id)
        child_ids = children.order(:from_entity_id).limit(MAX_NODES + 1).pluck(:from_entity_id)
        total = children.count + 1 if child_ids.size > MAX_NODES
        render_capped(([ root_entity.id ] + child_ids).uniq, total: total, options: { focus_entity_id: scoped_entity_id }, keep: root_entity.id)
      end

      # An entity and its neighbours, one or two hops out. Each hop reads at most MAX_NODES + 1
      # distinct ids per direction, lowest first, and the walk stops once past the cap, so a hub
      # never loads its whole neighbourhood (and the second hop's IN list stays bounded).
      def render_subgraph(entity_id)
        focus = MemoryEntity.find(entity_id)
        ids = [ focus.id ]
        frontier = ids
        depth.times do
          break if frontier.empty? || ids.size > MAX_NODES

          frontier = (neighbour_ids(frontier, :from_entity_id, :to_entity_id) + neighbour_ids(frontier, :to_entity_id, :from_entity_id)).uniq - ids
          ids += frontier.sort
        end
        render_capped(ids, options: { focus_entity_id: entity_id }, keep: focus.id, total_is_minimum: true)
      end

      def neighbour_ids(frontier, from_column, to_column)
        relation_scope.where(from_column => frontier).distinct.order(to_column).limit(MAX_NODES + 1).pluck(to_column)
      end

      # Keeps `keep` (the focus) and the lowest ids up to MAX_NODES.
      def render_capped(ids, total: nil, truncated: nil, options: {}, keep: nil, total_is_minimum: false)
        truncated = ids.size > MAX_NODES if truncated.nil?
        capped = ids.sort
        capped = (keep ? [ keep ] + (capped - [ keep ]) : capped).first(MAX_NODES) if truncated
        extra = truncated ? { truncated: true, total: total || ids.size } : {}
        extra[:total_is_minimum] = true if truncated && total_is_minimum
        render_graph_data(load_nodes(capped), options, **extra)
      end

      # @return [ActiveRecord::Relation] every relation with include_ended, else the active ones
      def relation_scope
        ActiveModel::Type::Boolean.new.cast(params[:include_ended]) ? MemoryRelation.all : MemoryRelation.active
      end

      def load_nodes(ids)
        MemoryEntity.where(id: ids).select(*NODE_COLUMNS).order(:id).to_a
      end

      # @return [TopicLabel, nil] the `topic` as read (canonical); nil when absent, unknown or ignored
      def topic
        return @topic if defined?(@topic)

        raw = params[:topic].to_s.strip
        row = raw.match?(/\A\d+\z/) ? TopicLabel.find_by(id: raw) : (TopicLabel.find_by(key: TopicLabel.key_for(raw)) if raw.present?)
        @topic = row && topic_labels.read(row)
      end

      def topic_labels = @topic_labels ||= TopicLabels::Effective.new

      # @return [Array(Array<MemoryEntity>, Hash{Integer => Symbol})] the entities left by the topic filter, and how
      #   each carries the topic
      def apply_topic(entities)
        return [ entities, {} ] unless topic

        matches = topic_labels.matches(entities.map(&:id), topic)
        return [ entities, matches ] unless params[:topic_mode] == "filter"

        shown = entities.to_set(&:id)
        kept = matches.keys.flat_map { |id| [ id, *topic_labels.ancestors(id).select { |ancestor| shown.include?(ancestor) } ] }.to_set
        [ entities.select { |entity| kept.include?(entity.id) }, matches ]
      end

      def render_graph_data(entities, options = {}, **extra)
        entities, matches = apply_topic(entities)
        extra[:topic] = { id: topic.id, label: topic.label, group: topic.label_group, mode: params[:topic_mode].presence || "highlight", matched: matches.size } if topic
        ids = entities.map(&:id)
        counts = MemoryObservation.active.where(memory_entity_id: ids).group(:memory_entity_id).count
        names = entities.to_h { |entity| [ entity.id, entity.name ] }
        relations = relation_scope.where(from_entity_id: ids, to_entity_id: ids).order(:id)

        nodes = entities.map { |entity| node_element(entity, counts.fetch(entity.id, 0), options, matches[entity.id]) }
        edges = relations.map { |relation| edge_element(relation, names) }

        render json: { elements: nodes + edges, options: options, **extra }
      end

      def node_element(entity, observation_count, options, topic_match = nil)
        data = {
          id: entity.id.to_s,
          label: entity.name,
          type: entity.entity_type,
          aliases: entity.aliases,
          memory_observations_count: observation_count,
          is_focus: options[:focus_entity_id] == entity.id.to_s
        }
        data[:topic_match] = topic_match.to_s if topic_match
        { group: "nodes", data: data }
      end

      def edge_element(relation, names)
        ended = relation.ended? ? { status: relation.status, ended_at: relation.ended_at&.iso8601, ended_reason: relation.ended_reason } : {}
        {
          group: "edges",
          data: {
            id: "r#{relation.id}",
            relation_id: relation.id,
            source: relation.from_entity_id.to_s,
            target: relation.to_entity_id.to_s,
            label: relation.relation_type,
            weight: relation.weight,
            confidence: relation.confidence,
            properties: relation.properties,
            from_entity_name: names[relation.from_entity_id],
            to_entity_name: names[relation.to_entity_id],
            **ended
          }
        }
      end
    end
  end
end
