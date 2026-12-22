# frozen_string_literal: true

require "rails_helper"

# graph_mem-sql v2 (relation lifecycle plan, item 8): ended, dated and superseded relations travel like
# any other, newer wins on their lifecycle, and the replacement link is mapped in a second pass (a link
# the model would refuse is dropped and listed). Nothing ends a relation yet (R2-2), so the rows are
# written directly. SynthApp depended on SynthLib until it replaced it with SynthParser.
RSpec.describe "graph_mem-sql v2: the relation lifecycle" do
  let!(:project) { fs_project!("SynthApp") }
  let!(:widget) { fs_member!(project, "SynthWidget", "Component") }
  let!(:lib) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:parser) { MemoryEntity.create!(name: "SynthParser", entity_type: "Gem") }
  let!(:replacement) do
    MemoryRelation.create!(from_entity: project, to_entity: parser, relation_type: "depends_on", valid_from: Time.utc(2026, 4, 1))
  end
  let!(:removed) do
    MemoryRelation.create!(from_entity: project, to_entity: lib, relation_type: "depends_on").tap do |edge|
      edge.update!(status: "ended", ended_at: Time.utc(2026, 11, 30, 12), ended_reason: "removal fact #7 on 'SynthLib': replaced SynthLib with SynthParser",
                   valid_from: Time.utc(2025, 1, 1), valid_until: Time.utc(2026, 3, 31), superseded_by: replacement)
    end
  end
  let(:script) { sql_export(project) }

  # The project's own edges as names and lifecycle, ids left out.
  def lifecycle_of(project_name)
    root = MemoryEntity.find_by!(name: project_name, entity_type: "Project")
    MemoryRelation.where(from_entity_id: root.id).map do |edge|
      [ edge.to_entity.name, edge.relation_type, edge.status, edge.ended_at, edge.ended_reason, edge.valid_from, edge.valid_until,
        edge.superseded_by&.to_entity&.name, edge.updated_at ]
    end.sort_by(&:first)
  end

  # A fresh target: the project, its members and its libraries gone.
  def fresh_target!
    script
    sql_delete_tree!(project)
    [ lib, parser ].each(&:delete)
  end

  # The staged line of the ended edge, and `text` with that line's superseded_by_sk set to `key`.
  def ended_line(text = script) = text[/^\(\d+, \d+, \d+, 'depends_on', NULL, NULL, '\{\}', 'ended'.*$/] || raise("no ended edge staged")

  def relinked(key, line = ended_line)
    current = line[/, (\d+|NULL), '[^']*', '[^']*'\)[,;]\z/, 1] or raise("no superseded_by_sk in #{line}")
    resign(script.sub(line) { line.sub(/, #{current}, ('[^']*', '[^']*'\)[,;])\z/) { ", #{key}, #{Regexp.last_match(1)}" } })
  end

  it "carries the status, the end, the validity and the replacement link, and a second run changes nothing" do
    expected = lifecycle_of("SynthApp")
    expect(script.lines.first).to eq("-- graph_mem-sql v#{SqlExport::Template::CURRENT_VERSION}\n")
    fresh_target!

    result = sql_import(script)

    expect(lifecycle_of("SynthApp")).to eq(expected)
    expect(sql_counts(result)).to include("relations/new" => 3)
    copies = MemoryRelation.where(from_entity_id: MemoryEntity.find_by!(name: "SynthApp").id)
    expect(copies).to all(be_valid)
    ended = copies.find(&:ended?)
    expect(AuditLog.find_by!(auditable_type: "MemoryRelation", auditable_id: ended.id, action: "create").changed_fields)
      .to include("status" => "ended", "ended_reason" => ended.ended_reason, "superseded_by_id" => ended.superseded_by_id)
    expect(ended.as_json).to include("status" => "ended", "superseded_by_id" => ended.superseded_by_id)

    expect(sql_counts(sql_import(script))).to include("relations/unchanged" => 3)
    expect(lifecycle_of("SynthApp")).to eq(expected)
  end

  it "ends an older active edge here, and keeps a newer local reactivation, listing it" do
    script
    removed.update_columns(status: "active", ended_at: nil, ended_reason: nil, superseded_by_id: nil, updated_at: 1.day.ago)

    result = sql_import(script)

    expect(removed.reload).to have_attributes(status: "ended", ended_at: Time.utc(2026, 11, 30, 12), superseded_by_id: replacement.id)
    expect(result.affected).to include(include("table" => "memory_relations", "action" => "updated", "id" => removed.id,
                                               "changed" => include("status" => { "from" => "active", "to" => "ended" },
                                                                    "superseded_by_id" => { "from" => nil, "to" => replacement.id })))
    expect(AuditLog.where(auditable_type: "MemoryRelation", auditable_id: removed.id, action: "update", actor: "sql_import").sole.changed_fields.keys)
      .to include("status", "ended_at", "ended_reason", "superseded_by_id")

    removed.update_columns(status: "active", ended_at: nil, ended_reason: nil, superseded_by_id: nil, updated_at: 1.day.from_now)
    expect(sql_import(script).affected).to include(include("action" => "kept_local", "id" => removed.id))
    expect(removed.reload).to have_attributes(status: "active", superseded_by_id: nil)
  end

  it "reactivates an older ended edge with a newer active one, clearing its end and link" do
    removed.update_columns(status: "active", ended_at: nil, ended_reason: nil, superseded_by_id: nil, updated_at: Time.current)
    reactivated = sql_export(project)
    removed.update_columns(status: "ended", ended_at: 2.days.ago, ended_reason: "synthetic end", superseded_by_id: replacement.id, updated_at: 2.days.ago)

    sql_import(reactivated)

    expect(removed.reload).to have_attributes(status: "active", ended_at: nil, ended_reason: nil, superseded_by_id: nil).and(be_valid)
  end

  it "updates a row whose only difference is the link when the incoming row is newer" do
    script
    removed.update_columns(superseded_by_id: nil, updated_at: 1.day.ago)

    result = sql_import(script)

    expect(removed.reload.superseded_by_id).to eq(replacement.id)
    expect(result.affected).to include(include("action" => "updated", "id" => removed.id,
                                               "changed" => { "superseded_by_id" => { "from" => nil, "to" => replacement.id } }))
  end

  it "refuses an ended relation whose type maps to part_of (child_of), as the model does, writing nothing" do
    expect(MemoryRelation.part_of_type?("child_of")).to be(true)
    text = resign(script.sub(ended_line) { |line| line.sub("'depends_on'", "'child_of'") })
    before = graph_snapshot

    expect { sql_import(text) }.to raise_error(SqlImport::Executor::Refused,
                                               /memory_relations\.status is ended on a "child_of" relation: a part_of is never ended \(staged relation \d+ from "SynthApp" to "SynthLib"\)/)
    expect(graph_snapshot).to eq(before)
  end

  it "drops a link the model would refuse, keeping the row ended, and lists it" do
    own = ended_line[/\A\((\d+),/, 1]
    part_of = script[/^\((\d+), \d+, 1, 'part_of'/, 1]
    active_line = script[/^\(\d+, \d+, \d+, 'depends_on', NULL, NULL, '\{\}', 'active'.*$/]
    fresh_target!

    { relinked(own) => "it names the relation itself",
      relinked(999) => "the relation it names is not in the file",
      relinked(part_of) => "the relation it names has another from entity or type here",
      relinked(own, active_line) => "an active relation has no superseded_by" }.each do |text, reason|
      result = sql_import(text)

      copies = MemoryRelation.where(from_entity_id: MemoryEntity.find_by!(name: "SynthApp").id, relation_type: "depends_on")
      noted = reason.start_with?("an active") ? copies.find(&:active?) : copies.find(&:ended?)
      expect(copies).to all(be_valid)
      expect(copies.find(&:ended?)).to have_attributes(status: "ended", ended_reason: removed.ended_reason)
      expect(noted.superseded_by_id).to be_nil
      expect(result.affected).to include(include("table" => "memory_relations", "action" => "dropped_link", "id" => noted.id, "entity" => "SynthApp",
                                                 "changed" => { "reason" => reason }))
      sql_delete_tree!(MemoryEntity.find_by!(name: "SynthApp"))
      MemoryEntity.where(name: %w[SynthLib SynthParser]).delete_all
    end
  end
end
