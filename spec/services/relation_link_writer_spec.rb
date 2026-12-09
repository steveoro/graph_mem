# frozen_string_literal: true

require "rails_helper"

# Dream State R3-3a, plan item 5: the mention rule writes the edges of confirmed verbs, once per run, in one
# undoable change set, with a review row only for a pair whose facts disagree.
RSpec.describe RelationLinkWriter do
  include ActiveJob::TestHelper

  let!(:project) { fs_project!("Synth Project") }
  let!(:service) { fs_member!(project, "SynthService", "Service") }
  let!(:issue) { fs_member!(project, "SynthIssue", "Issue") }
  let(:steps) { Array.new(3) { |index| fs_member!(project, "SynthStep#{index}", "Step") } }
  let(:operator) { FactSupersedeHelpers::OPERATOR_ACTOR }

  after { AppSettings.where(var: %w[relation_links_auto_apply relation_links_per_run]).delete_all }

  def new_run = CompactionRun.create!(status: "completed", phase: "relationship_discovery", stats: {}, started_at: Time.current)

  # Phase 5's counting of the holders' facts, then the finish job: the counting, the seed, the links.
  def dream!(holders = steps)
    @run = new_run
    links = RelationshipDiscoveryStrategy::MentionLinks.new
    scope = ProjectSubtree.resolve(project.id).entity_ids
    holders.each { |holder| RelationDiscoveryRun.record(@run, links.call(holder.id, scope_entity_ids: scope)) }
    RelationDiscoveryFinishJob.perform_now(@run.id)
    RelationDiscoveryRun.report_for(@run).data["links"]
  end

  # A finished report with these candidates ([holder, mentioned, fact, verb, shape]), for the write-time checks.
  def candidates!(candidates)
    RelationVerbSeed.ensure!
    run = new_run
    MaintenanceReport.create!(report_type: RelationDiscoveryRun::REPORT_TYPE,
                              data: { "source_ref" => run.id, "finished_at" => Time.current.iso8601, "candidates" => candidates })
    described_class.call(run)
  end

  def added(step, target = service) = [ step.id, target.id, fs_observe!(step, "Added #{target.name}.").id, "add", "knowledge_code" ]
  def mention_rows = MaintenanceReportRow.where(kind: "relationship_proposal").select { |row| row.payload["rule"] == "mention" }

  it "with the switch off, reads the reverts and writes nothing" do
    steps.each { |step| fs_observe!(step, "Added SynthService to cache the lookups.") }

    links = dream!

    expect(links).to include("auto_apply" => false, "reverts" => include("applied" => 0, "reverted" => 0))
    expect(links).not_to have_key("written")
    expect(MemoryRelation.where(relation_type: "implements")).to be_empty
    expect(ChangeSet.where(kind: "dream.relation_links")).to be_empty
    expect(RelationLinkDigest.line).to be_nil
  end

  it "with the switch on, writes one edge per pair the mapping's way, in one undoable change set, once per run" do
    AppSettings.relation_links_auto_apply = true
    steps.first(2).each { |step| fs_observe!(step, "Added SynthService to cache the lookups.") }
    fix = fs_observe!(steps.last, "Fixed SynthIssue by retrying the lookups.")

    links = dream!

    set = ChangeSet.find_by!(kind: "dream.relation_links")
    expect(links).to include("auto_apply" => true, "written" => { "add|knowledge_code" => 2, "fix|knowledge_issue" => 1 },
                             "change_set" => set.uuid, "exceptions" => 0)
    expect(set).to have_attributes(actor: "compaction:#{@run.id}", summary: "3 relation links: add 2, fix 1")
    added_edges = MemoryRelation.where(relation_type: "implements").order(:id)
    expect(added_edges.map { |edge| [ edge.from_entity_id, edge.to_entity_id ] }).to eq(steps.first(2).map { |step| [ service.id, step.id ] })
    solved = MemoryRelation.find_by!(relation_type: "solves")
    expect([ solved.from_entity_id, solved.to_entity_id ]).to eq([ steps.last.id, issue.id ])
    expect(solved.properties).to include("source" => "relation_discovery", "verb" => "fix", "shape" => "knowledge_issue",
                                         "observation_id" => fix.id, "run_id" => @run.id)
    expect(RelationLinkDigest.line).to include(summary: "3 relation links: add 2, fix 1", uuid: set.uuid, undone: false)
    expect(RelationLinkDigest.links.map { |link| [ link.verb, link.fact&.id ] }).to include([ "fix", fix.id ])

    expect { described_class.call(@run) }.not_to(change { MemoryRelation.count })

    expect(ChangeSetUndo.call(set.uuid, actor: operator)).to be_ok
    expect(MemoryRelation.where(relation_type: %w[implements solves])).to be_empty
    expect(RelationLinkDigest.line).to include(undone: true)
    later = dream!
    expect(later).to include("reverts" => include("applied" => 3, "reverted" => 3, "suppressed" => 3),
                             "written" => {}, "skips" => { "suppressed" => 3 })
    expect(MemoryRelation.where(relation_type: %w[implements solves])).to be_empty
  end

  it "queues one exception row for a pair whose facts give two edges, keyed by the pair, and writes no edge for it" do
    AppSettings.relation_links_auto_apply = true
    step = steps.first
    fs_observe!(step, "Added SynthService to cache the lookups.")
    refactor = fs_observe!(step, "Refactored SynthService to read from the cache.")

    links = dream!([ step ])

    expect(links).to include("exceptions" => 1, "written" => {})
    row = mention_rows.sole
    expect(row.signature).to eq("relation_link|#{[ step.id, service.id ].minmax.join('|')}")
    expect(row.payload).to include("rule" => "mention", "confidence_band" => "medium", "relation_type" => "implements")
    expect(row.payload["evidence"]["mappings"].map { |m| [ m["verb"], m["relation_type"], m["from_entity_id"], m["to_entity_id"] ] })
      .to contain_exactly([ "add", "implements", service.id, step.id ], [ "refactor", "modifies", step.id, service.id ])
    expect(MemoryRelation.where(relation_type: %w[implements modifies])).to be_empty

    expect(CompactionReviewApplier.preview(row, relation_type: "modifies")[:effects]).to eq([ "Creates 'SynthStep0' modifies 'SynthService'" ])
    expect(CompactionReviewApplier.preview(row)[:effects]).to eq([ "Creates 'SynthService' implements 'SynthStep0'" ])
    expect(ReviewPolicies::DanglingCheck.reason(row)).to be_nil

    expect(CompactionReviewService.apply(row.row_uuid, { relation_type: "modifies" })).to include(success: true)
    edge = MemoryRelation.find_by!(relation_type: "modifies")
    expect([ edge.from_entity_id, edge.to_entity_id ]).to eq([ step.id, service.id ])
    expect(refactor.reload).to be_present
  end

  describe "a pair whose readings share a type and differ only in direction (a mutual need)" do
    let!(:task_a) { fs_member!(project, "SynthTaskA", "Task") }
    let!(:task_b) { fs_member!(project, "SynthTaskB", "Task") }
    let(:depends) { MemoryRelation.where(relation_type: "depends_on", from_entity_id: [ task_a.id, task_b.id ], to_entity_id: [ task_a.id, task_b.id ]) }

    def mutual_need_row
      AppSettings.relation_links_auto_apply = true
      fs_observe!(task_a, "Needs SynthTaskB first.")
      fs_observe!(task_b, "Requires SynthTaskA first.")
      expect(dream!([ task_a, task_b ])).to include("exceptions" => 1, "written" => {})
      mention_rows.sole
    end

    it "queues one row with both readings, the first as its default" do
      row = mutual_need_row

      expect(row.payload["evidence"]["mappings"].map { |m| [ m["verb"], m["relation_type"], m["from_entity_id"], m["to_entity_id"] ] })
        .to eq([ [ "need", "depends_on", task_a.id, task_b.id ], [ "require", "depends_on", task_b.id, task_a.id ] ])
      expect(row.payload).to include("from_entity_id" => task_a.id, "to_entity_id" => task_b.id, "relation_type" => "depends_on")
      expect(depends).to be_empty
    end

    it "writes B→A through the applier (the MCP path) given the swapped ends" do
      row = mutual_need_row
      swapped = { relation_type: "depends_on", from_id: task_b.id, to_id: task_a.id }

      expect(CompactionReviewApplier.preview(row, swapped)[:effects]).to eq([ "Creates 'SynthTaskB' depends_on 'SynthTaskA'" ])
      expect(CompactionReviewService.apply(row.row_uuid, swapped)).to include(success: true)
      expect(depends.pluck(:from_entity_id, :to_entity_id)).to eq([ [ task_b.id, task_a.id ] ])
    end

    it "writes A→B, the first reading, given the type alone" do
      row = mutual_need_row

      expect(CompactionReviewService.apply(row.row_uuid, { relation_type: "depends_on" })).to include(success: true)
      expect(depends.pluck(:from_entity_id, :to_entity_id)).to eq([ [ task_a.id, task_b.id ] ])
    end
  end

  it "never auto-applies a mention row, dismisses it once any edge links the pair, and a Dismiss keeps the pair unlinked" do
    AppSettings.relation_links_auto_apply = true
    step = steps.first
    fs_observe!(step, "Added SynthService to cache the lookups.")
    fs_observe!(step, "Refactored SynthService to read from the cache.")
    dream!([ step ])
    row = mention_rows.sole
    row.update!(confidence: 1.0, payload: row.payload.merge("confidence_band" => "high"))

    expect(ReviewPolicies::AutoApplyRelationships.new.send(:eligible)).not_to include(row)

    linked = MemoryRelation.create!(from_entity: step, to_entity: service, relation_type: "depends_on")
    expect(ReviewPolicies::DanglingCheck.reason(row)).to eq("an edge links the two")
    linked.destroy!

    expect(CompactionReviewService.dismiss(row.row_uuid, reason: "neither")).to include(success: true)
    later = candidates!([ [ step.id, service.id, fs_observe!(step, "Added SynthService again.").id, "add", "knowledge_code" ] ])
    expect(later).to include("written" => {}, "skips" => { "suppressed" => 1 })
    expect(mention_rows.count).to eq(1)
  end

  it "checks again at write time: the fact gone, a linked pair either way or ended, a suppressed pair, a refused type" do
    AppSettings.relation_links_auto_apply = true
    gone_fact, ended, reverse, suppressed, kept = Array.new(5) { |index| fs_member!(project, "SynthTask#{index}", "Task") }
    rows = [ added(gone_fact), added(ended), added(reverse), added(suppressed), added(kept) ]
    MemoryObservation.find(rows[0][2]).destroy!
    RelationLifecycle.end!(MemoryRelation.create!(from_entity: service, to_entity: ended, relation_type: "depends_on"), reason: "Old.")
    MemoryRelation.create!(from_entity: reverse, to_entity: service, relation_type: "depends_on")
    MaintenanceReportSuppression.replace!(report_type: "compaction_review", signature: RelationshipDiscoveryStrategy::MentionLinks.pair_key(suppressed.id, service.id),
                                          kind: "relationship_proposal", reason: "synthetic", source: "dismissed")
    RelationVerbSeed.ensure!
    RelationVerb.create!(verb: "own", shape: "knowledge_code", status: "confirmed", relation_type: "implements", direction: "from")
                .update_columns(relation_type: "part_of")
    rows << [ kept.id, issue.id, fs_observe!(kept, "Owns SynthIssue.").id, "own", "knowledge_code" ]

    links = candidates!(rows)

    expect(links).to include("written" => { "add|knowledge_code" => 1 },
                             "skips" => { "gone" => 1, "linked" => 2, "suppressed" => 1, "refused_type" => 1 })
    expect(MemoryRelation.where(relation_type: "implements").pluck(:to_entity_id)).to eq([ kept.id ])
    expect(MemoryRelation.where(relation_type: "part_of", from_entity_id: kept.id, to_entity_id: issue.id)).to be_empty
  end

  it "stops at the caps per verb, per mentioned entity and per run, and the next run finds the rest" do
    AppSettings.relation_links_auto_apply = true
    stub_const("#{described_class}::PER_VERB", 3)
    stub_const("#{described_class}::PER_ENTITY", 2)
    services = Array.new(2) { |index| fs_member!(project, "SynthWorker#{index}", "Service") }
    tasks = Array.new(4) { |index| fs_member!(project, "SynthTask#{index}", "Task") }
    rows = tasks.first(3).map { |task| added(task, services[0]) } + [ added(tasks[3], services[1]) ]

    expect(candidates!(rows)).to include("written" => { "add|knowledge_code" => 3 }, "capped" => { "entity" => 1 })

    AppSettings.relation_links_per_run = 1
    more = Array.new(4) { |index| fs_member!(project, "SynthTaskMore#{index}", "Task") }
                .map { |task| added(task, fs_member!(project, "SynthWorkerFor#{task.id}", "Service")) }
    expect(candidates!(rows + more)).to include("written" => { "add|knowledge_code" => 1 }, "capped" => { "run" => 4 }, "skips" => { "linked" => 3 })

    AppSettings.relation_links_per_run = 100
    expect(candidates!(rows + more)).to include("written" => { "add|knowledge_code" => 3 }, "capped" => { "verb" => 1 })
    expect(candidates!(rows + more)).to include("written" => { "add|knowledge_code" => 1 }, "capped" => {})
  end

  it "leaves a mention row alone when a scan reconciles its two entities" do
    AppSettings.relation_links_auto_apply = true
    step = steps.first
    fs_observe!(step, "Added SynthService to cache the lookups.")
    fs_observe!(step, "Refactored SynthService to read from the cache.")
    dream!([ step ])
    plain = CompactionReviewService.seed_report(report_type: "compaction_review", source: "compaction_run",
                                                items: [ { kind: "relationship_proposal", from_entity_id: step.id, to_entity_id: service.id,
                                                           relation_type: "depends_on", confidence_band: "low", score: 0.2 } ]).sole
    scanner = ProjectScanner.new(project_root: Rails.root.join("tmp").to_s, project_name: project.name)
    scanner.instance_variable_set(:@entities_by_path, { "a.rb" => step, "b.rb" => service })
    scanner.instance_variable_set(:@project_entity, project)
    scanner.instance_variable_set(:@dismissed_compaction_items, 0)

    scanner.send(:dismiss_conflicting_compaction_reviews)

    expect(plain.reload.status).to eq("dismissed")
    expect(mention_rows.sole.reload.status).to eq("active")
  end
end
