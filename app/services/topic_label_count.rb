# frozen_string_literal: true

require "set"

# The topic vocabulary's growth (Dream State R4-1b, docs/plans/done/knowledge-consolidation-plan.md item 4): the last
# step of each knowledge consolidation pass, with no LLM call. It recounts every label from the assignments (on
# entities and on active facts) and writes `uses`, `holders`, `projects` (all three with its variants' included) and
# `own_project_ids` (the projects whose `pass` or `agent` rows carry the label itself) with update_columns: no
# audit row, no change set. Then, for themes only:
#
# - **fold:** a counting theme within TopicLabelMatch::LABEL_SHARE_DISTANCE of an adopted one, by the margin
#   rule, becomes its variant (only onto a cloud-safe label when a cloud-allowed project used it);
# - **count together:** two counting themes within the distance count under the more used one (the cloud-safe
#   one, when only some are);
# - **adopt:** a counting theme (or such a group) with ADOPT_USES uses, ADOPT_HOLDERS holders and ADOPT_PROJECTS
#   projects is adopted, the others of its group become its variants, unless the anonymizer's dictionary for its
#   own projects finds a name in it (a Project root's, a member's or a person's).
#
# A label the operator decided (decided_at) is never folded or grouped; only status and variant_of_id change, and a
# variant's mark of the pass's alias question is cleared (TopicLabel#found_by_pass?).
# Embeddings come from TopicLabelMatch's cache (Ollama); without them nothing folds or groups. It ends by caching
# every label's vector, for `search`'s label lookup (GraphSearch::TopicList).
#
#   TopicLabelCount.call # => { "labels" => 61, "adopted" => ["feature flag"], "folded" => ["feature flags"] }
class TopicLabelCount
  ADOPT_USES = 10
  ADOPT_HOLDERS = 3
  ADOPT_PROJECTS = 2
  # The origins whose rows are a project's own words for the cloud rule (the operator's are his own text).
  OWN_WORDS = %w[pass agent].freeze

  # One label's (or one group's) usage: the assignment count and the sets behind the other counts.
  Usage = Struct.new(:uses, :holders, :projects, :own_words) do
    # @param other [Usage]
    # @return [Usage] both together
    def +(other) = Usage.new(uses + other.uses, holders | other.holders, projects | other.projects, own_words | other.own_words)
  end

  # @return [Hash{String => Object}] see the class comment
  def self.call = new.call

  def initialize
    @labels = TopicLabel.all.index_by(&:id)
    @cloud_ids = MemoryEntity.cloud_projects.pluck(:id).to_set
    @dictionaries = {}
  end

  # @return [Hash{String => Object}] `labels` (counted), `adopted` and `folded` (their forms)
  def call
    usage = with_variants(count)
    write_counts!(usage)
    folded = fold!
    adopted = adopt!(usage)
    cache_vectors
    { "labels" => @labels.size, "adopted" => adopted.map(&:label), "folded" => folded.map(&:label) }
  end

  private

  # Every label's vector, cached for `search`'s label lookup, which embeds nothing but its query: #fold! embeds the
  # themes only, and no aspect.
  def cache_vectors
    match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
    match.labels.each { |label| match.vector(label.label) unless label.ignored? }
  end

  def empty_usage = Usage.new(0, Set.new, Set.new, Set.new)

  # @param own [Hash{Integer => Usage}] each label's own rows
  # @return [Hash{Integer => Array(Usage, Usage)}] each label's own usage, and with its variants' (any depth)
  def with_variants(own)
    grouped = @labels.keys.index_with { |id| own.fetch(id) { empty_usage } }
    @labels.each_value do |label|
      target = canonical(label)
      grouped[target.id] += own[label.id] if !target.equal?(label) && own.key?(label.id)
    end
    @labels.keys.index_with { |id| [ own.fetch(id) { empty_usage }, grouped[id] ] }
  end

  # @return [Hash{Integer => Usage}] per label id, from its own rows
  def count
    usage = Hash.new { |hash, id| hash[id] = empty_usage }
    columns = [ :topic_label_id, :source, "memory_entities.id", "memory_entities.project_id", "memory_entities.entity_type" ]
    rows = TopicAssignment.joins(memory_observation: :memory_entity).merge(MemoryObservation.active).pluck(*columns) +
           TopicAssignment.joins(:memory_entity).pluck(*columns)
    rows.each do |label_id, source, entity_id, project_id, type|
      project = project_id || (entity_id if type == NodeOperationsStrategy::PROJECT_ENTITY_TYPE)
      entry = usage[label_id]
      entry.uses += 1
      entry.holders << entity_id
      next unless project

      entry.projects << project
      entry.own_words << project if OWN_WORDS.include?(source)
    end
    usage
  end

  # One UPDATE for the time, and one per label whose counts changed.
  def write_counts!(usage)
    now = Time.current
    TopicLabel.update_all(counted_at: now)
    @labels.each_value do |label|
      own, grouped = usage.fetch(label.id)
      counts = { uses: grouped.uses, holders: grouped.holders.size, projects: grouped.projects.size, own_project_ids: own.own_words.to_a.sort }
      label.update_columns(**counts) unless counts.all? { |column, value| column == :own_project_ids ? label.own_projects == value : label[column] == value }
      label.counted_at = now
    end
  end

  # @return [Array<TopicLabel>] the counting themes folded into a near adopted one
  def fold!
    matches = { true => TopicLabelMatch.new(project_id: nil, cloud_capable: true), false => TopicLabelMatch.new(project_id: nil, cloud_capable: false) }
    counting.filter_map do |label|
      target = matches.fetch(cloud_used?(label)).nearest(label.label)
      next unless target && !target.equal?(label) && target.theme?

      label.update_columns(status: "variant", variant_of_id: target.id, decided_by: nil)
      label
    end
  end

  # @return [Array<TopicLabel>] the themes adopted, each with its group's others made its variants
  def adopt!(usage)
    groups(counting).filter_map do |members|
      leader = leader(members)
      total = members.sum(empty_usage) { |member| usage.fetch(member.id).last }
      next unless bar?(total) && clean?(leader, total.own_words)

      leader.update_columns(status: "adopted")
      (members - [ leader ]).each { |member| member.update_columns(status: "variant", variant_of_id: leader.id, decided_by: nil) }
      leader
    end
  end

  # @return [Array<TopicLabel>] the counting themes no operator decided
  def counting = @labels.values.select { |label| label.theme? && label.status == "counting" && label.decided_at.nil? }

  # @param labels [Array<TopicLabel>]
  # @return [Array<Array<TopicLabel>>] the labels joined by their nearest counting neighbour within the distance
  #   and the margin (one group each when no embedding)
  def groups(labels)
    match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
    vectors = labels.to_h { |label| [ label.id, match.vector(label.label) ] }
    parent = labels.to_h { |label| [ label.id, label.id ] }
    root = ->(id) { parent[id] == id ? id : (parent[id] = root.call(parent[id])) }
    labels.each do |label|
      other = nearest_counting(match, label, labels, vectors)
      parent[root.call(label.id)] = root.call(other.id) if other
    end
    labels.group_by { |label| root.call(label.id) }.values
  end

  def nearest_counting(match, label, labels, vectors)
    vector = vectors[label.id]
    return nil unless vector

    ranked = labels.filter_map { |other| !other.equal?(label) && vectors[other.id] && [ other, match.distance(vector, vectors[other.id]) ] }
                   .sort_by { |other, distance| [ distance, other.key ] }
    best, best_distance = ranked.first
    return nil unless best && best_distance <= TopicLabelMatch::LABEL_SHARE_DISTANCE

    second = ranked.dig(1, 1)
    second.nil? || second - best_distance >= TopicLabelMatch::VARIANT_MARGIN ? best : nil
  end

  # The more used one; the most used cloud-safe one when only some are (a cloud project's label folds only into a
  # cloud-safe one).
  def leader(members)
    safe = members.select { |member| cloud_used?(member) }
    (safe.presence || members).max_by { |member| [ member.uses, member.holders, -member.id ] }
  end

  def bar?(total)
    total.uses >= ADOPT_USES && total.holders.size >= ADOPT_HOLDERS && total.projects.size >= ADOPT_PROJECTS
  end

  # @return [Boolean] no Project root's, member's (of its own projects) or person's name in the label
  def clean?(label, own)
    ids = own.to_a.sort
    dictionary = @dictionaries.fetch(ids) { @dictionaries[ids] = TopicLabelMatch.dictionary(ids) }
    dictionary ? dictionary.matches(label.label).empty? : false
  end

  # @return [Boolean] a cloud-allowed project used it in its own words: it folds only into a cloud-safe label
  def cloud_used?(label) = label.own_projects.any? { |id| @cloud_ids.include?(id) }

  def canonical(label)
    seen = Set[label.id]
    current = label
    while current.variant? && (parent = @labels[current.variant_of_id]) && seen.add?(parent.id)
      current = parent
    end
    current
  end
end
