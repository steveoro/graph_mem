# frozen_string_literal: true

require "rails_helper"

# Relation lifecycle plan, item 7 and answer 6: off by default; ends a Project's depends_on from its
# relation_review row only when the fact names the entity as what was removed (the allow rule), the
# fact doesn't also name it as the replacement (the block list), no newer fact of the project says it
# is used (a newer use fact wins), and nobody reactivated the relation in the last 90 days (a revert
# sticks). A part_of row stays for the operator.
RSpec.describe ReviewPolicies::AutoApplyRelationReview do
  let(:operator) { "operator:synth@127.0.0.1" }
  let!(:project) { fs_project!("SynthApp") }
  let!(:library) { MemoryEntity.create!(name: "SynthLib", entity_type: "Gem") }
  let!(:uses) { MemoryRelation.create!(from_entity: project, to_entity: library, relation_type: "depends_on") }

  after { AppSettings.where(var: "enable_auto_apply_relation_review").delete_all }

  def enable! = AppSettings.enable_auto_apply_relation_review = true

  def seed(fact, relation = uses)
    item = CompactionReviewApplier::RelationReview.item(MemoryRelation.includes(:from_entity, :to_entity).find(relation.id), fact)
    CompactionReviewService.seed_report(report_type: "compaction_review", source: "test", items: [ item ]).sole
  end

  def run = described_class.new.call

  # The removal pass of phase dependency_edges, as a dream-state run queues the rows.
  def removal_pass
    run = CompactionRun.create!(status: "running", phase: "dependency_edges", stats: {}, started_at: Time.current)
    DreamStateCompactor.new(run: run).process_batch!
  ensure
    CompactionRun.delete_all
  end

  it "is off by default and registered with the runner after the retype policy" do
    row = seed(fs_observe!(project, "SynthApp removed SynthLib."))

    expect(AppSettings.review_policy_enabled?(:auto_apply_relation_review)).to be(false)
    expect(ReviewPolicyRunner::POLICIES.last(2)).to eq([ ReviewPolicies::AutoApplyRelationRetype, described_class ])
    expect(run).to include("disabled" => true)
    expect(ReviewPolicyRunner.call(trigger: "test")["policies"]).to include("auto_apply_relation_review" => include("disabled" => true))
    expect(uses.reload).to be_active
    expect(row.reload.status).to eq("active")
  end

  it "lists its rules and the replacement markers in its help text" do
    help = I18n.t("system.settings.review_policies.policies.auto_apply_relation_review")

    expect(help).to start_with("Off by default.")
    described_class::REPLACEMENT_MARKERS.each { |marker| expect(help).to include(%("#{marker}")) }
    expect(help).to include("90 days", "part_of", "Undo the run")
  end

  it "ends the relation when the fact names the entity as what was removed, in a policy change set that Undo reverses" do
    enable!
    fact = fs_observe!(project, "SynthApp removed the SynthLib gem.")
    row = seed(fact)

    stats = run

    expect(stats).to include("acted" => 1, "skipped" => 0, "refused" => 0, "busy" => 0)
    expect(uses.reload).to have_attributes(status: "ended", ended_reason: "removal fact ##{fact.id} on 'SynthApp': SynthApp removed the SynthLib gem.")
    expect(row.reload.status).to eq("approved")
    set = ChangeSet.find_by!(uuid: stats["change_sets"].sole)
    expect(set.kind).to eq("policy.auto_apply_relation_review")
    expect(set.audit_logs.where(auditable_type: "MemoryRelation").pluck(:actor).uniq).to eq([ "policy:auto_apply_relation_review" ])

    expect(ChangeSetUndo.call(set.uuid, actor: operator)).to be_ok
    expect(uses.reload).to be_active
  end

  describe "rule 1: the allow rule" do
    it "ends the relation for every wording that names the entity as the removal's object" do
      enable!
      [ "SynthApp removed SynthLib.", "SynthApp dropped the SynthLib gem.", "SynthApp migrated away from the old SynthLib.",
        "SynthApp replaced SynthLib with SynthParser.", "SynthApp removed SynthLib from the Gemfile." ].each do |text|
        fact = fs_observe!(project, text)
        row = seed(fact)

        expect(run).to include("acted" => 1, "skipped" => 0), text
        expect(uses.reload).to be_ended, text
        RelationLifecycle.reactivate!(uses)
        AuditLog.where(auditable_type: "MemoryRelation").delete_all # the reactivation here is the spec's, not a revert
        [ row, fact ].each(&:destroy!)
      end
    end

    it "leaves the row when the entity isn't what was removed" do
      enable!
      [ "SynthApp migrated away from OldLib to SynthLib.", "SynthApp switched away from OldLib to SynthLib.",
        "SynthApp dropped OldLib for SynthLib.", "SynthApp removed OldLib; SynthLib handles parsing now.",
        "SynthLib was removed.", "SynthApp removed SynthLib's wrapper.", "SynthApp dropped the SynthLib adapter.",
        "SynthApp removed SynthLib from the test helpers." ].each do |text|
        fact = fs_observe!(project, text)
        row = seed(fact)

        expect(run).to include("acted" => 0, "skipped" => 1), text
        expect(uses.reload).to be_active, text
        expect(row.reload.status).to eq("active"), text
        [ row, fact ].each(&:destroy!)
      end
    end
  end

  describe "rule 2: the block list" do
    it "leaves the row when the fact also names the entity as the replacement" do
      enable!
      [ "SynthApp removed the SynthLib gem and switched to SynthLib 3.", "SynthApp removed the SynthLib gem and migrated to SynthLib 3.",
        "SynthApp removed the SynthLib gem, then moved to the SynthLib 3 gem.", "SynthApp removed the SynthLib gem and upgraded to SynthLib 3.",
        "SynthApp removed the SynthLib gem in favour of SynthLib 3.", "SynthApp removed the SynthLib gem in favor of SynthLib 3.",
        "SynthApp removed the SynthLib gem; it replaced the shim with SynthLib 3.",
        "SynthApp removed the SynthLib gem; it replaced the shim by SynthLib 3." ].each do |text|
        fact = fs_observe!(project, text)
        row = seed(fact)

        expect(described_class.named_as_replacement?(text, library)).to be(true), text
        expect(run).to include("acted" => 0, "skipped" => 1), text
        expect(uses.reload).to be_active, text
        [ row, fact ].each(&:destroy!)
      end
    end
  end

  describe "rule 3: a newer use fact wins" do
    it "leaves the row when a newer fact of the project says the entity is used, and not when it is older" do
      enable!
      older_use = fs_observe!(project, "SynthApp uses SynthLib for parsing.", valid_from: Time.utc(2026, 1, 1))
      fact = fs_observe!(project, "SynthApp removed SynthLib.", valid_from: Time.utc(2026, 3, 31))
      member = fs_member!(project, "SynthFeeds")
      fs_observe!(member, "SynthFeeds went back to SynthLib 3 and uses it for parsing.")
      row = seed(fact)

      expect(run).to include("acted" => 0, "skipped" => 1)
      expect(uses.reload).to be_active

      MemoryObservation.where(memory_entity_id: member.id).delete_all
      expect(run).to include("acted" => 1)
      expect(uses.reload).to be_ended
      expect(older_use.reload).to be_active
      expect(row.reload.status).to eq("approved")
    end

    it "orders two dated facts by their valid_from, and doesn't count a newer fact that also says it was removed" do
      enable!
      fact = fs_observe!(project, "SynthApp removed SynthLib.", valid_from: Time.utc(2026, 3, 31))
      fs_observe!(project, "SynthApp used SynthLib until March.", valid_from: Time.utc(2026, 2, 1)) # written later, held earlier
      fs_observe!(project, "SynthApp used SynthLib, then removed it.")
      seed(fact)

      expect(run).to include("acted" => 1)
    end

    it "doesn't count a newer fact that only mentions the entity, with no use phrase" do
      enable!
      seed(fs_observe!(project, "SynthApp removed SynthLib."))
      fs_observe!(project, "SynthLib's changelog mentions a new tokenizer.")

      expect(run).to include("acted" => 1)
      expect(uses.reload).to be_ended
    end

    it "reads the rules again on the live row before applying: a use fact written meanwhile wins" do
      enable!
      seed(fs_observe!(project, "SynthApp removed SynthLib."))
      policy = described_class.new
      allow(policy).to receive(:candidates).and_wrap_original do |original|
        original.call.tap { fs_observe!(project, "SynthApp uses SynthLib again for parsing.") }
      end

      expect(policy.call).to include("acted" => 0, "skipped" => 1)
      expect(uses.reload).to be_active
    end

    it "counts a capped read of the project's facts as a use fact (fail closed)" do
      enable!
      stub_const("DependencyEvidence::SCAN_LIMIT", 2)
      fact = fs_observe!(project, "SynthApp removed SynthLib.")
      fs_observe!(project, "SynthLib had a changelog.")
      seed(fact)

      expect(run).to include("acted" => 0, "skipped" => 1)
      expect(uses.reload).to be_active
    end
  end

  describe "rule 4: a revert sticks" do
    it "leaves the row re-queued after its run was undone" do
      enable!
      fact = fs_observe!(project, "SynthApp removed SynthLib.")
      row = seed(fact)
      set = ChangeSet.find_by!(uuid: run["change_sets"].sole)
      expect(uses.reload).to be_ended

      expect(ChangeSetUndo.call(set.uuid, actor: operator)).to be_ok
      removal_pass

      expect(MaintenanceReportRow.where(kind: "relation_review").active.sole).to eq(row)
      expect(run).to include("acted" => 0, "skipped" => 1)
      expect(uses.reload).to be_active
      expect(row.reload.status).to eq("active")
    end

    it "leaves the row when an agent re-added an edge the operator ended by hand" do
      enable!
      Current.set(actor: operator) { ChangeSet.record(kind: "explore.relation_end") { RelationLifecycle.end!(uses, reason: "SynthLib is gone") } }
      Current.set(actor: "mcp:synth-agent") do
        GraphWriteService.execute_one("create_relation", { from_entity_id: project.id, to_entity_id: library.id, relation_type: "depends_on" })
      end
      expect(uses.reload).to be_active
      fs_observe!(project, "SynthApp removed SynthLib.")

      removal_pass

      row = MaintenanceReportRow.where(kind: "relation_review").active.sole
      expect(run).to include("acted" => 0, "skipped" => 1)
      expect(uses.reload).to be_active
      expect(row.reload.status).to eq("active")
    end

    it "ends an edge whose only reactivation is older than 90 days, or that was never reactivated" do
      enable!
      RelationLifecycle.end!(uses, reason: "SynthLib is gone")
      RelationLifecycle.reactivate!(uses)
      AuditLog.where(auditable_type: "MemoryRelation", auditable_id: uses.id).update_all(created_at: 91.days.ago)
      other = MemoryEntity.create!(name: "SynthCodec", entity_type: "Gem")
      never = MemoryRelation.create!(from_entity: project, to_entity: other, relation_type: "depends_on")
      seed(fs_observe!(project, "SynthApp removed SynthLib."))
      seed(fs_observe!(project, "SynthApp dropped SynthCodec."), never)

      expect(run).to include("acted" => 2, "skipped" => 0)
      expect([ uses.reload, never.reload ]).to all(be_ended)
    end
  end

  it "never applies a part_of row: it stays for the operator" do
    enable!
    tool = fs_member!(project, "SynthCli", "Tool")
    part_of = MemoryRelation.find_by!(from_entity_id: tool.id, relation_type: "part_of")
    row = seed(fs_observe!(project, "SynthApp removed SynthCli."), part_of)

    expect(run).to include("acted" => 0, "refused" => 0, "skipped" => 0) # not even a candidate
    expect(part_of.reload).to be_present
    expect(tool.reload.project_id).to eq(project.id)
    expect(row.reload.status).to eq("active")
  end

  it "applies at most PER_RUN rows per run" do
    enable!
    stub_const("#{described_class}::PER_RUN", 1)
    other = MemoryEntity.create!(name: "SynthCodec", entity_type: "Gem")
    second = MemoryRelation.create!(from_entity: project, to_entity: other, relation_type: "depends_on")
    seed(fs_observe!(project, "SynthApp removed SynthLib."))
    seed(fs_observe!(project, "SynthApp dropped SynthCodec."), second)

    expect(run).to include("acted" => 1)
    expect([ uses.reload, second.reload ].count(&:ended?)).to eq(1)
  end

  it "counts a busy membership lock as busy and ends the step for the run" do
    enable!
    row = seed(fs_observe!(project, "SynthApp removed SynthLib."))
    allow(ProjectMembership).to receive(:with_membership_lock).and_raise(ProjectMembership::LockTimeout, "membership lock busy")

    expect(run).to include("acted" => 0, "busy" => 1)
    expect(uses.reload).to be_active
    expect(row.reload.status).to eq("active")
  end
end
