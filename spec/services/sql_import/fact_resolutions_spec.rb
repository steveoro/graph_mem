# frozen_string_literal: true

require "rails_helper"

# The "fixed by" links in graph_mem-sql v3 (Dream State R4-1c, knowledge consolidation plan item 7, "Exports"):
# which ones the file carries, and how the end of 06_labels.sql merges them. Real rows; the target is the same
# database after the edits.
RSpec.describe "graph_mem-sql v3: \"fixed by\" links" do
  let!(:app) { fs_project!("SynthApp") }
  let!(:widget) { fs_member!(app, "SynthWidget", "Component") }
  let!(:issue) { fs_observe!(widget, "SynthWidget loses failed calls.") }
  let!(:fix) { fs_observe!(widget, "SynthWidget retries failed calls.") }

  def link!(issue, fix, source: "pass") = FactResolution.create!(issue_observation: issue, fix_observation: fix, source: source)

  # The links here: [issue text, fix text, origin].
  def links
    FactResolution.includes(:issue_observation, :fix_observation)
                  .map { |row| [ row.issue_observation.content, row.fix_observation.content, row.source ] }.sort
  end

  def import_audits(result) = AuditLog.where(reason: "sql_import:#{result.operation_id}", auditable_type: "FactResolution").order(:id)

  it "carries each link between two exported facts with its origin and time, onto the two facts here, and changes nothing the second time" do
    patch = fs_observe!(fs_member!(app, "SynthGear", "Component"), "SynthGear drains its queue.")
    outside = fs_observe!(fs_member!(fs_project!("SynthOther"), "SynthOutside", "Service"), "SynthOutside caps its calls.")
    link!(issue, fix, source: "pass")
    link!(issue, patch, source: "agent")
    link!(fix, patch, source: "operator")
    link!(issue, outside, source: "operator")
    link!(outside, fix, source: "agent")
    expected = links.reject { |row| row.include?(outside.content) }
    times = FactResolution.where.not(issue_observation: outside).where.not(fix_observation: outside).pluck(:created_at)
    script = sql_export(app)
    expect(script).to include(" labels=0 label_assignments=0 fact_resolutions=3\n")
    sql_delete_tree!(app)

    result = sql_import(script)

    expect(links).to eq(expected)
    expect(FactResolution.pluck(:created_at)).to match_array(times)
    expect(sql_counts(result)).to include("fact_resolutions/new" => 3)
    expect(result.affected.map { |row| row["table"] }).not_to include("fact_resolutions") # counted, not listed one by one
    expect(import_audits(result).pluck(:auditable_id, :action, :actor)).to match_array(FactResolution.ids.map { |id| [ id, "create", "sql_import" ] })

    second = sql_import(script)

    expect(sql_counts(second)).to include("fact_resolutions/unchanged" => 3).and(exclude("fact_resolutions/new"))
    expect(import_audits(second)).to be_empty
  end

  it "points a dropped duplicate's link at the kept copy: one row per pair, the strongest origin's, and none to itself" do
    dropped = [ issue, fix ].map do |fact|
      fs_observe!(widget, fact.content).tap { |copy| copy.update_columns(status: "obsolete", obsoleted_at: Time.current) }
    end
    link!(issue, fix, source: "pass")
    link!(dropped[0], fix, source: "agent")
    link!(dropped[0], dropped[1], source: "pass")
    link!(issue, dropped[0], source: "operator")

    rows = sql_staged(sql_export(app), "gm_stage_fact_resolutions")

    expect(rows.map { |row| row.first(3) }).to eq([ %w[1 2 agent] ])
  end

  [ %w[operator pass], %w[operator agent], %w[agent pass] ].each do |staged, here|
    it "replaces the #{here} link here with the file's #{staged} one, with its two audit rows, and lists both origins" do
      link!(issue, fix, source: staged)
      script = sql_export(app)
      FactResolution.delete_all
      old = link!(issue, fix, source: here).reload

      result = sql_import(script)

      row = FactResolution.sole
      expect(row).to have_attributes(source: staged, issue_observation_id: issue.id, fix_observation_id: fix.id)
      expect(sql_counts(result)).to include("fact_resolutions/replaced" => 1)
      expect(result.affected).to eq([ { "table" => "fact_resolutions", "action" => "replaced", "id" => row.id, "project" => "SynthApp", "entity" => "SynthWidget",
                                        "detail" => "#{staged} over #{here}: #{issue.content} (fixed by ##{fix.id} #{fix.content})",
                                        "changed" => { "source" => { "from" => here, "to" => staged } } } ])
      audits = import_audits(result)
      expect(audits.pluck(:action, :auditable_id, :actor)).to eq([ [ "delete", old.id, "sql_import" ], [ "create", row.id, "sql_import" ] ])
      snapshot = audits.first.changed_fields
      expect(snapshot.merge("created_at" => Time.find_zone("UTC").parse(snapshot["created_at"]))).to eq(old.attributes)
      row.destroy!
      own = AuditLog.where(auditable_type: "FactResolution", actor: nil).order(:id)
      expect(audits.map { |audit| audit.changed_fields.keys.sort }).to eq([ own.last, own.first ].map { |audit| audit.changed_fields.keys.sort })
    end
  end

  [ %w[pass pass], %w[pass agent], %w[agent operator], %w[operator operator] ].each do |staged, here|
    it "leaves the #{here} link here as it is under the file's #{staged} one" do
      link!(issue, fix, source: staged)
      script = sql_export(app)
      FactResolution.delete_all
      row = link!(issue, fix, source: here).reload

      result = sql_import(script)

      expect(FactResolution.sole.attributes).to eq(row.attributes)
      expect(sql_counts(result)).to include("fact_resolutions/unchanged" => 1)
      expect(result.affected).to be_empty
      expect(import_audits(result)).to be_empty
    end
  end

  # The merge maps two staged facts onto two facts here, so the example makes them one after the mapping step.
  it "skips and counts a link whose two facts are one fact here, never failing the import" do
    other = fs_observe!(widget, "SynthWidget logs failed calls.")
    link!(issue, fix, source: "operator")
    link!(issue, other, source: "agent")
    script = sql_export(app)
    FactResolution.delete_all
    keys = sql_staged(script, "gm_stage_observations").to_h { |row| [ row[2], row[0] ] }
    merged = "UPDATE gm_map_observations SET target_id = #{issue.id} WHERE sk = #{keys.fetch(fix.content)};\n"
    labels = SqlExport::Template::ROOT.join("v3/06_labels.sql").read.lines.first

    summary, = sql_hand_run(script.sub(labels) { "#{merged}#{labels}" })

    expect(summary).to include({ "table" => "fact_resolutions", "action" => "skipped_self", "rows" => 1 },
                               { "table" => "fact_resolutions", "action" => "new", "rows" => 1 })
    expect(links).to eq([ [ issue.content, other.content, "agent" ] ])
  end
end
