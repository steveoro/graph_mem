# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3b (plan item 5, "Labels on write"): what each of an agent's `topics` becomes, through GraphWriteService.
RSpec.describe TopicLabels::AgentWrite do
  let(:app) { fs_project!("SynthApp") }
  let(:hub) { fs_member!(app, "SynthApp Conventions", "BestPractice") }
  let(:names_reason) { "names an entity, a project or a person" }

  before { kc_enable! }

  def operation(topics, entity: hub, text: "Synthetic rule #{SecureRandom.hex(4)}.")
    { type: "create_observation", entity_id: entity.id, text_content: text, topics: topics }
  end

  def write(*operations, **options) = GraphWriteService.call(operations: operations, **options)

  # @return [Hash] the one fact's result
  def label(topics, entity: hub) = write(operation(topics, entity: entity))[:results].sole[:result]

  def own(label, group) = { label: label, group: group, from: "own" }

  def theme!(label, status: "adopted", source: "learned", owners: [ app ], variant_of: nil)
    TopicLabel.create!(label: label, label_group: "theme", status: status, source: source, own_project_ids: owners.map(&:id), variant_of: variant_of)
  end

  it "assigns a label by its name, a plural or a variant's name, in either group, with the agent's origin" do
    TopicLabelSeed.ensure!
    flag = theme!("feature flag")
    theme!("feature toggle", status: "variant", variant_of: flag)

    expect { @result = label([ "Releases", "FACTORIES", "feature toggle" ]) }.not_to change(TopicLabel, :count)

    expect(@result).to include(topics: [ own("release", "aspect"), own("factory", "theme"), own("feature flag", "theme") ],
                               topics_mapped: [ { given: "feature toggle", used: "feature flag", by: "variant" } ])
    expect(@result).not_to have_key(:topics_dropped)
    expect(TopicAssignment.where(memory_observation_id: @result[:observation_id]).pluck(:topic_label_id, :source))
      .to contain_exactly([ TopicLabel.find_by!(key: "release").id, "agent" ], [ TopicLabel.find_by!(key: "factory").id, "agent" ], [ flag.id, "agent" ])
  end

  it "finds a renamed label by its new and its old name, and makes no row" do
    TopicLabelSeed.ensure!
    flag = theme!("feature toggle")
    TopicLabelDecision.rename(flag, "Feature flag")

    expect { @results = [ label([ "feature flags" ]), label([ "feature toggle", "FEATURE flag" ]) ] }.not_to change(TopicLabel, :count)
    expect(@results.pluck(:topics)).to all(eq([ own("Feature flag", "theme") ]))
    expect(@results.pluck(:topics_mapped)).to eq([ nil, [ { given: "feature toggle", used: "Feature flag", by: "variant" } ] ])
  end

  it "makes any other name a counting theme of the agent's project, and a project's own words count at once" do
    hub
    kit = fs_project!("SynthKit")
    first = label([ "Retry   Policy" ])
    expect(first[:topics]).to eq([ own("retry policy", "theme") ])
    row = TopicLabel.find_by!(key: "retry policy")
    expect(row).to have_attributes(label: "retry policy", label_group: "theme", status: "counting", source: "agent", own_project_ids: [ app.id ])

    label([ "retry policies" ], entity: fs_member!(kit, "SynthKitStore"))
    expect(row.reload.own_project_ids).to eq([ app.id, kit.id ])
  end

  it "writes the seed first, so an aspect is one on a server whose pass never ran" do
    expect(TopicLabel.count).to eq(0)
    expect(label([ "release" ])[:topics]).to eq([ own("release", "aspect") ])
    expect(TopicLabel.where(status: "adopted").count).to eq(TopicLabelSeed::SEEDS.size)
  end

  it "stores a built-in alias as its label, an aspect's within the aspect cap" do
    result = label([ "docs", "tests", "unit test", "ui", "docker" ])
    expect(result).to include(topics: [ own("documentation", "aspect"), own("testing", "aspect"), own("container", "theme") ],
                              topics_dropped: [ { topic: "ui", reason: "over the cap" } ])
    expect(result[:topics_mapped]).to eq([ [ "docs", "documentation" ], [ "tests", "testing" ], [ "unit test", "testing" ], [ "docker", "container" ] ]
      .map { |given, used| { given: given, used: used, by: "variant" } })
    expect(TopicAssignment.where(memory_observation_id: result[:observation_id]).includes(:topic_label).map { |row| row.topic_label.key })
      .to contain_exactly("documentation", "testing", "container")
  end

  it "drops an ignored label and a name the form rules refuse" do
    theme!("synth noise", status: "ignored")
    result = label([ "synth noise", "a | b", "123", "x" * 41, "" ])

    expect(result[:topics]).to eq([])
    form = "not a label: 1-40 characters, a letter, no separators"
    expect(result[:topics_dropped]).to eq([ { topic: "synth noise", reason: "ignored on this server" }, { topic: "a | b", reason: form },
                                            { topic: "123", reason: form }, { topic: "x" * 41, reason: form }, { topic: "", reason: form } ])
    expect(TopicAssignment.count).to eq(0)
  end

  it "drops a new theme that names an entity of the project, a Project or a person, and keeps a seed and a known label" do
    fs_member!(app, "SynthBilling", aliases: "ledger desk")
    fs_member!(app, "Factory")
    fs_member!(app, "Payout")
    fs_project!("SynthKit")
    MemoryEntity.create!(name: "Synthia Example", entity_type: "Person")
    theme!("payout")

    dropped = label([ "synth billing", "ledger desks", "SynthKit upgrade", "synthia example" ])
    expect(dropped).to include(topics: [], topics_dropped: [ "synth billing", "ledger desks", "SynthKit upgrade", "synthia example" ]
      .map { |topic| { topic: topic, reason: names_reason } })
    expect(label([ "factory", "payouts" ])).to include(topics: [ own("factory", "theme"), own("payout", "theme") ]).and(exclude(:topics_dropped))
  end

  it "keeps a known label on a global entity's fact, and drops a new theme there" do
    prefs = MemoryEntity.create!(name: "User Preferences", entity_type: "Preference")
    expect(label([ "changelog", "retry policy" ], entity: prefs))
      .to include(topics: [ own("changelog", "theme") ], topics_dropped: [ { topic: "retry policy", reason: "a new theme needs a project" } ])
  end

  it "reads the project the entity has at the end of the call" do
    result = write({ type: "create_relation", from_entity_id: "SynthNotes", to_entity_id: app.id, relation_type: "part_of" },
                   { type: "create_entity", name: "SynthNotes", entity_type: "Component" },
                   { type: "create_observation", entity_id: "SynthNotes", text_content: "Notes sync hourly.", topics: [ "retry policy" ] })
    expect(result[:results].last[:result][:topics]).to eq([ own("retry policy", "theme") ])
    expect(TopicLabel.find_by!(key: "retry policy").own_project_ids).to eq([ app.id ])
  end

  it "holds the pass's caps in the order given: 2 aspects and 3 themes a fact, 2 new themes a call" do
    result = label([ "testing", "release", "ci", "factory", "mock", "fixture", "cache", "retry policy", "Testing" ])
    expect(result[:topics].pluck(:label)).to eq([ "testing", "release", "factory", "mock", "fixture" ])
    expect(result[:topics_dropped]).to eq([ "ci", "cache", "retry policy" ].map { |topic| { topic: topic, reason: "over the cap" } })

    results = write(operation([ "retry policy", "rate limit" ]), operation([ "rate limits", "audit trail", "backup" ]))[:results].map { |entry| entry[:result] }
    expect(results.map { |entry| entry[:topics].pluck(:label) }).to eq([ [ "retry policy", "rate limit" ], [ "rate limit", "backup" ] ])
    expect(results.pluck(:topics_dropped)).to eq([ nil, [ { topic: "audit trail", reason: "over the cap" } ] ])
    expect(TopicLabel.where(source: "agent").pluck(:key)).to contain_exactly("retry policy", "rate limit")
  end

  it "finds the row a pass wrote for the same key meanwhile" do
    allow(TopicLabel).to receive(:write_or_find!).and_wrap_original do |original, form, **attributes|
      theme!(form, status: "counting") if form == "retry policy"
      original.call(form, **attributes)
    end
    expect(label([ "retry policy" ])[:topics]).to eq([ own("retry policy", "theme") ])
    expect(TopicLabel.find_by!(key: "retry policy").source).to eq("learned")
  end

  it "drops every topic while the flag is off, writes the fact, and nothing else" do
    AppSettings.knowledge_consolidation_enabled = false
    result = label([ "release", "retry policy" ])

    expect(result).to include(topics: [], topics_dropped: [ "release", "retry policy" ].map { |topic| { topic: topic, reason: "labels are off on this server" } })
    expect(MemoryObservation.exists?(result[:observation_id])).to be(true)
    expect([ TopicLabel.count, TopicAssignment.count ]).to eq([ 0, 0 ])
  end

  it "refuses topics that aren't a list of strings, and writes nothing of the call" do
    hub
    [ "release", [ 7 ], { "release" => true }, [ nil ] ].each do |topics|
      expect { write({ type: "create_entity", name: "SynthOther", entity_type: "Component" }, operation(topics)) }
        .to raise_error(GraphMem::InvalidArgumentsError, "create_observation[1]: topics must be a list of strings.")
    end
    expect(MemoryObservation.count).to eq(0)
    expect(label([])).to exclude(:topics)
    expect(label(nil)).to exclude(:topics)
  end

  it "reads the vocabulary twice a call, whatever the number of facts and topics" do
    TopicLabelSeed.ensure!
    hub
    count = lambda do |operations|
      reads = 0
      listener = ->(*, payload) { reads += 1 if payload[:sql].match?(/\ASELECT `topic_labels`\.\* FROM `topic_labels`\z/) }
      ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { write(*operations) }
      reads
    end
    expect(count.call([ operation([ "release" ]) ])).to eq(2)
    expect(count.call(Array.new(5) { operation([ "release", "factory", "ci" ]) })).to eq(2)
  end

  describe "the write" do
    it "saves the facts and says what to do about the dropped topics, only when there are any" do
      expect(write(operation([ "release" ]))).not_to have_key(:next_move)

      result = write({ type: "create_observation", entity_id: hub.id, text_content: "The synth hub sleeps at night." }, operation([ "SynthApp" ]), operation(nil))
      expect(result[:summary]).to include(operations: 3, observations_created: 3)
      expect(result[:results].map { |entry| entry[:result].slice(:topics, :topics_mapped, :topics_dropped) })
        .to eq([ {}, { topics: [], topics_dropped: [ { topic: "SynthApp", reason: names_reason } ] }, {} ])
      expect(result[:next_move]).to eq("Some `topics` were dropped (see `topics_dropped`); the facts are saved. Use a label `get_context` lists or " \
                                       "`search` with `list_topics: true` finds, or a general theme of 1-3 words.")
    end

    it "joins that hint to the one about skipped duplicates, which get no label" do
      stored = fs_observe!(hub, "The synth hub sleeps at night.")
      result = write(operation([ "release" ], text: stored.content), operation([ "SynthApp" ]), on_duplicate: "skip")
      expect(result[:next_move]).to start_with("Skipped 1 duplicate(s)").and include(" Some `topics` were dropped ")
      expect(TopicAssignment.count).to eq(0)
    end

    it "labels one operation written on its own as it does in a batch" do
      result = GraphWriteService.execute_one("create_observation", operation([ "release", "SynthApp" ]).except(:type))
      expect(result).to include(topics: [ own("release", "aspect") ], topics_dropped: [ { topic: "SynthApp", reason: names_reason } ])
      expect(result[:next_move]).to start_with("Some `topics` were dropped")
    end

    it "gives every fact of an operation with several contents, and of the observations array, its labels" do
      GraphWriteTool.new.call_with_schema_validation!(
        operations: [ { type: "create_observation", entity_id: hub.id, contents: [ "Synthetic rule one.", "Synthetic rule two." ], topics: [ "release" ] } ],
        observations: [ { entity_id: hub.id, text_content: "Synthetic rule three.", topics: [ "release" ] } ]
      )
      expect(hub.memory_observations.map { |fact| kc_labels(fact) }).to eq([ [ "release" ] ] * 3)
    end

    it "reads no label table and no setting of the consolidation for a call without topics, and answers as before" do
      hub
      read = []
      listener = ->(*, payload) { read << payload[:sql] if payload[:sql].match?(/topic_|consolidation|FROM `fact_resolutions`/) }
      expect(KnowledgeConsolidation).not_to receive(:enabled?)
      result = ActiveSupport::Notifications.subscribed(listener, "sql.active_record") do
        write(operation(nil).except(:topics), { type: "create_entity", name: "SynthOther", entity_type: "Component", topics: [ "release" ] })
      end
      expect(read).to eq([])
      expect(result.keys).to eq(%i[mode status results summary])
      expect(result[:results].map { |entry| entry[:result].keys.map(&:to_s).grep(/topic|fix/) }).to eq([ [], [] ])
    end
  end

  describe "the origin" do
    def pass!(themes)
      provider = kc_provider { |_id, _text| { aspects: [ "release" ], themes: themes, kind: "rule" } }
      with_llm_provider(provider) { KnowledgeConsolidation::Pass.new(calls: 4).call }
    end

    def rows(fact) = TopicAssignment.where(memory_observation: fact).includes(:topic_label).to_h { |row| [ row.topic_label.label, row.source ] }

    it "stays the agent's through a pass, which adds its own labels, and through Relabel" do
      fact = MemoryObservation.find(label([ "release", "retry policy" ])[:observation_id])
      pass!([ "backup" ])
      expect(rows(fact)).to eq("release" => "agent", "retry policy" => "agent", "backup" => "pass")

      KnowledgeConsolidation.relabel!(app)
      expect(rows(fact)).to include("release" => "agent", "retry policy" => "agent")
      pass!([ "cache" ])
      expect(rows(fact)).to eq("release" => "agent", "retry policy" => "agent", "cache" => "pass")
    end
  end

  describe "Undo of the write" do
    it "removes the facts and their labels, each with an audit row in the set, and keeps the label rows" do
      result = label([ "release", "retry policy" ])
      set = ChangeSet.where(kind: "graph.write").last
      expect(set.audit_logs.where(auditable_type: "TopicAssignment", action: "create").count).to eq(2)

      expect(ChangeSetUndo.call(set.uuid, actor: "operator:synth@127.0.0.1")).to be_ok
      expect(MemoryObservation.exists?(result[:observation_id])).to be(false)
      expect(TopicAssignment.count).to eq(0)
      expect(TopicLabel.find_by!(key: "retry policy")).to have_attributes(status: "counting", source: "agent")
    end
  end

  describe "a name near an adopted theme", :with_test_embeddings do
    let(:calls) { [] }

    # Framed label text => its vector; any other text far from all of them, and from each other.
    def stub_vectors(angles)
      places = Hash.new { |known, text| known[text] = 2 + known.size }
      allow(EmbeddingService.instance).to receive(:embed_with_retries) do |text, **|
        form = text.delete_suffix(", a topic of a software project")
        calls << { form: form, held: ProjectMembership.membership_lock_held?, deferred: ActiveSupport::IsolatedExecutionState[EmbeddingService::InlineDeferral::STATE_KEY] } if form != text
        next kc_vector(angles.fetch(form)) if angles.key?(form)

        Array.new(EmbeddingHelper::DEFAULT_TEST_DIMS, 0.0).tap { |vector| vector[places[form]] = 1.0 }
      end
    end

    # As the count leaves them: a pass has cached every label's vector.
    def cache_labels!
      match = TopicLabelMatch.new(project_id: nil, cloud_capable: false)
      match.labels.each { |row| match.vector(row.label) }
      calls.clear
    end

    before do
      TopicLabelSeed.ensure!
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      hub
    end

    it "is stored as that theme, listed in topics_mapped, and isn't one of the call's new themes" do
      stub_vectors("changelog" => 0.0, "change log file" => kc_angle(0.04))
      cache_labels!

      result = label([ "Change log file", "retry policy", "rate limit" ])
      expect(result[:topics].pluck(:label)).to eq([ "changelog", "retry policy", "rate limit" ])
      expect(result[:topics_mapped]).to eq([ { given: "Change log file", used: "changelog", by: "near" } ])
      expect(TopicLabel.where(source: "agent").pluck(:key)).to contain_exactly("retry policy", "rate limit")
    end

    it "stays its own within the margin of two themes, or past the distance" do
      theme!("feature flag")
      theme!("feature gate")
      stub_vectors("feature flag" => 0.0, "feature gate" => 2 * kc_angle(0.04), "flag gate" => kc_angle(0.04), "changelog" => 1.5, "change list" => 1.5 + kc_angle(0.08))
      cache_labels!

      expect(label([ "flag gate", "change list" ])).to include(topics: [ own("flag gate", "theme"), own("change list", "theme") ]).and(exclude(:topics_mapped))
    end

    it "stays its own in a cloud-allowed project when the theme isn't cloud-safe" do
      kit = fs_project!("SynthKit")
      ledger = theme!("ledger sync", owners: [ kit ])
      stub_vectors("ledger sync" => 0.0, "ledger syncing" => kc_angle(0.02))
      cache_labels!
      app.update!(cloud_allowed: true)

      with_llm_provider(kc_provider(cloud: true) { nil }) do
        expect(label([ "ledger syncing" ])).to include(topics: [ own("ledger syncing", "theme") ]).and(exclude(:topics_mapped))
        expect(label([ "ledger syncing" ], entity: fs_member!(kit, "SynthKitStore"))[:topics]).to eq([ own("ledger syncing", "theme") ])
      end
      TopicLabel.find_by!(key: "ledger syncing").update!(status: "ignored")
      expect(label([ "ledger syncings" ])[:topics_dropped].sole).to include(reason: "ignored on this server")
      expect(ledger.reload.own_project_ids).to eq([ kit.id ])
    end

    it "is embedded before the membership lock, at most 6 names a call, in a batch and in a single operation" do
      stub_vectors({})
      cache_labels!
      names = Array.new(8) { |index| "synthetic topic #{('a'..'h').to_a[index]}" }

      write(operation([ "release", *names.first(4) ]), operation(names.last(4)))
      expect(calls.pluck(:form)).to eq(names.first(6))
      GraphWriteService.execute_one("create_observation", operation([ "another topic" ]).except(:type))
      expect(calls.pluck(:form)).to eq(names.first(6) + [ "another topic" ])
      expect(calls).to all(include(held: false, deferred: nil))
    end

    it "asks the embedding service once per text, and never folds onto a label no pass has embedded" do
      stub_vectors("changelog" => 0.0, "change log file" => kc_angle(0.04))
      expect(label([ "change log file" ])).to include(topics: [ own("change log file", "theme") ])
      expect(calls.pluck(:form)).to eq([ "change log file" ])

      TopicLabel.where(source: "agent").sole.tap { |row| TopicAssignment.delete_all && row.delete }
      cache_labels!
      expect(label([ "change log file" ])[:topics]).to eq([ own("changelog", "theme") ])
      expect(calls).to eq([])
    end

    it "reads a label ignored or merged since the vectors were made as it then is" do
      flag = theme!("feature flag")
      gate = theme!("feature gate")
      stub_vectors("feature gate" => 0.0, "feature gating" => kc_angle(0.02), "changelog" => 1.0, "change log file" => 1.0 + kc_angle(0.02))
      cache_labels!
      allow(ProjectMembership).to receive(:with_membership_lock).and_wrap_original do |original, **options, &block|
        TopicLabelDecision.merge(gate, flag)
        TopicLabelDecision.ignore(TopicLabel.find_by!(key: "changelog"))
        original.call(**options, &block)
      end

      expect(label([ "feature gates", "feature gating", "change log file", "changelog" ])).to include(
        topics: [ own("feature flag", "theme"), own("feature gating", "theme"), own("change log file", "theme") ],
        topics_mapped: [ { given: "feature gates", used: "feature flag", by: "variant" } ],
        topics_dropped: [ { topic: "changelog", reason: "ignored on this server" } ]
      )
    end

    it "is a new theme when the embedding service is down, asked once, and the fact is written" do
      asked = []
      allow(EmbeddingService.instance).to receive(:embed_with_retries) { |text, **| asked << text && nil }

      result = label([ "change log file", "release dates", "retry policy" ])
      expect(result[:topics].pluck(:label)).to eq([ "change log file", "release dates" ])
      expect(result[:topics_dropped]).to eq([ { topic: "retry policy", reason: "over the cap" } ])
      expect(asked.count { |text| text.end_with?("a topic of a software project") }).to eq(1)
      expect(MemoryObservation.exists?(result[:observation_id])).to be(true)
    end
  end
end
