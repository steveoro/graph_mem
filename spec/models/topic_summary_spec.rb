# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3a, plan item 6: one summary per (entity, label), read under the label it reads as.
RSpec.describe TopicSummary do
  let(:app) { fs_project!("SynthApp") }
  let(:hub) { fs_member!(app, "SynthApp Conventions", "BestPractice") }

  def label!(name, **attributes)
    TopicLabel.create!({ label: name, label_group: "theme", status: "adopted", source: "learned" }.merge(attributes))
  end

  def summary!(label, text, entity: hub)
    described_class.create!(memory_entity: entity, topic_label: label, summary: text, facts_digest: "0" * 64, summarized_at: Time.current)
  end

  it "keeps one row per entity and label, and goes with its entity" do
    release = label!("release")
    summary!(release, "Each release bumps the minor version.")

    expect { summary!(release, "Again.") }.to raise_error(ActiveRecord::RecordNotUnique)
    expect(described_class.new(memory_entity: hub, topic_label: release, summary: "x" * 451, facts_digest: "0", summarized_at: Time.current)).not_to be_valid
    expect { hub.destroy! }.to change(described_class, :count).by(-1)
  end

  describe ".texts" do
    it "reads a variant's row as its canonical label's, the larger group's when both have one, and no ignored label's" do
      flag = label!("feature flag")
      toggle = label!("feature toggle", status: "variant", variant_of: flag)
      switch = label!("kill switch", status: "variant", variant_of: flag)
      noise = label!("synth noise", status: "ignored")
      summary!(flag, "Flags hold the rollout.")
      summary!(toggle, "Toggles hold the rollout.")
      summary!(noise, "Noise.")
      other = fs_member!(app, "SynthLayout")
      summary!(switch, "One switch.", entity: other)
      facts = Array.new(3) { |index| fs_observe!(hub, "Rollout note number #{index}.") }
      facts.first(2).each { |fact| kc_assign!(fact, "feature toggle", source: "pass") }
      kc_assign!(facts.last, "feature flag", source: "pass")

      expect(described_class.texts([ hub.id, other.id ], TopicLabels::Effective.new))
        .to eq([ hub.id, flag.id ] => "Toggles hold the rollout.", [ other.id, flag.id ] => "One switch.")
    end

    it "counts the groups only when two rows read as one label" do
      summary!(label!("release"), "Each release bumps the minor version.")
      effective = TopicLabels::Effective.new
      queries = []
      counter = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { described_class.texts([ hub.id ], effective) }

      expect(queries.size).to eq(1)
      expect(described_class.texts([], effective)).to eq({})
    end
  end
end
