# frozen_string_literal: true

require "rails_helper"

# Topic labels in graph_mem-sql v3 (Dream State R4-1c, knowledge consolidation plan item 1, "Labels in exports
# and imports"): what the writer puts in the file (SqlExport::LabelRows), and how 06_labels.sql maps it onto
# the vocabulary and the assignments here. Real rows; the target is the same database after the edits.
RSpec.describe "graph_mem-sql v3: topic labels" do
  let!(:app) { fs_project!("SynthApp") }
  let!(:widget) { fs_member!(app, "SynthWidget", "Component") }
  let!(:gear) { fs_member!(app, "SynthGear", "Component") }
  let!(:fact) { fs_observe!(widget, "SynthWidget retries failed calls.") }

  # Who carries what here: [fact text or entity name, the label's form, origin].
  def carried
    TopicAssignment.includes(:topic_label, :memory_observation, :memory_entity).map do |row|
      [ row.memory_observation&.content || row.memory_entity.name, row.topic_label.label, row.source ]
    end
  end

  def label(form, group: "theme", status: "adopted", **attributes)
    TopicLabel.create!(label: form, label_group: group, status: status, source: "learned", **attributes)
  end

  def variant(form, of:) = label(form, status: "variant", variant_of: of)

  # The target machine: neither the projects nor the vocabulary.
  def clear_target!(*projects)
    projects.each { |project| sql_delete_tree!(project) }
    clear_vocabulary!
  end

  def clear_vocabulary!
    TopicAssignment.delete_all
    TopicLabel.update_all(status: "counting", variant_of_id: nil)
    TopicLabel.delete_all
  end

  # `text` with its staged label row for `form` replaced, signed again.
  def relabelled(text, form, row)
    changed = text.sub(/^\((\d+), '[^']*', '#{form}', '\w+'\)/) { "(#{Regexp.last_match(1)}, #{row})" }
    raise "no staged label #{form}" if changed == text

    resign(changed)
  end

  def import_audits(result, type = "TopicAssignment")
    AuditLog.where(reason: "sql_import:#{result.operation_id}", auditable_type: type).order(:id)
  end

  describe "the export" do
    it "carries each assignment of the exported facts and entities with its origin and time, into an empty target" do
      service = fs_project!("SynthService")
      worker = fs_member!(service, "SynthWorker", "Service")
      outside = fs_member!(fs_project!("SynthOther"), "SynthOutside", "Service")
      MemoryRelation.create!(from_entity: widget, to_entity: outside, relation_type: "depends_on")
      kc_assign!(outside, "outside theme", source: "operator")
      kc_assign!(fact, "retry policy", source: "pass")
      kc_assign!(fact, "Resilience", source: "operator")
      kc_assign!(widget, "retry policy", source: "agent")
      kc_assign!(app, "client library", source: "operator")
      kc_assign!(worker, "retry policy", source: "pass")
      label("unused theme")
      ConsolidationFact.create!(memory_observation: fact, content_sha: "0" * 64, classified_at: Time.current, kind: "rule")
      expected = carried.reject { |target, *| target == "SynthOutside" }
      times = TopicAssignment.where.not(memory_entity_id: outside.id).or(TopicAssignment.where(memory_entity_id: nil)).pluck(:created_at)

      script = sql_export(app, service)

      expect(script).to include(" labels=3 label_assignments=5 fact_resolutions=0\n")
      expect(sql_staged(script, "gm_stage_labels").map { |row| row.drop(1) })
        .to contain_exactly([ "retry policy", "retry policy", "theme" ], %w[resilience Resilience theme], [ "client library", "client library", "theme" ])
      expect(script.scan(/^INSERT INTO (gm_stage_\w+) /).flatten.uniq - SqlExport::Template::COLUMNS.keys).to be_empty
      clear_target!(app, service)

      result = sql_import(script)

      expect(carried).to match_array(expected)
      expect(TopicAssignment.pluck(:created_at)).to match_array(times)
      expect(ConsolidationFact.count).to eq(0)
      expect(sql_counts(result)).to include("topic_labels/new" => 3, "topic_assignments/new" => 5)
    end

    it "writes a variant as its canonical label, through a chain, and leaves an ignored label out" do
      canonical = label("retry policy")
      middle = variant("retry rule", of: canonical)
      variant("backoff", of: middle)
      noise = label("noise", status: "ignored")
      variant("chatter", of: noise)
      kc_assign!(fact, "backoff", source: "pass")
      kc_assign!(widget, "retry rule", source: "agent")
      kc_assign!(gear, "noise", source: "operator")
      kc_assign!(gear, "chatter", source: "operator")

      script = sql_export(app)

      expect(sql_staged(script, "gm_stage_labels")).to eq([ [ "1", "retry policy", "retry policy", "theme" ] ])
      expect(sql_staged(script, "gm_stage_label_assignments").map { |row| row[3] }).to contain_exactly("pass", "agent")
    end

    it "writes one row per label and target where the fold makes several: the strongest origin's, then the earliest" do
      variant("backoff", of: label("retry policy"))
      kc_assign!(fact, "retry policy", source: "pass")
      strongest = kc_assign!(fact, "backoff", source: "agent")
      kc_assign!(widget, "retry policy", source: "agent").update_columns(created_at: 1.day.ago)
      earliest = kc_assign!(widget, "backoff", source: "agent")
      earliest.update_columns(created_at: 2.days.ago)

      rows = sql_staged(sql_export(app), "gm_stage_label_assignments")

      expect(rows.map { |row| row.drop(3) }).to contain_exactly(
        *[ strongest, earliest ].map { |row| [ "agent", row.reload.created_at.utc.strftime(SqlExport::Writer::TIME_FORMAT) ] }
      )
    end

    it "reads the vocabulary after the assignments, so a label the pass adds during the export is in it" do
      rows = SqlExport::LabelRows.new(SqlExport::Scope.new([ app.id ]), entity_keys: { widget.id => 1 }, observation_keys: { fact.id => 1 })
      kc_assign!(fact, "retry policy", source: "pass")

      expect(rows.labels).to eq([ [ 1, "retry policy", "retry policy", "theme" ] ])
      expect(rows.assignments.map { |row| row.first(4) }).to eq([ [ 1, nil, 1, "pass" ] ])
    end

    it "lands a dropped duplicate fact's labels on the copy the export keeps" do
      dropped = fs_observe!(widget, fact.content)
      dropped.update_columns(status: "obsolete", obsoleted_at: Time.current)
      kc_assign!(fact, "retry policy", source: "pass")
      kc_assign!(dropped, "retry policy", source: "operator")
      kc_assign!(dropped, "resilience", source: "pass")
      script = sql_export(app)
      clear_target!(app)

      sql_import(script)

      expect(carried).to match_array([ [ fact.content, "resilience", "pass" ], [ fact.content, "retry policy", "operator" ] ])
      expect(MemoryObservation.sole.status).to eq("active")
    end
  end

  describe "mapping onto the vocabulary here" do
    it "maps by group and key: onto a canonical label through a chain, and onto a renamed label by its old key" do
      kc_assign!(fact, "retry policy", source: "agent")
      kc_assign!(widget, "feature toggle", source: "agent")
      script = sql_export(app)
      clear_vocabulary!
      resilience = label("resilience")
      variant("retry policies", of: variant("retry rule", of: resilience))
      toggle = label("feature toggle")
      expect(TopicLabelDecision.rename(toggle, "feature flag")).to have_attributes(ok: true, key: :renamed)

      result = sql_import(script)

      expect(carried).to match_array([ [ fact.content, "resilience", "agent" ], [ "SynthWidget", "feature flag", "agent" ] ])
      expect(sql_counts(result)).to include("topic_assignments/new" => 2).and(exclude("topic_labels/new"))
    end

    it "drops the assignments of a label ignored here, or of a variant of one, and counts them" do
      kc_assign!(fact, "retry policy", source: "operator")
      kc_assign!(widget, "backoff", source: "operator")
      kc_assign!(gear, "resilience", source: "pass")
      script = sql_export(app)
      clear_vocabulary!
      variant("backoff", of: label("retry policy", status: "ignored"))

      result = sql_import(script)

      expect(carried).to match_array([ [ "SynthGear", "resilience", "pass" ] ])
      expect(sql_counts(result)).to include("topic_assignments/new" => 1, "topic_assignments/skipped_ignored" => 2)
    end

    it "adds an unknown theme as a counting, learned label with the staged form, and lists it" do
      kc_assign!(fact, "Retry   Policies", source: "operator")
      script = sql_export(app)
      clear_vocabulary!

      result = sql_import(script)

      added = TopicLabel.find_by!(key: "retry policy")
      expect(added).to have_attributes(label: "Retry Policies", label_group: "theme", status: "counting", source: "learned", variant_of_id: nil,
                                       own_project_ids: [], uses: 0, holders: 0, projects: 0, decided_at: nil).and(be_valid)
      expect(result.affected).to eq([ { "table" => "topic_labels", "action" => "new", "id" => added.id, "project" => nil, "entity" => nil,
                                        "detail" => "Retry Policies", "changed" => nil } ])
      expect(OperationProgress.find_by!(operation_id: result.operation_id).counters).to include("topic_labels" => { "new" => 1 }, "topic_assignments" => { "new" => 1 })
    end

    it "drops an aspect it doesn't know, and a label whose key the other group has here" do
      TopicLabelSeed.ensure!
      kc_assign!(fact, "testing", source: "operator")
      kc_assign!(widget, "retry policy", source: "operator")
      kc_assign!(gear, "resilience", source: "operator")
      script = sql_export(app)
      clear_vocabulary!
      script = relabelled(script, "testing", "'testing', 'testing', 'theme'")
      script = relabelled(script, "retry policy", "'retry policy', 'retry policy', 'aspect'")

      result = sql_import(script)

      expect(carried).to match_array([ [ "SynthGear", "resilience", "operator" ] ])
      expect(sql_counts(result)).to include("topic_labels/new" => 1, "topic_assignments/new" => 1, "topic_assignments/skipped_unknown" => 2)
      expect(TopicLabel.where(key: "testing").pluck(:label_group)).to eq([ "aspect" ])
    end

    it "keeps one assignment where two staged labels are one label here, the strongest origin's" do
      kc_assign!(fact, "backoff", source: "pass")
      kc_assign!(fact, "retry policy", source: "agent")
      kc_assign!(widget, "backoff", source: "operator")
      script = sql_export(app)
      clear_vocabulary!
      variant("backoff", of: label("retry policy"))

      result = sql_import(script)

      expect(carried).to match_array([ [ fact.content, "retry policy", "agent" ], [ "SynthWidget", "retry policy", "operator" ] ])
      expect(sql_counts(result)).to include("topic_assignments/new" => 2)
    end

    it "recomputes a staged key that isn't its label's, and adds one label for two staged ones with one key" do
      kc_assign!(fact, "cache", source: "pass")
      kc_assign!(fact, "timeout", source: "agent")
      kc_assign!(widget, "timeout", source: "pass")
      script = sql_export(app)
      clear_vocabulary!
      script = relabelled(script, "cache", "'retry', 'retry', 'theme'")
      script = relabelled(script, "timeout", "'retries', 'retries', 'theme'")

      result = sql_import(script)

      expect(TopicLabel.where(source: "learned").pluck(:key, :label)).to eq([ %w[retry retry] ])
      expect(carried).to match_array([ [ fact.content, "retry", "agent" ], [ "SynthWidget", "retry", "pass" ] ])
      expect(sql_counts(result)).to include("topic_labels/new" => 1, "topic_assignments/new" => 2)
    end

    context "with an empty vocabulary here" do
      let!(:script) do
        TopicLabelSeed.ensure!
        kc_assign!(fact, "testing", source: "pass")
        kc_assign!(widget, "architecture", source: "operator")
        kc_assign!(widget, "retry policy", source: "operator")
        sql_export(app).tap { clear_vocabulary! }
      end

      it "writes the seed first, so its aspects are known" do
        result = sql_import(script)

        expect(sql_counts(result)).to include("topic_labels/new" => 1, "topic_assignments/new" => 3)
        expect(TopicLabel.where(source: "seed", status: "adopted").count).to eq(TopicLabelSeed::SEEDS.size)
        expect(TopicAssignment.joins(:topic_label).where(topic_labels: { label_group: "aspect" }).count).to eq(2)
      end

      it "knows no aspect on a hand run, and says how many assignments that skips" do
        summary, listed = sql_hand_run(script)

        expect(carried).to match_array([ [ "SynthWidget", "retry policy", "operator" ] ])
        expect(summary).to include({ "table" => "topic_assignments", "action" => "skipped_unknown", "rows" => 2 },
                                   { "table" => "topic_assignments", "action" => "new", "rows" => 1 })
        expect(listed).to contain_exactly(include("table" => "topic_labels", "action" => "new", "detail" => "retry policy"))
      end
    end

    it "leaves the vocabulary alone when the script carries no label" do
      sql_import(sql_export(app))

      expect(TopicLabel.count).to eq(0)
    end
  end

  describe "a label that sits here already" do
    [ %w[operator pass], %w[operator agent], %w[agent pass] ].each do |staged, here|
      it "replaces the #{here} row with the file's #{staged} one, with its two audit rows, and lists both origins" do
        kc_assign!(fact, "retry policy", source: staged)
        kc_assign!(gear, "retry policy", source: staged)
        script = sql_export(app)
        TopicAssignment.delete_all
        old = [ kc_assign!(fact, "retry policy", source: here), kc_assign!(gear, "retry policy", source: here) ]

        result = sql_import(script)

        expect(carried).to match_array([ [ "SynthGear", "retry policy", staged ], [ fact.content, "retry policy", staged ] ])
        expect(sql_counts(result)).to include("topic_assignments/replaced" => 2)
        change = { "source" => { "from" => here, "to" => staged } }
        on_fact = TopicAssignment.find_by!(memory_observation_id: fact.id)
        on_gear = TopicAssignment.find_by!(memory_entity_id: gear.id)
        expect(result.affected).to contain_exactly(
          { "table" => "topic_assignments", "action" => "replaced", "id" => on_fact.id, "project" => "SynthApp", "entity" => "SynthWidget",
            "detail" => "retry policy, #{staged} over #{here}: #{fact.content}", "changed" => change },
          { "table" => "topic_assignments", "action" => "replaced", "id" => on_gear.id, "project" => "SynthApp", "entity" => "SynthGear",
            "detail" => "retry policy, #{staged} over #{here}", "changed" => change }
        )
        audits = import_audits(result)
        expect(audits.where(action: "delete").pluck(:auditable_id)).to match_array(old.map(&:id))
        expect(audits.where(action: "create").pluck(:auditable_id)).to contain_exactly(on_fact.id, on_gear.id)
        expect(audits.map { |audit| audit.changed_fields["source"] }).to contain_exactly(here, here, staged, staged)
        expect(AuditLog.where(reason: "sql_import:#{result.operation_id}").count).to eq(4) # no MemoryRelation update for them
      end
    end

    [ %w[pass pass], %w[pass agent], %w[pass operator], %w[agent operator], %w[operator operator] ].each do |staged, here|
      it "leaves the #{here} row as it is under the file's #{staged} one" do
        kc_assign!(fact, "retry policy", source: staged)
        script = sql_export(app)
        TopicAssignment.delete_all
        row = kc_assign!(fact, "retry policy", source: here)

        result = sql_import(script)

        expect(TopicAssignment.sole.attributes).to eq(row.reload.attributes)
        expect(sql_counts(result)).to include("topic_assignments/unchanged" => 1)
        expect(result.affected).to be_empty
        expect(import_audits(result)).to be_empty
      end
    end

    it "reads a variant's row here as the label's: unchanged under an equal origin, replaced by a stronger one" do
      variant("backoff", of: label("retry policy"))
      kc_assign!(fact, "backoff", source: "pass")
      kc_assign!(fact, "retry policy", source: "pass")
      kc_assign!(widget, "backoff", source: "pass")
      own = sql_export(app)
      expect(sql_counts(sql_import(own))).to include("topic_assignments/unchanged" => 2) # into its own source: nothing added
      expect(TopicAssignment.count).to eq(3)

      result = sql_import(resign(own.gsub("'pass', '20", "'operator', '20")))

      expect(carried).to match_array([ [ "SynthWidget", "retry policy", "operator" ], [ fact.content, "retry policy", "operator" ] ])
      expect(sql_counts(result)).to include("topic_assignments/replaced" => 2)
      expect(import_audits(result).pluck(:action).tally).to eq("delete" => 3, "create" => 2)
    end
  end

  it "skips the file's pass labels on a fact or an entity the pass here answered, never the operator's or an agent's" do
    failed = fs_observe!(gear, "SynthGear turns.")
    [ fact, widget, failed, gear ].each { |target| kc_assign!(target, "retry policy", source: "pass") }
    kc_assign!(fact, "resilience", source: "operator")
    kc_assign!(widget, "resilience", source: "agent")
    kc_assign!(widget, "tile layout", source: "pass")
    script = sql_export(app)
    clear_vocabulary!
    kc_assign!(widget, "tile layout", source: "pass")
    ConsolidationFact.create!(memory_observation: fact, content_sha: "0" * 64, classified_at: Time.current)
    ConsolidationEntity.create!(memory_entity: widget, content_sha: "0" * 64, classified_at: Time.current)
    ConsolidationFact.create!(memory_observation: failed, content_sha: "0" * 64, attempts: 2) # no answer yet
    ConsolidationEntity.create!(memory_entity: gear, content_sha: "0" * 64, attempts: 1)

    result = sql_import(script)

    expect(carried).to match_array([ [ fact.content, "resilience", "operator" ], [ "SynthWidget", "resilience", "agent" ], [ "SynthWidget", "tile layout", "pass" ],
                            [ failed.content, "retry policy", "pass" ], [ "SynthGear", "retry policy", "pass" ] ])
    expect(sql_counts(result)).to include("topic_assignments/new" => 4, "topic_assignments/skipped_pass" => 2, "topic_assignments/unchanged" => 1)
  end

  it "adds no theme whose assignments are all skipped" do
    kc_assign!(fact, "retry policy", source: "pass")
    script = sql_export(app)
    clear_vocabulary!
    ConsolidationFact.create!(memory_observation: fact, content_sha: "0" * 64, classified_at: Time.current)

    result = sql_import(script)

    expect(sql_counts(result)).to include("topic_assignments/skipped_pass" => 1).and(exclude("topic_labels/new"))
    expect(TopicLabel.exists?(key: "retry policy")).to be(false)
  end

  describe "the record" do
    it "writes a create audit row per new assignment, as the model writes it, and none of it on a dry run" do
      kc_assign!(fact, "retry policy", source: "pass")
      kc_assign!(widget, "retry policy", source: "operator").destroy!
      kc_assign!(widget, "resilience", source: "operator")
      own = AuditLog.where(auditable_type: "TopicAssignment").group_by(&:action).transform_values { |rows| rows.first.changed_fields.keys.sort }
      script = sql_export(app)
      clear_target!(app)
      counts = -> { [ TopicLabel, TopicAssignment, AuditLog, OperationProgress ].map(&:count) }
      before = counts.call

      dry = sql_import(script, dry_run: true)

      expect(counts.call).to eq(before)
      expect(sql_counts(dry)).to include("topic_labels/new" => 2, "topic_assignments/new" => 2)

      result = sql_import(script)

      audits = import_audits(result)
      expect(audits.pluck(:auditable_id, :action, :actor)).to match_array(TopicAssignment.ids.map { |id| [ id, "create", "sql_import" ] })
      expect(audits.map { |audit| audit.changed_fields.keys.sort }.uniq).to eq([ own.fetch("create") ])
      expect(own.fetch("delete")).to eq(own.fetch("create"))
      created = TopicAssignment.find_by!(source: "pass")
      expect(audits.find_by!(auditable_id: created.id).changed_fields)
        .to include("id" => created.id, "topic_label_id" => created.topic_label_id, "memory_observation_id" => created.memory_observation_id,
                    "memory_entity_id" => nil, "source" => "pass")
      expect(result.affected.map { |row| row["table"] }).not_to include("topic_assignments") # counted, not listed one by one
    end

    it "snapshots a replaced row as the model's own delete does" do
      kc_assign!(fact, "retry policy", source: "operator")
      script = sql_export(app)
      TopicAssignment.delete_all
      row = kc_assign!(fact, "retry policy", source: "pass").reload

      snapshot = import_audits(sql_import(script)).find_by!(action: "delete").changed_fields

      expect(snapshot.merge("created_at" => Time.find_zone("UTC").parse(snapshot["created_at"]))).to eq(row.attributes)
      TopicAssignment.sole.destroy!
      expect(snapshot.keys).to match_array(AuditLog.where(auditable_type: "TopicAssignment", action: "delete").order(:id).last.changed_fields.keys)
    end

    it "changes nothing the second time" do
      TopicLabelSeed.ensure!
      kc_assign!(fact, "testing", source: "pass")
      kc_assign!(fact, "retry policy", source: "agent")
      kc_assign!(widget, "resilience", source: "operator")
      script = sql_export(app)
      clear_target!(app)
      sql_import(script)
      rows = -> { [ TopicLabel.order(:id).map(&:attributes), TopicAssignment.order(:id).map(&:attributes) ] }
      before = rows.call

      second = sql_import(script)

      expect(rows.call).to eq(before)
      expect(sql_counts(second)).to eq("entities/unchanged" => 3, "observations/unchanged" => 1, "relations/unchanged" => 2, "topic_assignments/unchanged" => 3)
      expect(second.affected).to be_empty
      expect(AuditLog.where(reason: "sql_import:#{second.operation_id}")).to be_empty
    end
  end
end
