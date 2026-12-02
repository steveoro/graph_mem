# Plan: Dream State R3, relations from mentions

> Status: draft, 2026-12-02, written on `main` at 1.97.0 (`8da09929`). It plans the Dream State plan's R3
> ([`dream-state-semantics-plan.md`](dream-state-semantics-plan.md), "R3"), narrowed to the candidate rule that
> answers Steve's question about project scans, and places the other three (item 9). **Revised the same day with
> Steve's redesign** (see "Answers"): no review row per edge, but verbs learned from counts, one confirmation per
> verb, edges written automatically during idle time and suspended by their reverts, and an idle trigger for the
> scheduled run. Three PRs, released together as **1.99.0**, after the vector search plan's 1.98.0 train. The
> open questions are at the end. File:line references are to `8da09929`; each kickoff rechecks them.

## Context

Steve asked whether a project scan of a repository would add knowledge or noise. His point: "The 'plus' that
makes a sibling node more meaningful for a knowledge graph is its own relations with the rest of the graph."
A Task, or a Step's fact, that describes how `SynthService` was built should end up related to the
`SynthService` entity a scan finds. If nothing links the scanned code to the knowledge already in the graph
(tasks, issues, steps, features, decisions), the scanned facts are noise to him.

With synthetic names: SynthApp's Task SynthTask has a Step, SynthStep, whose fact says "Added SynthService to
cache the lookups." A scan of SynthApp writes `SynthService` from `app/services/synth_service.rb`, with its
"Defined at" fact and its code edges. Nothing relates SynthStep to it, and a traversal from `SynthService`
never reaches the step that says why it exists.

**R3's goal:** when a fact on one entity names another entity of its project and nothing links the two, write
the edge, typed from the fact's wording. **The operator reviews by exception, not per edge** (Steve, 2026-12-02):
the rule learns which wording means which relation from what it counts, asks the operator once per verb, writes
the edges by itself while the machine is idle, and stops a verb whose edges people keep removing.

Decisions this plan builds on: measure first (Dream State Decision 4); a new rule doesn't act before its output
is shown to be right (the R3 sketch's shadow, here: counting before confirmation, and reverts after it);
unattended writers never reactivate an ended edge (R2, [`done/relation-lifecycle-plan.md`](done/relation-lifecycle-plan.md),
item 5) and "a revert sticks" (R2, item 7, rule 4).

### What the code does today

1. **A scan reuses an entity by its name, whatever its type.** A name is unique in a project scope whatever its
   type or case (`UNIQUE KEY (project_scope, name)`, `db/structure.sql:230`; `memory_entity.rb:24`). The scan's
   model pass looks the name up in the project (then, for a dependency-like item, globally), keeps the stored
   type and only counts a mismatch (`project_scanner.rb:469-479`). The code map does the same and turns only a
   stored Class or Module into the map's role type (`skeleton_writer.rb:98-126`). So an agent's `SynthService`
   typed `CodeItem` becomes the code map's entity, still a `CodeItem`, with the code facts and edges. What the
   scan doesn't match is the same thing under another name: an agent's File named `app/services/synth_service.rb`
   stays a second node next to `SynthService`. Dream state merges only same-type entities
   (`entity_merge_evidence.rb:34`).
2. **Libraries (R1b).** An item of a dependency-like type resolves to a global namesake of a dependency-like
   type, and the scan adds `Project depends_on` it (`project_scanner/global_dependencies.rb:51-74`).
3. **Code edges and containment.** The code map writes code-to-code edges (inherits, belongs_to, has_many,
   has_one, mixes_in, routes_to, and a view's `relates_to` its controller: `rails_code_map/edges.rb:4-21`,
   `skeleton_writer.rb:174-193`); every scanned entity without a parent gets `part_of` the root
   (`skeleton_writer.rb:138-142`, `project_scanner/containment.rb:27-41`). Nothing a scan writes points at a
   Task, a Step or an Issue: scanned code is a well-connected island beside the knowledge.
4. **Keyword paths.** `FactKeywords` gives each fact a path: the root's name, the holder's name, then each
   project entity the text mentions, in order (`fact_keywords.rb:3-15`, `fact_keywords/term_index.rb:48-67`). A
   term is an entity's name or an alias (`entity_terms.rb`), compared without case, spaces, `_` and `-`, a
   plural matching its singular; a term several entities share is left out. Global entities are in no
   project's index (`term_index.rb:85-91`). The path is deterministic and never a relation. It is read for
   fact pairing (`fact_keywords/relatedness.rb`, the contradiction and supersede candidates), as R1b's and
   R1c's evidence (`dependency_evidence.rb`, `removal_evidence.rb`), and shown as "Mentions:" in Explore's
   entity panel (`app/views/entities/_observation.html.haml:16-20`) and on Review cards
   (`review/kinds/_keyword_path.html.haml`). It is computed when a fact is written or its text or entity changes
   (`memory_observation.rb:78-79`), never when a new entity appears; `graph_mem:fact_keywords:refresh` recomputes
   them (`lib/tasks/fact_keywords.rake:9-22`). A scan computes the paths of the facts it writes
   (`project_scanner/fact_dedupe.rb:105-112`), not those of the project's older facts.
5. **Discovery.** Phase 5, `relationship_discovery`, visits every non-Project entity
   (`compaction_traversal.rb:67-69`) within its project subtree (`dream_state_compactor.rb:184-193`), with two
   review-only rules in `RelationshipDiscoveryStrategy`: issue/solution (`solves`,
   `relationship_discovery_strategy.rb:66-95`, `:121-147`) and named dependency (`depends_on`, a fact containing
   "depend" that contains a project entity's name as a substring, `:97-119`, `:149-163`). Neither reads keyword
   paths. Their rows are `relationship_proposal`s (`:165-197`), of a type in `ALLOWED_RELATION_TYPES` (`:6`), which
   lacks `implements` and `caused_by`; the Review card's type select offers that list
   (`review/kinds/_relationship_proposal.html.haml:8`). `AutoApplyRelationships` (off by default,
   `app_settings.rb:121-122`) applies high-band rows (`review_policies/auto_apply_relationships.rb:11-19`).
6. **The relation vocabulary.** The canonical types are a code constant, `GraphVocabulary::RELATION_TYPES`
   (`graph_vocabulary.rb:60-95`), which also fills `graph_write`'s schema examples (`graph_write_tool.rb:60`), so
   `tools/list` shows it. The operator's choices live in `relation_type_mappings`: a variant mapped to a code
   type, or an *accepted* novel type stored as a row mapping it to itself (`relation_type_decision.rb:1-20`); a
   mapping's target must be a code type (`:39`). Several writers check the code constant directly: the review
   applier (`compaction_review_applier.rb:143`), Explore's add relation (`explore_edits/relations.rb:21`) and the
   Relation types page (`system/relation_types_controller.rb:22`).
7. **The first scan of a project that holds knowledge.** Scan validation (on by default, `app_settings.rb:85`)
   covers every entity of the project's `part_of` subtree but the root and those the scan created
   (`project_scan_validator/scope.rb:17-21`). A manual fact that names neither its entity nor the project gets a
   `move_observation` row when it names another entity, else a `delete_observation` row
   (`project_scan_validator.rb:208-253`, `:290-314`); an outgoing usage edge (`depends_on`, `implements`, …,
   `:18-26`) whose target the scanned files don't name gets a `delete_relation` row (`:363-388`). So the first
   scan would propose moving SynthStep's "Added SynthService …" onto `SynthService`. No scan has run on
   production yet.
8. **When the maintenance jobs run.** "Run all scheduled jobs now" (`ScheduledRunJob`) runs every job of this
   environment's `config/recurring.yml` section once, in `ScheduledRun::ORDER` (`scheduled_run.rb:1-19`): the
   backup, garbage collection, compaction, the embedding backfill, keyword paths, the stale scan, the review
   policies and the cleanups. In production each also has a fixed time (compaction at 3:00,
   `config/recurring.yml:42-45`). `ScheduledRunCatchUpJob` (every 15 minutes, `:86-89`) starts the run 20 minutes
   after boot when nothing started since the last 3:00 slot, whatever the machine is doing
   (`scheduled_run_catch_up_job.rb:19-26`, `:33`, `:72-79`). While it runs, compaction pauses when an MCP tool
   writes (`ToolMutationPolicy::COMPACTION_VALVE_TOOLS`, `tool_mutation_policy.rb:7`); the other steps don't. Every
   MCP tool call writes a `tool_invocations` row (`application_tool.rb:141`, `tool_telemetry.rb:15-26`), indexed by
   time (`db/structure.sql:425`). An operator's session keeps its last request time in the session cookie
   (`session_authentication.rb:68-76`), which no job can read, and the Background jobs page polls every 30 seconds
   while open (`live_refresh_controller.js`).

### Where the brief differed from the code

- *"A scan reuses an entity only on an exact name and canonical type match (`ImportEntityResolver`); the same
  name with another type makes a second node."* Not for the project scan and its code map (item 1): the unique
  key forbids two same-named entities in one project. The name-and-type lookup
  (`import_entity_resolver.rb:78-84`) is the JSON import engine's (`graphify:import`, `rails_ast:import`) and
  Graphify's. There a same-named node of another, non-code type fails to be created inside the project (the
  error is logged and the node skipped, `import_execution_strategy/entity_writes.rb:173-195`) or lands in the
  global scope when it isn't contained. Only the guided scan (`ProjectScanSkill`) makes a second node, named
  "SynthService (Service)" (`project_scan_skill.rb:378-392`).
- Keyword paths are also read as R1b's and R1c's evidence and shown on Review cards, not only for pairing and
  in Explore (item 4).
- The 58-pair breakdown below lists 46 pairs; the other 12 are listed at the kickoff.
- The catch-up run starts after boot only when the last 3:00 slot was missed, 20 minutes after the supervisor
  started (item 8): "whatever the activity" is right, "after every boot" is not.
- Found on the way, not in the brief: the validation rows of item 7; `implements` and `caused_by` missing from
  `ALLOWED_RELATION_TYPES`; the named-dependency rule matching names by substring rather than by path;
  `AutoApplyRelationships` applying any high-band proposal; and mapping targets limited to the code vocabulary.

## Measurements (production, 2026-12-02, counts only)

Taken by the lead on production on 2026-12-02, on 1.97.0, read-only.

| What | Count |
|---|---|
| Entities / active facts | 506 / 3,733 |
| Facts with a computed keyword path | all |
| Facts whose path names another entity of their project | **146** |
| Distinct (holder, mentioned) pairs | 96 |
| ... sharing an active edge, either direction | 38 |
| ... with no edge | **58** (40 holders, 35 mentioned entities) |
| No-edge pairs, holder → mentioned type | Step→CodeItem 10, Step→Task 7, Task→ViewModel 6, Framework→Framework 5, Step→ViewModel 3, DatabaseEntity→DatabaseEntity 3, CodeComponent→CodeItem 2, Issue→CodeItem 2, Component→Component 2; TaskList→Issue, PossibleSolution→Issue, Task→Service, Task→Feature, Step→Feature, Model→Feature 1 each (46 of the 58) |
| `relationship_proposal` rows, approved / dismissed | `solves` 58 / 26; `relates_to` 0 / 143 (rule dropped); `depends_on` 1 / 1 |
| Entity types, top | Task 95, Issue 82, PossibleSolution 72, Step 36, Feature 31, DatabaseEntity 16, File 13, Framework 13, BestPractice 13, Component 13, Project 12, CodeItem 12 |
| Project scans ever run | 0 |

What they say:

- **Facts rarely name an entity of their project: 146 of 3,733 (4%).** Part of the gap may be stale paths (a fact
  written before the entity it names; counted before the kickoff), the rest is wording: most knowledge facts
  don't use an entity's name.
- **When a fact does, agents link the two 40% of the time** (38 of 96).
- **The gap today is small, and mostly knowledge to code.** Of the 46 listed no-edge pairs, 34 have a Task,
  Step, Issue, PossibleSolution, TaskList or Feature at one end: 22 from such a holder to a code-like node
  (CodeItem, ViewModel, Service), which is Steve's case, 1 the other way (Model→Feature) and 11 between two
  knowledge items. The other 12 are code to code (Framework, DatabaseEntity, CodeComponent, Component), which
  the code map and the named-dependency rule cover.
- **The rule's real input appears only after a scan.** This repository has 459 Ruby files under `app/` and
  `lib/` and 137 files under `app/views`. A scan of graph_mem writes about one code entity per Ruby file and
  view, each with a short-name alias and a path alias, and every older Task or Step fact that names one starts
  to mention it once its path is computed again. So the rule is sized after a scan, on a copy ("Measure before
  the kickoff").
- **Plain words become terms.** 85 of those 459 files have a one-word name (`writer.rb`, `usage.rb`), so their
  constant's short alias is a plain word: a Task fact saying "usage" would mention `SynthReport::Usage`, as
  long as no other entity shares the word.
- **Per-edge review hasn't worked.** The Dream State plan's count (2026-11-20) found 57 of the 58 approvals made
  by `AutoApplyRelationships`, not a person; `relates_to`'s 0 of 143 is the identical-content rule's record, with
  boilerplate facts as evidence (`docs/dream_state.md:163`). A queue of one row per edge would grow with every
  scan. This is why the redesign confirms verbs, not edges.

## 1. The mention rule

A third rule of phase 5, `RelationshipDiscoveryStrategy::MentionLinks`, in its own file under
`app/strategies/relationship_discovery_strategy/` (the strategy is 238 lines). It never queues a row of its own
(item 5 names the one exception).

**For each holder A the phase visits:**

1. A's active facts, with any pending path computed first (`FactKeywords.ensure!`, `fact_keywords.rb:67-72`).
2. Each mention (`FactKeywords.mentions`, `:55-59`) resolved to an entity B by name, within A's project (the set
   `TermIndex#project_entities` reads, `term_index.rb:85-91`). A name that no longer resolves (renamed since)
   is skipped and counted as `stale_path`.
3. The pair (A, B) qualifies when all of these hold; each failed check has its count:
   - **A knowledge end.** A or B is of a *knowledge type* (setting `discovery_knowledge_types`, item 11, default
     `Task, Step, Issue, PossibleSolution, Feature, TaskList, ProjectPlan, BestPractice, Workflow, Error`). Code
     to code is left to the code map and the named-dependency rule (`skipped_code_pair`).
   - **No Project root** at either end, as for the other rules.
   - **No row in `memory_relations` between A and B**, either direction, any type, active or ended
     (`skipped_related`, `skipped_ended`): an end is a decision, and no unattended writer reactivates one.
   - **Not one `part_of` chain.** B isn't an ancestor or a descendant of A (`skipped_tree`).
   - **Not a suppressed pair**: one a person reverted or dismissed (item 5; `skipped_suppressed`).
   - **A distinctive term.** The fact names B by a term with a code or name shape: it holds `::`, `/`, `.`,
     `_`, a digit or an inner capital (`SynthService`, `synth_service`, `SynthExport::Scope`), or two or more
     words. A single plain word ("scope" for `SynthExport::Scope`, "usage") isn't enough, even when it is B's
     name (`skipped_plain_word`). The path doesn't say which term matched, so `MentionWording` (item 2) reads
     the fact again against B's name and aliases in their stored spelling, as `RemovalEvidence::ObjectParse`
     reads its terms (`removal_evidence/object_parse.rb`).
   - **Not a removal fact about B.** A fact that matches `RemovalEvidence::PHRASES` (`removal_evidence.rb:22-27`)
     and names B is R1c's input, not evidence of a link (`skipped_removal`).
4. Each qualifying (pair, fact) is counted under its verb (item 2), and kept as a candidate edge for the run.

The rule reads the paths and never changes them: `TermIndex` keeps matching plain words, which fact pairing
needs.

## 2. Counting verbs

Every dream-state run counts; counting never queues a row and never writes an edge.

- **The verb** is the wording right before B in its clause (cut at `.`, `;`, `:`, `!`, `?` or a line break), read
  by `MentionWording`, deterministic, no LLM:
  - fillers are skipped ("the", "a", "an", "new", "our", "its", "missing", "existing"), and so is a list ("added
    SynthService and SynthCache" counts "add" for both);
  - a preposition takes the word before it: "read from", "caused by", "blocked by", "depends on", "moved to";
  - the word is reduced to a base form by a short suffix list and its exceptions ("added" → "add", "built" →
    "build", "fixes" → "fix", "wrote" → "write");
  - a passive counts as its verb: "SynthService was added" → "add";
  - **the holder must be the implied subject**: when another entity's term stands between the clause's start and
    the verb ("SynthService now calls SynthCache", on SynthStep), the use is counted as `other_subject`, never
    under the verb;
  - no word before B: the verb is `none`.
- **The shape** of a use is the holder's class and B's class, each one of: *issue* (Issue, Error), *knowledge*
  (the other knowledge types) or *code* (anything else that isn't a Project). Code to code never qualifies (item 1),
  so there are eight shapes: knowledge → code, issue → code, knowledge → issue, and so on.
- **What a run counts**, per verb and shape: uses, distinct pairs, distinct holders, the passive share, and per
  (holder type → mentioned type); plus the skip counts of item 1. They are written, with up to three example fact
  ids per verb, into the run's internal report (`relation_discovery_run`, listed in
  `MaintenanceReport::INTERNAL_REPORT_TYPES`, `maintenance_report.rb:4-9`, so `get_maintenance_reports`' enum
  doesn't change) as the phase goes, and into `relation_verbs` (item 3) when the phase ends. Counts are recomputed
  by every run, so they follow the facts as they are; they aren't summed across runs. `dream_state_status` doesn't
  change: no new run stat.

Examples (A is the fact's holder):

| Fact, on A | Counted as |
|---|---|
| "Added SynthService to cache the lookups.", on SynthStep | `add`, knowledge → code |
| "Implemented the new SynthService and SynthCache.", on SynthTask | `implement`, knowledge → code, twice |
| "SynthService was added in this step.", on SynthStep | `add` (passive), knowledge → code |
| "Refactored SynthService to read from SynthCache.", on SynthStep | `refactor` for SynthService; `other_subject` for SynthCache |
| "Fixes SynthIssue by warming SynthCache at boot.", on SynthFix | `fix`, knowledge → issue; `warm` for SynthCache |
| "Blocked by SynthTask's migration.", on SynthStep | `blocked by`, knowledge → knowledge |
| "Caused by SynthCache's expiry.", on SynthIssue | `caused by`, issue → code |
| "Limit the scope of the export.", on SynthTask (with `SynthExport::Scope`) | `skipped_plain_word` |
| "Removed SynthCache from SynthService.", on SynthStep | `skipped_removal` for both: a removal fact naming each |

## 3. Adopting a verb: one confirmation per verb

- **Storage:** `relation_verbs`, one row per (verb, shape): `status` (`counting`, `candidate`, `confirmed`,
  `suspended`, `ignored`), the mapping (`relation_type`, `direction`: from the holder or to the holder), the
  latest counts, `applied_count` and `reverted_count` over the last 90 days (item 5), the suggestion
  (`suggested_type`, `suggested_direction`, `suggested_similarity`, `suggested_from_verb`), `source` (`seed`,
  `learned`), who confirmed it and when. A new table (item 11).
- **A verb becomes a candidate** when, in its main shape (the shape with most of its uses), it has at least
  `relation_verb_min_count` uses (Steve's "bias", a setting) from at least `relation_verb_min_holders` holders, and
  that shape holds at least `relation_verb_min_consistency` of the verb's uses (the measure of "consistent";
  Question 2 proposes the numbers). The counts can't tell the direction; the suggestion does (below). `none` and
  `other_subject` never become candidates.
- **The suggestion, by embedding similarity**, through the existing `EmbeddingService` (`embedding_service.rb:81`,
  `#embed`) and its configured endpoint:
  - each use is embedded as a short phrase of role words and the verb, never a name or a fact: "a work item added
    code", "an issue caused by code";
  - against the **confirmed verbs** of the same shape: a verb at least 0.85 similar to one ("set up" next to a
    confirmed "add") is suggested as that verb's mapping. This is also the **fallback measure**: such a verb becomes
    a candidate below the count, as a variant of the confirmed one;
  - otherwise against the **relation types' glosses**, one sentence per type ("code implements a work item: it is
    the implementation of it"; "a work item solves an issue"; learned types carry the gloss the operator wrote,
    item 4): the nearest type is suggested, with the direction its gloss reads in that shape;
  - with no embedding endpoint, the suggestion is the spelling-nearest type (`GraphVocabulary.suggestion`,
    `graph_vocabulary.rb:104-111`) and no verb comes up early;
  - gloss vectors are cached (by model and text); a candidate costs one embedding call.
- **Where the confirmation lives:** the Relation types page under System › Background jobs
  (`/system/jobs/relation_types`, R1a) becomes **Relation vocabulary**, with a *Verbs* section above the types:
  - *candidates* first, each with its counts, its main shape and its (holder type → mentioned type) split, three
    example facts (operator only), and the suggested mapping preselected: **Confirm** (one click), **Change…**
    (another type, the other direction, or a new type, item 4) or **Ignore** (counted, never applied);
  - *confirmed* verbs with their applied and reverted counts, **Suspend** and **Change…**;
  - *suspended* verbs with why (item 5), **Resume** (its revert counts restart) or **Change…**;
  - *counting* verbs below the bar, read-only.

  The Background jobs card is renamed with it and shows the counts ("2 verbs to confirm · 1 suspended · 94
  unmapped types"); Home shows one line when a verb waits or was suspended, which is the "exception" the operator
  sees. **No MCP tool confirms a verb:** confirmation is the operator's, so nothing changes for agents.
- A confirmation covers the verb in its main shape. The same verb in another shape is its own row, and comes up
  only if it reaches the bar there.

## 4. New relation types

A confirmation can map a verb to an existing type (the verb is then one more way to say it) or create a new
canonical type: "yes, definitely" (Steve). How a new type joins the vocabulary:

- **`relation_type_mappings`:** the new type is an accepted type, a row mapping it to itself, exactly as R1a's
  **accept** stores one (`relation_type_decision.rb:6-8`), plus its gloss in a new `description` column (item 11).
  The code constant `GraphVocabulary::RELATION_TYPES` doesn't change at runtime.
- **One reader of the runtime vocabulary,** `RelationVocabulary.types`: the code types plus the accepted rows.
  It replaces the direct checks of item 6 of Context: `RelationTypeDecision.map`'s target (`:39`, so an unmapped
  variant can be mapped onto a learned type), the review applier's (`compaction_review_applier.rb:143`), Explore's
  add relation (`explore_edits/relations.rb:21`) and its type lists (`explore_controller.rb:19`,
  `explore/relations_controller.rb:14`), the Relation vocabulary page (`system/relation_types_controller.rb:22`),
  and the review card's select, which today offers `ALLOWED_RELATION_TYPES`
  (`_relationship_proposal.html.haml:8`). `ALLOWED_RELATION_TYPES` keeps filtering the two old rules only.
- **`graph_write`'s schema examples stay the code constant** (`graph_write_tool.rb:60`): `tools/list` doesn't
  change with the database. An agent writing a learned type has it stored as is, with no `type_hint`
  (`graph_write_service.rb:396-400`), as an accepted type today. Promoting a learned type into
  `GraphVocabulary::EXTRA_RELATION_TYPES` (`graph_vocabulary.rb:91-93`) would change `tools/list` and the
  snapshots: a later PR, with Steve's approval.
- **`RelationSemantics`:** a learned type is directed, not hierarchical, not single-parent and not symmetric, which
  is what any type outside its four lists is (`relation_semantics.rb:6-10`); nothing is added there.
- **The type sweep** (`RelationTypeSweep`) treats a learned type like any accepted one: it maps to itself, and the
  variants the operator maps onto it are retyped by the next sweep.
- **The SQL exchange:** an edge of a learned type travels as its type string; the target folds it and lists it as
  unmapped until it is accepted there. Mappings and verbs aren't graph tables and don't travel. No format change.
- **Against sprawl:**
  - **Change…** shows the nearest existing types first (by gloss similarity, then spelling), and the suggestion
    already prefers an existing type;
  - a new name is folded (`MemoryRelation.fold_relation_type`) and refused when it folds to an existing canonical,
    mapped or accepted type (then it *is* that type), to `part_of` or one of its variants, or to `relates_to` or
    one of its variants: **no `relates_to`**, whose 0 of 143 left no sign that an untyped edge is wanted;
  - after creating it, the page lists the unmapped stored types near it (R1a's list, `UnmappedRelationTypes`) with
    **Map here**, so variants fold into it instead of staying beside it;
  - the gloss is required: a type nobody can explain in a sentence isn't created.

## 5. Writing the edges, and correcting itself

- **Switch:** `relation_links_auto_apply`, default **off**; Steve turns it on once verbs are confirmed. Off, every
  run still counts (item 2) and learns (item 3).
- **When:** at the end of phase 5, after the last holder, in one pass over the run's candidate edges (item 1, step
  4) whose verb is confirmed in that shape and not suspended. The direction is the mapping's. At write time the
  pass checks again: no edge between the two, the pair not suppressed, both entities and the fact still there.
- **One edge per pair per run.** When a pair's facts give two different confirmed mappings, no edge is written:
  that pair is the **one exception that becomes a review row**, a `relationship_proposal` with `rule: "mention"`,
  both mappings in its `evidence` and the card's select offering both. Its signature is the pair
  (`relationship_proposal|mention|<lower id>|<higher id>`, a branch in `compaction_review_service/signatures.rb`),
  so a Dismiss suppresses the pair. `Dangling` dismisses it once any edge links the two; `AutoApplyRelationships`
  skips it.
- **Caps per run:** `relation_links_per_run` edges in all, and per verb and per mentioned entity (Question 3).
  What a cap leaves is found again by the next run.
- **One undoable change set per run:** kind `dream.relation_links` (a new `ChangeSet::KINDS` entry,
  `change_set.rb:15-19`), actor `compaction:<run id>` as every dream-state write (`docs/dream_state.md`, "The run's
  actor"), the audit undo. Each edge goes through `MemoryRelation.create!` (validation, canonical type, the
  trust-score hook) and carries `properties: { source: "relation_discovery", verb:, shape:, observation_id:,
  run_id: }`. No membership lock: a learned type is never `part_of`.
- **The digest:** the change set's summary ("37 relation links: add 21, fix 9, blocked by 7"), shown on System ›
  Activity with its **Undo**; the same line on the Dream State card; and a *Last run* list on the Relation
  vocabulary page, each edge with its verb, its two entities, the fact and a **Remove**.
- **Self-correction.** Before writing, each run reads what happened to the rule's edges of the last 90 days
  (`AuditLog::MAX_AGE_DAYS`, `audit_log.rb:22`), found through the audit rows of its `dream.relation_links` change
  sets. A **revert** is:
  - the run's change set undone (`change_sets.undone_at`): every edge of it;
  - a later `destroy` audit row on the edge by another actor, unless it came with an entity delete or merge (the
    kickoff pins how those are told apart);
  - a later `update` taking `status` to `ended` (R2), by any actor, read as R2's policy reads a reactivation
    (`review_policies/auto_apply_relation_review.rb:77-90`).

  For each revert:
  - **the pair is never proposed again**: a permanent suppression (`maintenance_report_suppressions`, signature
    `relation_link|<lower id>|<higher id>`, a new source `reverted` in `MaintenanceReportSuppression::SOURCES`,
    `maintenance_report_suppression.rb:9`), so it outlives the 90 days of audit rows. Re-adding the edge by hand
    stays the operator's or an agent's choice;
  - **the verb's `reverted_count` grows.** When reverted ÷ applied over the 90 days passes
    `relation_verb_max_revert_rate`, counted from a minimum of applied edges (Question 3), the verb is
    **suspended**: its edges stop, the page and Home say so and why ("6 of 30 removed").

  An Undo of a whole run counts every edge in it, so it can suspend several verbs at once; the page shows each
  one's removals, and Resume restarts its counts.
- **Undo:** the run's change set on System › Activity deletes its edges; a single edge goes with **Remove**
  (Explore or the *Last run* list) or `graph_delete`. Both count as reverts.

## 6. Where it runs, and fresh keyword paths

- **In dream state only, in phase 5,** which already has the per-entity loop, the project scope, the pause checks
  and the caps. Paths are computed in the background after writes (`FactKeywordsJob`), so a reader at idle time
  finds them settled; a rule at scan time would read the paths the scan just made stale. The run itself starts at
  idle time (item 8).
- **Cost:** for each knowledge-type holder (at least 329 today: Task, Issue, PossibleSolution, Step, Feature and
  BestPractice alone), one name lookup and one relation query per run, plus the wording of the facts that name an
  entity (146 today); the end-of-phase pass reads the audit rows of 90 days of the rule's change sets. Other
  holders return at once. Embeddings are asked only when a verb becomes a candidate.
- **Fresh paths after a scan (answer 5).** After its commit, a scan that created entities or added aliases
  (`@created_count`; the code map's `entities_created` and `entities_updated`, `skeleton_writer.rb:70-75`) marks
  its project's active facts pending, as the refresh task does (`FactKeywords.active_facts(project:)`,
  `fact_keywords.rb:77-85`), except the facts it has just computed, and requests `FactKeywordsJob`, which takes
  them 500 at a time (`fact_keywords_job.rb:14`). There is no LLM call, except in a rare case: a new alias that
  makes an old mention ambiguous leaves that fact with no mention, and such a fact's LLM words are asked again
  (`fact_keywords.rb:41-49`). A dry run marks nothing.

## 7. The scan side

What turns the island into connected knowledge, and keeps a scan from adding the noise Steve worries about:

1. **Fresh paths** (item 6).
2. **Validation leaves knowledge entities alone (answer 6).** In `ProjectScanValidator`, an entity of a knowledge
   type gets no check of its manual facts and no check of its edges (`project_scan_validator.rb:185-206`,
   `:363-388`); its scan-sourced facts are checked as before, and code entities as before. Source files are the
   truth for code, not for a Task's history.
3. **Discovery's edges aren't questioned.** An edge whose `properties.source` is `relation_discovery` is skipped
   like a code map edge (`project_scan_validator.rb:370`): `SynthService implements SynthStep` leaves a code
   entity for a target no source file names, which `:377-383` would queue for deletion on every scan.
4. **A scan doesn't dismiss the exception rows** of item 5. It dismisses a pending proposal between two scanned
   entities when the scan holds no relation between them (`project_scanner.rb:676-718`); a mention row's evidence
   is a fact, which the scan doesn't read.
5. **Name variants are measured, not matched.** An agent's File `app/services/synth_service.rb` next to the code
   map's `SynthService` stays two nodes, and a Step that names the path mentions the File. Matching through the
   code map's lookup keys (`RailsCodeMap::Entry#keys`, `rails_code_map.rb:27-32`; `zeitwerk_paths.rb:50-56`), or
   a merge across types, would be a scan change of its own; "Measure before the kickoff" counts the variants.
6. **What stays as it is:** the name-only match and the kept type. An agent's `SynthService` typed `CodeItem`
   keeps its type and gains the code facts; the rule reads it as code, since `CodeItem` isn't a knowledge type.

## 8. The idle trigger

Steve's workstations are off at night, so the maintenance run becomes an **idle-time job**, the original idea of
dream-state compaction: **the scheduled run starts after 1 hour with no MCP request and no operator-UI request**
(Steve).

- **Activity, read from what exists where possible:**
  - **MCP:** the latest `tool_invocations.created_at` (every tool call writes one; the column is indexed). Protocol
    traffic that isn't a tool call (initialize, `tools/list`, pings) isn't activity.
  - **The operator UI and the REST API:** a new stamp, `activity_marks` (one row per source, `ui` and `api`, with
    a time; item 11), written by a `before_action` in `ApplicationController` at most once a minute per process.
    Polls don't stamp: the live refresh of the Background jobs cards (`/system/jobs/cards`), ActionCable, and any
    request that only reads progress. The session's own time is in its cookie, and `Rails.cache` is per process in
    development (`config/environments/development.rb:29`), so neither can serve.
  - Question 6 asks which requests count.
- **The starter is `ScheduledRunCatchUpJob`, evolved** (not a second job): it keeps its boot grace, its resume of
  an interrupted run and its rule that a run the operator paused stays paused; it runs every 5 minutes instead of
  15. Its start rule changes from "the 3:00 slot was missed" to:
  - no activity for `scheduled_run_idle_minutes` (default 60), counted from the latest activity or the
    supervisor's start, whichever is later, so a machine just booted isn't idle;
  - no scheduled run started since the latest activity (one run per idle period), nor within the minimum gap
    (Question 4);
  - trigger `idle` in the run's details, next to `manual`, `catch-up` and `sql_import`
    (`scheduled_run_job.rb:35-38`).
- **Yielding when someone comes back:** when activity arrives while an idle-started run is going, the starter asks
  it to stop between steps (`ScheduledRunJob.stop!`; the compaction step pauses through its own pause, as today),
  marks it paused for activity, and resumes it at its step after the next idle hour. Only such a run is resumed by
  itself. Compaction also keeps pausing when an MCP tool writes (`CompactionValve`).
- **The fixed times and the catch-up rule** (Question 5): the plan keeps the production times of
  `config/recurring.yml` as a fallback for a host that is on at night, and adds a fallback for a day with no idle
  hour.
- **The setting:** `scheduled_run_catch_up_enabled` (`app_settings.rb:20`) keeps switching the automatic start on
  and off; its label and help say "Start the scheduled jobs when the machine is idle".

## 9. The other R3 rules

| Rule | Where it goes | Why |
|---|---|---|
| **Co-mention**: two entities named together in facts of a third, several times | later, after the mention rule has run with auto-apply | It reads the same paths, but it says the two share a context, not how they relate: there is no verb between them to learn. |
| **Embedding-near entities of different types** | later, after 1.98.0 | Nearness across types mostly means one thing typed twice, which is a merge question (dream state merges only the same type), not an edge, and it carries no verb either. It would use the vector plan's `VectorQuery` (step 3, PR D, 1.98.0) with exact queries: the ANN path is deferred (`vector_search_mode` defaults to `exact`, [`mariadb-vector-search-plan.md`](mariadb-vector-search-plan.md), step 2), and 506 entities don't need it. |
| **A two-hop path implying a missing edge** | out | A traversal already finds a two-hop path (`max_depth` 2 by default, `traverse_graph_tool.rb:21`), so a shortcut edge adds a second path, not knowledge; and `part_of`, the one transitive type, is already a tree. |

## 10. The MCP surface

No new tool, parameter, schema or review kind; `tools/list` and its snapshots don't change. Tool counts stay
12 / 9 / 22. The changes are in the data the rule writes and in what existing rows carry.

### MCP-visible changes, for Steve's approval

**Steve approves this list in R3-3's review**, as he did for R2-2's. R3-1 carries entry 5 but its last clause;
R3-2 carries entries 2 and 3 (a learned type exists from R3-2 on); R3-3 carries entries 1, 4 and 6 and that
clause.

1. **Edges written by the rule** (with `relation_links_auto_apply` on) appear in every relation read: `get_entities`,
   `traverse_graph`, `search`'s subgraph relations, `find_shortest_path`, the resources. Their `properties` hold
   `source: "relation_discovery"`, `verb`, `shape`, `observation_id` and `run_id`. As any new edge does, they feed
   search's structural boost and the trust score (`hybrid_search_strategy.rb:233`, `observation_trust_ranker.rb:60`).
2. **An edge's type can be a learned type**, which an MCP client sees as a novel type, as stored novel types are
   today; `graph_write` stores a learned type as is, with no `type_hint`.
3. **A learned type is accepted wherever an accepted type is:** an agent's `apply_maintenance_review` with
   `action_params.relation_type` naming it is no longer refused (the applier reads `RelationVocabulary`).
4. **The exception rows:** a `relationship_proposal` with `rule: "mention"` and `evidence`, only for a pair whose
   facts give two confirmed mappings; `list_maintenance_review`, `get_maintenance_reports` and
   `apply_maintenance_review` show it (maintenance profile). Payloads have no output schema.
5. **`scan_project`** (maintenance): no `scan_review` rows for the manual facts and edges of knowledge-type
   entities; a discovery edge is never queued for deletion; a scan doesn't dismiss the exception rows.
6. **When maintenance runs:** the scheduled run starts after an idle hour and stops when a tool call arrives, so
   compaction no longer runs at 20 minutes after boot while an agent works. No output changes; an agent sees it
   only as fewer pauses and fewer concurrent jobs.

**Not MCP-visible:** the Relation vocabulary page and every confirmation (operator only), the settings, the
internal run report, the activity stamps and the trigger. `dream_state_status` and `get_maintenance_reports`' enum
are unchanged. Agent text: the skill reference's "Project Scan Validation" section
(`skills/graph-mem-mcp-toolset/references/maintenance.md:7-52`) says that knowledge entities are left alone (answer 6);
agent text, not served over MCP.

## 11. Settings, migrations and docs

- **Settings** (rails-settings-cached, no migration; `docs/app_settings_reference.md`):
  - `discovery_knowledge_types` (R3-1): comma-separated, matched by canonical type, case-insensitively, as
    `dependency_like_types` is (`app_settings.rb:151`; `DependencyLikeTypes`, whose list handling the kickoff reuses
    rather than copies). Its default is checked against production's types at the kickoff. A blank list turns the
    rule off and has validation check every entity, as today;
  - `relation_verb_min_count`, `relation_verb_min_holders`, `relation_verb_min_consistency` (R3-2; Question 2);
  - `relation_links_auto_apply` (default off), `relation_links_per_run`, `relation_verb_max_revert_rate` (R3-3;
    Question 3); the per-verb and per-entity caps and the minimum of applied edges are constants;
  - `scheduled_run_idle_minutes` (default 60) and the minimum gap (R3-3; Question 4).
- **Migrations: two, outside the graph tables.**
  - R3-2: `relation_verbs` (item 3; unique on verb and shape) and a nullable `description` on
    `relation_type_mappings` (item 4);
  - R3-3: `activity_marks` (item 8).
  - Neither touches `memory_entities`, `memory_observations` or `memory_relations`, so neither adds a graph_mem-sql
    format version: each moves v2's `max_schema`, as `docs/data_exchange.md:136-137` prescribes for any migration
    that changes no column of those three (the vector plan's D2 and R2's answer 16 applied the same rule to an
    index-only one; 1.98.0's PR I moves it first). Since R2's answer 10 the importing app's ceiling is the one
    checked, so a v2 export made on 1.98 still imports on 1.99. `git diff db/structure.sql`
    after each must show only the new table or column and the `schema_migrations` row, with the `vector(768)`
    lines and the pragma as they are.
  - Learned verbs, counts and reverts need no column on a graph table: an edge's verb rides in its `properties`.
- **Docs:**
  - `docs/dream_state.md`: phase 5's third rule, counting, the vocabulary, auto-apply and reverts; "Scheduling and
    configuration" for the idle trigger; its line "To accept a proposal: … create the relation manually" (`:167`),
    outdated (the Review page and `apply_maintenance_review` apply rows), is rewritten;
  - `docs/architecture.md`: scan validation and the path refresh; the runtime relation vocabulary; the idle
    trigger next to the scheduled run;
  - `docs/guides/ui-guide.md`: the Relation vocabulary page, the card, the Home line, the digest;
  - `docs/data_exchange.md`: the two `max_schema` moves, and learned types travelling as plain types;
  - the skill reference (above), and the CHANGELOG.

## Order, size and version

Three PRs; only the last carries a version.

| PR | What | Size (with specs) | Version |
|---|---|---|---|
| **R3-1** | The scan side (item 7, 1 to 3): the path refresh after a scan, validation leaving knowledge entities alone and never questioning a discovery edge; the `discovery_knowledge_types` setting; `docs/architecture.md`, the skill reference | about 650 | none, CHANGELOG under `[Unreleased]` |
| **R3-2** | Counting and learning (items 1 to 4): `MentionLinks`, `MentionWording` and its example specs, the counts and the run report, the `relation_verbs` migration and model, adoption, the embedding suggestions and glosses, the seed (Question 1), `RelationVocabulary` and its readers, the new-type path with its refusals and **Map here**, the Relation vocabulary page, card and Home line; `docs/dream_state.md` | about 2,600 | none |
| **R3-3** | Writing and the trigger (items 5, 7.4, 8): auto-apply with its caps, the change set and the digest, the exception row, the revert reading, the suppressions and the suspension; the `activity_marks` migration, the stamps, the idle start, the yield and resume; `docs/guides/ui-guide.md`; the 1.99.0 release | about 2,300 | **1.99.0** |

- **Why this order:** the scan side is small, independent and makes a production scan safe on its own. Counting
  and confirmation come before anything writes edges, so the first release's runs already show the verbs Steve will
  confirm; auto-apply ships off and needs only a Settings change. The trigger lands with auto-apply, since both
  change what an unattended run does.
- **If R3-2 passes the ~3,000-line stop,** the new-type path moves to R3-3 (learned verbs then map only to existing
  types until the release).
- **Against the vector search train:** **C → E → D → G → H → I** (1.98.0), then **R3-1 → R3-2 → R3-3** (1.99.0).
  R3 runs no vector query, so it needs nothing from 1.98.0; its embeddings are a handful of short phrases through
  `EmbeddingService`, compared in Ruby. Two contacts: PR I moves v2's `max_schema` before R3's migrations do, and
  the embedding-near rule (item 9) would use D's `VectorQuery`. The vector plan's release table lists R3 as
  unnumbered; R3-1's kickoff writes 1.99.0 there.
- **Version:** `lib/graph_mem/version.rb` is 1.97.0 and 1.98.0 is the vector train's, so R3 is **1.99.0**. R3-3's
  kickoff confirms it, then runs `bin/rails graph_mem:sync_skill_version`. Each PR stays under the ~3,000-line
  stop, with the usual push-and-continue checkpoints.

## Measure before the kickoff

The rule's input appears after a scan (see "Measurements"), so it is sized twice: on production now, and on a copy
after a scan of graph_mem (answer 7). Counts only, read-only on production; any script is a throwaway, never
committed.

**On production, now:**

1. The 58 no-edge pairs in full, by type pair (including the 12 the brief didn't list), and for each: a knowledge
   end or code to code; the term shape that named B (full name, shaped alias, plain word); one `part_of` chain;
   an ended edge between them.
2. Their verbs, by item 2's reading and shape: how many distinct verbs, how many uses the seed (Question 1) would
   cover, and how many verbs each preset of Question 2 would make candidates.
3. The idle hours of a typical week, from the gaps between `tool_invocations` rows (MCP only; the UI isn't
   recorded today): how many gaps of an hour or more a day, and when. And when compaction runs actually started
   (`compaction_runs.started_at` by hour of day), to see how often the 3:00 slot fires.
4. How stale the paths are: active facts whose text holds a distinctive term of a project entity created after the
   fact's `keywords_at`.

**On a copy, after a scan of graph_mem (answer 7):** the graph_mem Project exported with graph_mem-sql and imported
into a scratch database on a development machine, the repository scanned there:

5. The scan's result: entities created (code map, model), reused by name, `type_mismatches`, relations created;
   global entities of a type that isn't dependency-like named like a new code entity.
6. Name variants: project entities whose name equals a code map entry's file, path alias or short name but not its
   name (an agent's File `app/services/synth_service.rb`).
7. The rows the scan's validation queued, by kind and by the entity's type, knowledge or not: answer 6's effect.
8. graph_mem's own share of today's counts (facts with a mention, pairs, no-edge pairs), three times on the copy:
   as imported; after `graph_mem:fact_keywords:refresh PROJECT=<the root's name>`, before the scan (stale paths
   alone); after the scan and a second refresh (the new code entities). Each by type pair and term shape (plain
   words in particular), with item 2's verbs and shapes over the no-edge pairs.
9. Phase 5's duration on the copy before and after the scan.

**What the kickoff does with it:**

- **No verb but the seed's passes Question 2's bar on the copy:** the kickoff proposes a lower count, or more seed
  verbs, before R3-2 starts.
- **The seed covers under a third of the qualifying uses:** the change verbs ("update", "refactor") are shown with
  their counts, for Steve to confirm them first in the vocabulary.
- **The validation rows for knowledge entities on the copy** (scanned before R3-1) say what R3-1 saves; production
  waits for R3-1 whatever the count (answer 7).
- **Plain-word mentions under a quarter of all mentions:** the kickoff says whether the filter can admit a
  capitalized single word; above, it stays as planned.
- **More than 10 name variants:** a scan-side matching item is planned after R3.
- **Fewer than one idle hour a day:** Question 5's fallback matters more than the idle rule; the kickoff says so.
- **A different default for `discovery_knowledge_types`** if production's types say so.

## Answers (Steve, 2026-12-02)

The first draft asked eight questions. Steve reviewed it and **changed the design**: the shadow, trial and on
modes fed the Review queue one row per edge, and he wants maximum automation, with review by exception. He approved
the redesign below, which supersedes the first four questions, and took the recommendation on the other four (5 to
8, the last adapted).

1. **Superseded: what an untyped mention does** (the draft: count it, never queue it). Every mention is counted
   under its verb (item 2); a verb gets a relation only through one confirmation or the seed (items 3, Question 1).
2. **Superseded: the build edge's type and direction** (the draft: `implements`, code → work item, or a new
   `modifies`, or `implements` the other way). Decided per verb at its confirmation (item 3); the seed vocabulary
   decides day one (Question 1).
3. **Superseded: how a sample is judged** (the draft: shadow, then a trial of review rows). No per-edge review:
   one confirmation per verb, with an embedding suggestion as its default choice (item 3), then automatic edges
   suspended by their reverts (item 5).
4. **Superseded: the bar to turn the rule on** (the draft: 60% of 30 resolved rows). Replaced by the adoption
   threshold, Steve's "bias", and the revert threshold (Questions 2 and 3).
5. **After a scan that created entities or aliases, that project's facts are marked for a keyword recompute** (as
   recommended; item 6).
6. **The first scan's validation leaves the manual facts and edges of knowledge-type entities alone;** scan-sourced
   facts and code entities are checked as before (as recommended; item 7).
7. **The measuring scan runs on a copy:** a graph_mem-sql export of the graph_mem Project, imported into a scratch
   database on a development machine; production stays unscanned until R3-1 ships (as recommended; "Measure before
   the kickoff").
8. **Three PRs, one release, 1.99.0, after the vector search 1.98.0 train** (as recommended, adapted): R3-1 the scan
   side; R3-2 counting, verb learning, the vocabulary page, the per-verb confirmation with embedding suggestions and
   the new-type path; R3-3 auto-apply, revert-based suspension, the digest and the idle trigger ("Order, size and
   version").
9. **The learning design** (Steve's redesign): count every run (item 2); a verb whose count passes a threshold and
   is consistent becomes a candidate, confirmed once per verb with the embedding suggestion as the default (item 3);
   once confirmed, its edges are written automatically at idle time, one undoable change set per run with a digest
   and caps, no review rows but real exceptions (item 5); a verb whose edges are reverted past a threshold is
   suspended by itself, and a reverted pair is never proposed again (item 5).
10. **Learned verbs may add new relation types: "yes, definitely"** (item 4), with the nearest existing type shown
    first, variants folded and no `relates_to`.
11. **Auto-apply ships off;** Steve switches it on in Settings once verbs are confirmed (item 5).
12. **The idle trigger: every 1 hour of MCP or UI inactivity** (item 8). Compaction keeps pausing on writes.

## Questions for Steve

Each question stands alone. The first option is the recommendation. Names are synthetic: SynthApp is the project,
SynthTask a Task, SynthStep one of its Steps, SynthIssue an Issue, SynthFix a PossibleSolution, SynthService and
SynthCache code a scan found.

**1. The seed vocabulary: which verbs are known on day one?**

The rule counts the verb before each entity a fact names ("Added SynthService …" → "add") and asks the operator
once per verb which relation it means. A seed lets the first runs write edges without waiting for counts.

- **(a) Four seed mappings, confirmed by this answer (Recommended).** Build verbs (add, implement, build, create,
  introduce, write) from a work item to code → `implements`, code → work item; fix verbs (fix, solve, resolve, work
  around) naming an Issue or Error → `solves`, work item → issue; cause phrases (caused by, due to, because of,
  regression from) on an Issue naming code → `caused_by`, issue → code; need phrases (needs, requires, depends on,
  relies on, blocked by, waits for) between two work items → `depends_on`, from the holder. Change verbs ("update",
  "refactor", "move") are left to learning. *Outcome:* once auto-apply is on, the first idle run writes
  `SynthService implements SynthStep` for "Added SynthService …"; "Refactored SynthService …" waits for its count.
- **(b) The same four, shipped as candidates.** Each waits for one click, its suggestion preselected. *Outcome:*
  nothing is written until Steve confirms the four on the Relation vocabulary page.
- **(c) The four, plus a new type `modifies` (work item → code) for change verbs.** *Outcome:* "Refactored
  SynthService …" also gives `SynthStep modifies SynthService` from day one.
- **(d) No seed.** *Outcome:* nothing links until a verb reaches the count and is confirmed.

**2. When does a verb become a candidate (Steve's "bias")?**

A verb is offered for confirmation once it is used often enough, by enough different entities, and mostly in one
shape (for example a work item naming code). A verb close in meaning to a confirmed one can come up earlier, as its
variant.

- **(a) 10 uses in its main shape, from 3 different holders, that shape holding 70% of its uses; a verb at least
  0.85 similar to a confirmed one comes up earlier (Recommended).** *Outcome:* "wired" with 12 uses from 5 Steps, 10
  of them work item → code, is offered as "implements, code → work item", one click; "set up", with 4 uses, is
  offered at once as a variant of the confirmed "add".
- **(b) 20 uses, 5 holders, 80%.** *Outcome:* "wired" with 12 uses keeps counting; fewer and surer candidates.
- **(c) 5 uses, 2 holders, 60%.** *Outcome:* "wired" is offered after 5 uses; more candidates to confirm or ignore,
  some of them odd ("see", "per").

**3. How much may a run write, and when is a verb suspended?**

With auto-apply on, each idle run writes the edges of confirmed verbs in one undoable change set. An edge a person
removes, ends or undoes counts as a revert of its verb; too many reverts suspend the verb by itself.

- **(a) 100 edges per run, at most 25 per verb and 10 per entity named; suspended when 20% of its edges of the last
  90 days were reverted, counted from 10 edges (Recommended).** *Outcome:* "add" writes 30 links over two runs;
  Steve removes 6 (20%), and "add" is suspended and shows so on the vocabulary card and on Home.
- **(b) 50 per run, 10 per verb, 5 per entity; suspended at 10%, from 10 edges.** *Outcome:* the same 30 links take
  three runs, and 3 removals suspend "add".
- **(c) 250 per run, no per-verb cap; suspended at 30%, from 20 edges.** *Outcome:* all 30 links come in one run, and
  it takes 9 removals to suspend "add".

**4. "Every 1 hour": once per idle period, or hourly while idle?**

The maintenance run (backup, garbage collection, compaction, embeddings, keyword paths, the stale scan, the review
policies, cleanups) starts after an hour with no MCP or UI request.

- **(a) Once per idle period, and at most once every 6 hours (Recommended).** A new run needs new activity, then
  another idle hour, and 6 hours since the last start. *Outcome:* Steve works 9 to 12, lunches until 13:30: a run at
  13:00; a 70-minute break at 15:00 starts nothing; idle again from 18:00 on a machine left on: a run at 19:00.
- **(b) Once per idle period, no minimum gap.** *Outcome:* the 15:00 break also starts a full run, backup included:
  three runs that day.
- **(c) Every hour while idle.** *Outcome:* a machine left on overnight runs the whole set, backup included, every
  hour until morning.

**5. How does the idle start live with today's catch-up and the fixed times?**

Today a run starts 20 minutes after boot when nothing ran since the last 3:00 slot, whatever the machine is doing,
and production's `config/recurring.yml` also fires each job at a fixed time (compaction at 3:00).

- **(a) The idle rule replaces the catch-up's start rule; the fixed times stay as a fallback; after 24 hours with no
  run, the first 15 idle minutes start one (Recommended).** The idle hour counts from the boot too. *Outcome:* Steve
  boots at 8:00 and works until 12:00: no run at 8:20 any more, a run at 13:00; a day of meetings with 20-minute gaps
  still gets its run in a gap the next morning; a host left on at night still runs compaction at 3:00.
- **(b) Idle only.** The fixed times of the run's steps leave production's schedule (the steps are listed from
  `ScheduledRun::ORDER`), and there is no fallback. *Outcome:* nothing runs unless the machine sits idle an hour;
  3:00 never fires.
- **(c) Idle added, the catch-up kept as it is.** *Outcome:* the run still starts 20 minutes after a boot when a day
  passed, and also after idle hours.

**6. Which requests count as activity?**

The idle hour is measured from the last request that shows someone is using graph_mem.

- **(a) MCP tool calls, operator-UI requests except its live polls, and REST API requests (Recommended).** *Outcome:*
  a Background jobs tab left open, polling every 30 seconds, doesn't keep the machine busy; a script writing over
  REST every 10 minutes does, so no run competes with it (REST writes don't pause compaction).
- **(b) MCP tool calls and operator-UI requests only.** *Outcome:* the REST script doesn't hold the run back, and the
  run may compact while it writes.
- **(c) Every request, polls included.** *Outcome:* an open Background jobs tab blocks every idle run.

## What stays out

- **The other three rules** (item 9).
- **No per-edge review.** The only review row the rule makes is a pair with two conflicting confirmed mappings
  (item 5).
- **No MCP confirmation:** the vocabulary is the operator's; no new tool, parameter, schema or review kind.
- **No LLM.** The wording is read deterministically; embeddings only suggest, from role words and verbs, never names
  or facts.
- **No promotion of learned types into the code vocabulary,** which would change `tools/list`: a later PR (item 4).
- **No `relates_to`, `part_of` or symmetric learned type** (item 4).
- **Keyword paths as they are:** `TermIndex`, its terms and its limits don't change; the distinctive-term filter is
  the rule's own.
- **Scan matching as it is:** no match across names or types, no change to the code map's names or its retype rule;
  name variants are only measured (item 7).
- **No links to global entities or across projects:** a path holds only its project's entities.
- **No relation weight or confidence** (R4).
- **The issue/solution and named-dependency rules** are unchanged.
- **The rule ends or deletes nothing;** only people revert, and the rule learns from it.
- **The scheduled run's steps, their order and their settings** don't change, nor does development's schedule;
  only when the run starts and that it yields.
- Nothing here weakens the `/mcp` lockdown, the anonymizer or the cloud gate.
