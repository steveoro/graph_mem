# frozen_string_literal: true

require "rails_helper"

# Dream State R4-3a (plan item 5): the kind and the "fixed by" links the read tools add to the facts they return.
RSpec.describe FactResolutions::Reader do
  let(:app) { fs_project!("SynthApp") }
  let(:booking) { fs_member!(app, "SynthBooking") }
  let(:issue) { fs_observe!(booking, "Two bookings at one hour both go through.") }

  def fix!(content = "A lock keeps two bookings at one hour apart.", source: "pass", of: issue, **attributes)
    fs_observe!(booking, content, **attributes).tap { |fix| FactResolution.create!(issue_observation: of, fix_observation: fix, source: source) }
  end

  it "adds nothing to a fact with no kind and no link, an unseen work log included, unless kinds were asked for" do
    plain = fs_observe!(booking, "Bookings are kept per hour.")
    log = fs_observe!(booking, "Moved the calendar to hours.", perspective: "experience")

    expect(described_class.call([ plain, log ])).to eq({})
    expect(described_class.call([ plain, log ], every_kind: true)).to eq(log.id => { kind: "work_log" })
    kc_kind!(log, nil)
    expect(described_class.call([ plain, log ])).to eq(log.id => { kind: "work_log" })
    expect(described_class.call([])).to eq({})
  end

  it "shows an issue its active fixes, the newest first and at most five, and a fix its active issues" do
    dates = (1..6).map { |day| Time.utc(2026, 1, day, 12) }
    fixes = dates.map { |date| fix!("Fix written on #{date.to_date}.", created_at: date) }
    gone = fix!("A fix replaced since.", created_at: Time.utc(2026, 2, 1))
    gone.mark_obsolete!
    closed = fs_observe!(booking, "An issue closed since.").tap { |fact| FactResolution.create!(issue_observation: fact, fix_observation: fixes.last, source: "pass") }
    closed.mark_obsolete!

    found = described_class.call([ issue, *fixes ])
    expect(found[issue.id][:fixed_by]).to eq(fixes.reverse.first(5).map { |fix| { id: fix.id, entity: "SynthBooking", created_at: fix.created_at.to_date.iso8601 } })
    expect(found[fixes.last.id]).to eq(fixes: [ issue.id ])
    expect(described_class.call([ closed.reload ])[closed.id][:fixed_by].sole[:id]).to eq(fixes.last.id)
  end

  it "has no field once the only link's other fact is inactive, though a stated link still makes its fix a fix" do
    pass_fix = fix!
    agent_fix = fix!("The calendar refuses the second booking.", source: "agent")
    issue.mark_obsolete!

    expect(described_class.call([ pass_fix, agent_fix ])).to eq(agent_fix.id => { kind: "fix" })
  end

  it "reads the links of 50 facts in two queries, as for one, and the kinds in one more" do
    facts = Array.new(50) { |index| fs_observe!(booking, "Synthetic note number #{index}.") }
    facts.each_slice(2) { |left, right| FactResolution.create!(issue_observation: left, fix_observation: right, source: "agent") }
    count = lambda do |list|
      seen = Hash.new(0)
      counter = ->(*, payload) { seen[payload[:sql][/FROM `(\w+)`/, 1]] += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      found = nil
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { found = described_class.call(list) }
      [ seen, found.size ]
    end

    expect(count.call(facts)).to eq([ { "fact_resolutions" => 2, "consolidation_facts" => 1 }, 50 ])
    expect(count.call(facts.first(1))).to eq([ { "fact_resolutions" => 2, "consolidation_facts" => 1 }, 1 ])
  end
end
