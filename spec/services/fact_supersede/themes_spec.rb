# frozen_string_literal: true

require "rails_helper"

# Dream State R4-2 (plan item 7): with knowledge consolidation on, a source fact's candidates need a shared theme.
RSpec.describe FactSupersede::Candidates, "theme rule", :with_test_embeddings do
  let(:app) { fs_project!("SynthApp") }
  let(:service) { fs_member!(app, "SynthService") }
  let!(:allowlist) { kc_place!(fs_fact!(app, "The SynthApp host allowlist must name the reverse proxy."), 0.0) }

  before { kc_enable! }

  # A fact with these themes, at a distance from the source fact.
  def observe!(entity, content, *themes, distance: 0.15)
    kc_place!(fs_observe!(entity, content), distance).tap { |fact| themes.each { |theme| kc_assign!(fact, theme, source: "pass") } }
  end

  def found(**options) = described_class.call(allowlist, **options).candidates.to_h { |candidate| [ candidate.observation.id, candidate ] }

  it "calls two root facts with different themes unrelated, near ones excepted, and pairs those that share one" do
    kc_assign!(allowlist, "host allowlist", source: "agent")
    backup = observe!(app, "SynthApp's nightly export keeps seven copies.", "backup")
    near = observe!(app, "The SynthApp host allowlist names the reverse proxy.", "networking", distance: 0.05)
    shared = observe!(service, "SynthService reads the allowlist at boot.", "host allowlist", "configuration file")
    plain = observe!(service, "SynthService listens on a socket.")

    candidates = found
    expect(candidates.keys).to contain_exactly(backup.id, near.id, shared.id, plain.id)
    expect(candidates.values.select(&:unrelated?).map { |candidate| candidate.observation.id }).to eq([ backup.id ])
    expect(candidates[backup.id]).to have_attributes(subject: :unrelated, term: nil)
  end

  it "still finds a fact across themes by a replaces: term or the operator's" do
    kc_assign!(allowlist, "host allowlist", source: "agent")
    backup = observe!(app, "SynthApp's nightly export keeps seven copies.", "backup")

    expect(found(query: "nightly")[backup.id]).to have_attributes(term: "nightly", unrelated?: false)
    allowlist.update!(tags: allowlist.tags + [ "replaces:seven copies" ])
    kc_place!(allowlist, 0.0)
    expect(found[backup.id]).to have_attributes(term: "seven copies", unrelated?: false)
  end

  it "applies without fact keywords too" do
    AppSettings.fact_keywords_enabled = false
    kc_assign!(allowlist, "host allowlist", source: "agent")
    backup = observe!(app, "SynthApp's nightly export keeps seven copies.", "backup")
    plain = observe!(app, "SynthApp starts at boot.")

    expect(found.transform_values(&:subject)).to eq(backup.id => :unrelated, plain.id => nil)
  end

  it "leaves the pair to the keyword paths as before with knowledge consolidation off, or without labels" do
    backup = observe!(app, "SynthApp's nightly export keeps seven copies.", "backup")
    unlabelled = found[backup.id].to_h
    kc_assign!(allowlist, "host allowlist", source: "agent")
    AppSettings.knowledge_consolidation_enabled = false

    expect(found[backup.id].to_h).to eq(unlabelled)
    expect(unlabelled).to include(subject: :unknown)
  end

  it "costs six more queries with labels, whatever the number of candidates" do
    kc_assign!(allowlist, "host allowlist", source: "agent")
    25.times { |index| observe!(service, "SynthService statement number #{index}.", "host allowlist") }
    found # computes the pending keyword paths
    statements = lambda do |&block|
      list = []
      listener = ->(*, payload) { list << payload[:sql] unless payload[:cached] || payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(listener, "sql.active_record", &block)
      list
    end
    on = statements.call { found }
    AppSettings.knowledge_consolidation_enabled = false
    off = statements.call { found }

    # The facts' labels, the vocabulary (two), the limit, the labelled facts and the facts per theme.
    expect(on.size - off.size).to eq(6)
    expect((on - off).grep(/topic_assignments|topic_labels|cloud_allowed|pairing_theme_max_percent/).size).to eq(6)
  end
end
