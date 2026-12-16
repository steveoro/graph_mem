# frozen_string_literal: true

# "Show in graph" links into Explore (1.100.2), wherever the UI names a fact or an entity. An entity's link opens
# Explore centred on it and its neighbours (`/explore?entity_id=`); a fact's also opens the entity's panel at that
# fact (`&observation_id=`, ExploreController, EntityPanel's focus). Links leave any Turbo Frame (`_top`). A gone
# entity or fact renders its text alone, or nothing for an icon link: never an error, never a dead link.
#
# Given ids rather than records, each id costs a query, memoised for the request; a list preloads its ids in
# two queries with #graph_link_preload.
#
#   entity_graph_link(entity)                     # => <a class="system-link" href="/explore?entity_id=7">SynthStep</a>
#   entity_graph_link(7, name: "Open in Explore") # the text given, the entity read by id
#   entity_graph_link(7, icon: true)              # a small graph icon ("Show SynthStep in the graph")
#   fact_graph_link(observation)                  # a small graph icon to /explore?entity_id=7&observation_id=41
#   fact_graph_link(41, entity: 7, text: "#41")   # "#41" linked, or "#41" alone once the fact is gone
#   graph_link_preload(observations: [41, 42], entities: [7, 8])
module GraphLinksHelper
  # @param entity [MemoryEntity, Integer, String, nil] the entity or its id
  # @param name [String, nil] the text; default: the entity's name, "#<id>" when it is gone, "—" without one
  # @param icon [Boolean] a small graph icon instead of the text (nothing when the entity is gone)
  # @param options [Hash] link_to's HTML options; `class` replaces the default ("system-link"), `data` is merged
  # @return [ActiveSupport::SafeBuffer, String] the link, or the text alone when the entity is gone
  def entity_graph_link(entity, name: nil, icon: false, **options)
    id, known = graph_link_entity(entity)
    return "" if icon && !id

    text = name || known || (graph_link_id(entity) ? "##{graph_link_id(entity)}" : "—")
    return text unless id

    graph_link_to((text unless icon), explore_path(entity_id: id), label: (t("ui.graph_link.entity", name: known) if icon),
                                                                   testid: "entity-graph-link", **options)
  end

  # @param observation [MemoryObservation, Integer, String, nil] the fact or its id
  # @param entity [MemoryEntity, Integer, nil] the fact's entity when the caller has it (saves a query)
  # @param text [String, nil] the link's text; default: a small graph icon
  # @param options [Hash] link_to's HTML options; `class` replaces the default ("graph-link"), `data` is merged
  # @return [ActiveSupport::SafeBuffer, String] the link; with the fact or its entity gone, `text` alone ("" without)
  def fact_graph_link(observation, entity: nil, text: nil, **options)
    observation_id = graph_link_id(observation)
    entity ||= graph_link_fact_entity(observation, observation_id)
    id, = graph_link_entity(entity)
    return text.to_s unless observation_id && id

    graph_link_to(text, explore_path(entity_id: id, observation_id: observation_id), label: t("ui.graph_link.fact", id: observation_id),
                                                                                     testid: "fact-graph-link", **options)
  end

  # Reads a list's facts (their entities) and entities in at most two queries, for the links that follow.
  #
  # @param observations [Array<Integer, String>] fact ids
  # @param entities [Array<Integer, String>] entity ids
  # @return [nil]
  def graph_link_preload(observations: [], entities: [])
    facts = Array(observations).filter_map { |id| graph_link_id(id) }.uniq - graph_link_facts.keys
    found = facts.any? ? MemoryObservation.where(id: facts).pluck(:id, :memory_entity_id).to_h : {}
    facts.each { |id| graph_link_facts[id] = found[id] }
    ids = (Array(entities).filter_map { |id| graph_link_id(id) } + found.values).uniq - graph_link_entities.keys
    names = ids.any? ? MemoryEntity.where(id: ids).pluck(:id, :name).to_h : {}
    ids.each { |id| graph_link_entities[id] = names[id] || false }
    nil
  end

  private

  # `text` nil: the icon, named by `label` (aria-label and title); with text, `label` is its title.
  def graph_link_to(text, path, label:, testid:, **options)
    data = { turbo_frame: "_top", testid: testid }.merge(options.delete(:data).to_h)
    html = text ? { class: "system-link", title: label } : { class: "graph-link", title: label, aria: { label: label } }
    link_to text || graph_link_icon, path, html.merge(data: data).merge(options)
  end

  def graph_link_icon = dashboard_icon(:graph, css_class: "graph-link__icon")

  def graph_link_facts = (@graph_link_facts ||= {})
  def graph_link_entities = (@graph_link_entities ||= {})

  # @return [Integer, nil] a positive id from a record, an Integer or a String of digits
  def graph_link_id(value)
    id = value.is_a?(ActiveRecord::Base) ? value.id : value.to_s[/\A\d{1,18}\z/]&.to_i
    id if id&.positive?
  end

  # @return [MemoryEntity, Integer, nil] the fact's entity (the record when it is loaded), read once per id
  def graph_link_fact_entity(observation, observation_id)
    if observation.is_a?(MemoryObservation)
      return observation.association(:memory_entity).loaded? ? observation.memory_entity : observation.memory_entity_id
    end
    return unless observation_id

    graph_link_preload(observations: [ observation_id ])
    graph_link_facts[observation_id]
  end

  # @return [Array(Integer, String), nil] the entity's id and name, nil when it is gone
  def graph_link_entity(entity)
    return (entity.persisted? && !entity.destroyed? ? [ entity.id, entity.name ] : nil) if entity.is_a?(MemoryEntity)

    id = graph_link_id(entity) or return
    graph_link_preload(entities: [ id ])
    name = graph_link_entities[id]
    [ id, name ] if name
  end
end
