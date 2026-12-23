# frozen_string_literal: true

require "digest"

# Maps a theme onto the topic vocabulary with no LLM call, and says which labels a prompt may list, under the
# cloud rule for labels (Dream State R4-1a, docs/plans/done/knowledge-consolidation-plan.md item 4). One per project
# and pass; #reload! re-reads the vocabulary after a batch wrote new labels.
#
# Mapping: 1. a label's key, a variant's included, read as its canonical label (the end of its chain); 2. else
# an embedding within LABEL_SHARE_DISTANCE of an adopted theme's, the next nearest at least VARIANT_MARGIN
# farther; 3. else new. An ignored label (or a chain ending at one) is never a target: the theme is dropped.
#
# The cloud rule, for a cloud-capable project (its prompts may go to the cloud): a theme maps by embedding only
# onto a cloud-safe label (a seed, the operator's, or a learned or agent label a cloud-allowed project used in its
# own words), and a label folds only into a cloud-safe canonical one, else it stays its own. Its prompts list the
# seeds, its own labels and cloud-safe ones, and no label but a seed that holds a term the anonymizer's
# dictionary masks for a project in its `own_project_ids`. A prompt only Ollama answers lists every adopted label.
#
# An agent's write maps under the membership lock, where nothing may be embedded: it gives `vectors:`, its names'
# (TopicLabels::AgentWrite, R4-3b), and the labels' are read from the cache.
#
#   match = TopicLabelMatch.new(project_id: root.id, cloud_capable: true)
#   match.map("factories")          # => #<data Result label=#<TopicLabel key="factory">, form="factories", how=:key>
#   match.map("retry policy").new?  # => true
#   match.learned_themes(48)        # => ["feature flag", …]
class TopicLabelMatch
  LABEL_SHARE_DISTANCE = 0.05
  VARIANT_MARGIN = 0.03
  # The text a label is embedded as (R4-0 kept the default frame).
  FRAME = "%s, a topic of a software project"
  CACHE_TTL = 90.days

  # @!attribute label [TopicLabel, nil] the label the theme lands on; nil for a new theme
  # @!attribute form [String] the theme as given (clean)
  # @!attribute how [Symbol] :key (a label's own key), :variant (read as its canonical), :near (embedding) or :new
  Result = Data.define(:label, :form, :how) do
    # @return [Boolean]
    def new? = how == :new

    # @return [String] the key the theme lands on
    def key = label ? label.key : TopicLabel.key_for(form)
  end

  # The names a label of these projects must not hold, for the cloud rule: every Project root's, the projects'
  # members' and every person's.
  #
  # @param project_ids [Array<Integer>]
  # @return [Llm::Anonymizer::Dictionary, nil] nil when it can't be built: then no label passes
  def self.dictionary(project_ids)
    Llm::Anonymizer::Dictionary.build(Llm::Scope.new(-> { project_ids }))
  rescue Llm::Anonymizer::Refused
    nil
  end

  # @return [Boolean] whether this project's prompts may go to the cloud
  attr_reader :cloud_capable

  # @param project_id [Integer] the project whose answers are mapped and whose prompts are built
  # @param cloud_capable [Boolean] see KnowledgeConsolidation.cloud_capable?
  # @param vectors [Hash{String => Array<Float>}, nil] the only names to map by nearness, with their framed vectors:
  #   then a label with no cached vector is no target and no embedding call is made; nil embeds what isn't cached
  def initialize(project_id:, cloud_capable:, vectors: nil)
    @project_id = project_id
    @cloud_capable = cloud_capable
    @cloud_ids = MemoryEntity.cloud_projects.pluck(:id).to_set
    @vectors = vectors.to_h.dup
    @cached_only = @offline = !vectors.nil?
    reload!
  end

  # @return [self] with the vocabulary read again
  def reload!
    @labels = TopicLabel.all.index_by(&:id)
    @by_key = @labels.values.index_by(&:key)
    @dictionary = nil
    self
  end

  # Where every name a pass, a read tool or an agent's write gives is looked up.
  #
  # @param name [String]
  # @return [TopicLabel, nil] the row the name's key finds, a variant's included, whatever its status (see #read)
  def label_named(name) = @by_key[TopicLabel.key_for(name)]

  # @param id [Integer]
  # @return [TopicLabel, nil] the row with that id, whatever its status
  def label(id) = @labels[id]

  # @return [Array<TopicLabel>] every row of the vocabulary as read at the last reload
  def labels = @labels.values

  # @param theme [String] a clean theme
  # @return [Result, nil] nil when the theme lands on an ignored label (dropped)
  def map(theme)
    found = label_named(theme)
    if found
      target = read(found)
      return target && Result.new(label: target, form: theme, how: target.equal?(found) ? :key : :variant)
    end
    near = nearest(theme)
    Result.new(label: near, form: theme, how: near ? :near : :new)
  end

  # @param label [TopicLabel]
  # @return [TopicLabel, nil] the label as this project reads it: its canonical label (itself when the canonical
  #   one isn't cloud-safe in a cloud-capable project); nil when the canonical label is ignored, safe or not
  def read(label)
    canonical = canonical(label)
    return nil if canonical.ignored?

    @cloud_capable && !canonical.equal?(label) && !cloud_safe?(canonical) ? label : canonical
  end

  # @param label [TopicLabel]
  # @return [TopicLabel] the end of its variant chain (a visited set stops a cycle)
  def canonical(label)
    seen = Set[label.id]
    current = label
    while current.variant? && (parent = @labels[current.variant_of_id]) && seen.add?(parent.id)
      current = parent
    end
    current
  end

  # @param label [TopicLabel]
  # @return [Boolean] a seed, the operator's own text, or a label a cloud-allowed project used in its own words
  def cloud_safe?(label)
    label.seed? || label.source == "operator" || label.own_projects.any? { |id| @cloud_ids.include?(id) }
  end

  # @param label [TopicLabel]
  # @param own [Boolean] one of this project's own labels (it carries them already)
  # @return [Boolean] whether this project's prompts may list it
  def listable?(label, own: false)
    return true if !@cloud_capable || label.seed?
    return false unless own || cloud_safe?(label)

    terms = dictionary
    terms ? terms.matches(label.label).empty? : false
  end

  # @return [Array<String>] the seed themes listed as trusted text: adopted seed rows still in their seed form
  def seed_themes
    TopicLabelSeed::THEMES.select do |form|
      (row = @by_key[TopicLabel.key_for(form)]) && row.seed? && row.status == "adopted" && row.label == form
    end
  end

  # @param limit [Integer]
  # @return [Array<String>] the other adopted themes this project's prompts may list, most used first
  def learned_themes(limit)
    seeds = seed_themes.to_set
    @labels.values.select { |label| label.theme? && label.status == "adopted" && !seeds.include?(label.label) && listable?(label) }
           .sort_by { |label| [ -label.uses, label.label ] }.first(limit).map(&:label)
  end

  # @param entity_ids [Array<Integer>] the project's root and members
  # @param limit [Integer]
  # @return [Array<Array(String, Integer)>] the themes the project's active facts and entities carry, folded
  #   as this project reads them, with their uses, biggest first
  def project_themes(entity_ids, limit)
    facts = TopicAssignment.joins(:memory_observation).merge(MemoryObservation.active)
                           .where(memory_observations: { memory_entity_id: entity_ids }).group(:topic_label_id).count
    counts = TopicAssignment.where(memory_entity_id: entity_ids).group(:topic_label_id).count.merge(facts) { |_id, a, b| a + b }
    folded = Hash.new(0)
    counts.each do |id, uses|
      target = @labels[id] && read(@labels[id])
      folded[target] += uses if target&.theme? && listable?(target, own: true)
    end
    folded.sort_by { |label, uses| [ -uses, label.label ] }.first(limit).map { |label, uses| [ label.label, uses ] }
  end

  # Also the vocabulary's growth fold (TopicLabelCount, R4-1b): a counting theme is never adopted, so it never
  # finds itself.
  #
  # @param theme [String] a clean theme
  # @return [TopicLabel, nil] the adopted theme within the distance and the margin (cloud-safe ones only in a
  #   cloud-capable project); nil without vectors
  def nearest(theme)
    vector = vector(theme)
    return nil unless vector

    targets = @labels.values.select { |label| label.theme? && label.status == "adopted" && (!@cloud_capable || cloud_safe?(label)) }
    @vectors.merge!(cached_vectors(targets.map(&:label) - @vectors.keys)) if @cached_only
    ranked = targets.filter_map { |label| (other = vector(label.label)) && [ label, distance(vector, other) ] }
                    .sort_by { |label, distance| [ distance, label.key ] }
    best, best_distance = ranked.first
    return nil unless best && best_distance <= LABEL_SHARE_DISTANCE

    second = ranked.dig(1, 1)
    second.nil? || second - best_distance >= VARIANT_MARGIN ? best : nil
  end

  # @param left [Array<Float>]
  # @param right [Array<Float>]
  # @return [Float] their cosine distance
  def distance(left, right)
    norm = Math.sqrt(left.sum { |a| a * a }) * Math.sqrt(right.sum { |b| b * b })
    norm.zero? ? 1.0 : 1.0 - (left.zip(right).sum { |a, b| a * b } / norm)
  end

  # @param form [String] a label's form
  # @return [Array<Float>, nil] its framed vector, cached by model and text; nil once the service failed, and for a
  #   form the match has no vector of when it was given `vectors:`
  def vector(form)
    return @vectors[form] if @vectors.key?(form)
    return nil if @offline || !EmbeddingService.vector_enabled?

    text = format(FRAME, form)
    found = Rails.cache.fetch(cache_key(text), expires_in: CACHE_TTL, skip_nil: true) { EmbeddingService.instance.embed(text) }
    @offline = true if found.blank?
    @vectors[form] = found.presence
  end

  # `search`'s label lookup (GraphSearch::TopicList) and an agent's write read these: a form with none is left out.
  #
  # @param forms [Array<String>] labels' forms
  # @return [Hash{String => Array<Float>}] the framed vectors a pass cached, in one read and with no embedding call
  def cached_vectors(forms)
    keys = forms.uniq.index_by { |form| cache_key(format(FRAME, form)) }
    Rails.cache.read_multi(*keys.keys).transform_keys { |key| keys.fetch(key) }
  end

  private

  def cache_key(text) = "topic_labels/vector/#{EmbeddingConfig.resolved_config[:model]}/#{Digest::SHA256.hexdigest(text)}"

  # One dictionary for the union of the listed labels' own projects.
  def dictionary
    @dictionary ||= self.class.dictionary(@labels.values.reject(&:seed?).flat_map(&:own_projects).uniq)
  end
end
