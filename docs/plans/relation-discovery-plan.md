# Plan: Dream State R3, relations from mentions

> Status: draft, 2026-12-02, written on `main` at 1.97.0 (`8da09929`). It plans the Dream State plan's R3
> ([`dream-state-semantics-plan.md`](dream-state-semantics-plan.md), "R3"), narrowed to the candidate rule that
> answers Steve's question about project scans, and places the other three (item 7). Three PRs, released
> together as **1.99.0**, after the vector search plan's 1.98.0 train. The questions are at the end; Steve's
> answers are written back into the plan. File:line references are to `8da09929`; each kickoff rechecks them.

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

**R3's goal:** when a fact on one entity names another entity of its project and nothing links the two,
propose the edge, typed from the fact's wording, through the review queue, and only once a sample of such
proposals has been judged right often enough.

Decisions this plan builds on: measure first (Dream State Decision 4); a discovery rule ships disabled, counts
in a shadow mode and is turned on behind a measured approval rate (the R3 sketch); unattended writers never
reactivate an ended edge (R2, [`done/relation-lifecycle-plan.md`](done/relation-lifecycle-plan.md), item 5).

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
   rules in `RelationshipDiscoveryStrategy`:
   - *issue/solution* (`solves`): a PossibleSolution against every Issue, 3 or more shared tokens, fix and
     problem words (`relationship_discovery_strategy.rb:66-95`, `:121-147`);
   - *named dependency* (`depends_on`): a fact containing "depend" that contains a project entity's name or
     alias as a substring (`:97-119`, `:149-163`, `:234-237`). Neither rule reads keyword paths.

   A proposal is a `relationship_proposal` row, at most 3 per entity and run (`:7`, `:207-214`), of a type in
   `ALLOWED_RELATION_TYPES` (`:6`), which lacks `implements` and `caused_by`. It is skipped when the same triple
   exists, active or ended (`:199-205`), or its signature is pending or suppressed (`:172-176`). The signature
   is (from, to, type) (`compaction_review_service/signatures.rb:21-29`), so a dismissed `depends_on` doesn't
   stop a `relates_to` for the same pair.
6. **What applies a proposal.** The Review card lets the operator change both endpoints and the type
   (`review/kinds/_relationship_proposal.html.haml:5-9`); the apply creates a bare edge, no properties
   (`compaction_review_applier.rb:137-172`). `relationship_proposal` is a bulk-safe kind
   (`review_row_classifier.rb:28`), and `AutoApplyRelationships` (off by default, `app_settings.rb:121-122`)
   applies high-band rows at a confidence of 0.9 or more (`review_policies/auto_apply_relationships.rb:11-19`;
   bands at `review_row_classifier.rb:50-53`).
7. **The first scan of a project that holds knowledge.** Scan validation (on by default, `app_settings.rb:85`)
   covers every entity of the project's `part_of` subtree but the root and those the scan created
   (`project_scan_validator/scope.rb:17-21`).
   - For each manual fact that names neither its entity nor the project, it searches the graph for an entity
     the text names: one or more give a `move_observation` review row, none a `delete_observation` row
     (`project_scan_validator.rb:208-253`, `:290-314`).
   - For each outgoing usage edge (`depends_on`, `implements`, …, `:18-26`) whose target the scanned files
     don't name, a `delete_relation` row (`:363-388`).

   SynthStep's "Added SynthService to cache the lookups" names neither SynthStep nor SynthApp, so the first scan
   would propose moving it onto `SynthService`: the opposite of what Steve wants. No scan has run on production,
   so this hasn't happened yet.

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
- Found on the way, not in the brief: the validation rows of item 7; `implements` and `caused_by` missing from
  `ALLOWED_RELATION_TYPES`; the named-dependency rule matching names by substring rather than by path; and
  `AutoApplyRelationships` applying any high-band proposal, so a new rule's rows must stay out of that band.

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
- **The proposal record is mostly not a person's judgment.** The Dream State plan's count (2026-11-20) found 57
  of the 58 approvals made by `AutoApplyRelationships`. `relates_to`'s 0 of 143 is the identical-content rule's
  record, with boilerplate facts as evidence (`docs/dream_state.md:163`): not a verdict on the type, but no sign
  that an untyped edge is wanted either. `depends_on`'s 1 of 2 is too small to read. The bar in item 6 counts
  only the rows the operator resolved.

## 1. The mention rule

A third rule of phase 5, `RelationshipDiscoveryStrategy::MentionLinks`, in its own file under
`app/strategies/relationship_discovery_strategy/` (the strategy is 238 lines).

**For each holder A the phase visits:**

1. A's active facts, with any pending path computed first (`FactKeywords.ensure!`, `fact_keywords.rb:67-72`).
2. Each mention (`FactKeywords.mentions`, `:55-59`) resolved to an entity B by name, within A's project (the set
   `TermIndex#project_entities` reads, `term_index.rb:85-91`). A name that no longer resolves (renamed since)
   is skipped and counted as `stale_path`.
3. The pair (A, B) qualifies when all of these hold; each failed check has its count:
   - **A knowledge end.** A or B is of a *knowledge type* (setting `discovery_knowledge_types`, item 9, default
     `Task, Step, Issue, PossibleSolution, Feature, TaskList, ProjectPlan, BestPractice, Workflow, Error`). Code
     to code is left to the code map and the named-dependency rule (`skipped_code_pair`).
   - **No Project root** at either end, as for the other rules.
   - **No row in `memory_relations` between A and B**, either direction, any type, active or ended
     (`skipped_related`, `skipped_ended`).
   - **Not one `part_of` chain.** B isn't an ancestor or a descendant of A: a Step naming its Task's Feature
     already reaches it through the tree (`skipped_tree`).
   - **A distinctive term.** The fact names B by a term with a code or name shape: it holds `::`, `/`, `.`,
     `_`, a digit or an inner capital (`SynthService`, `synth_service`, `SynthExport::Scope`), or two or more
     words. A single plain word ("scope" for `SynthExport::Scope`, "usage") isn't enough, even when it is B's
     name (`skipped_plain_word`). The path doesn't say which term matched, so `MentionWording` (item 2) reads
     the fact again against B's name and aliases in their stored spelling, as `RemovalEvidence::ObjectParse`
     reads its terms (`removal_evidence/object_parse.rb`).
   - **Not a removal fact about B.** A fact that matches `RemovalEvidence::PHRASES` (`removal_evidence.rb:22-27`)
     and names B is R1c's input, not evidence of a link (`skipped_removal`).
4. Each qualifying (pair, fact) gets a relation type and a direction from its wording (item 2), or none
   (`untyped`).

The rule reads the paths and never changes them: `TermIndex` keeps matching plain words, which fact pairing
needs.

## 2. The relation type and direction

`MentionWording` reads the clause that names B (cut at `.`, `;`, `:`, `!`, `?` or a line break). It is
deterministic, with no LLM, and specced on example sentences, like R2's object parse.

- **The verb comes before B**, with at most three fillers between them ("the", "a", "an", "new", "our", "its",
  "missing", "existing"), or B is in a list after it ("added SynthService and SynthCache" types both). A
  passive also counts: "SynthService was added", "SynthIssue was fixed".
- **The holder is the implied subject.** No other entity's term stands between the clause's start and the
  verb, except the holder's own name. On SynthStep, "SynthService now calls SynthCache" says nothing about
  SynthStep and SynthCache.

| Wording | Ends | Edge |
|---|---|---|
| **build**: implement, add, build, create, introduce, write, extract | a knowledge end and a code end | the code end `implements` the knowledge end: `SynthService implements SynthStep` |
| build | a knowledge holder, B a Feature | `SynthTask implements SynthFeature` |
| **fix**: fix, solve, resolve, work around | B an Issue or an Error | `SynthFix solves SynthIssue` |
| **need**: needs, requires, depends on, relies on, blocked by, after, waits for | two knowledge ends | `SynthStep depends_on SynthTask` |
| **cause**: caused by, due to, because of, regression from, broke | A an Issue or an Error, B a code end | `SynthIssue caused_by SynthCache` |
| anything else | | **no row**; counted as `untyped`, by verb ("update", "refactor", "move", none) |

- **`implements` runs from the code**, as the vocabulary reads it: `implementation_of` and `provides` map to it
  (`graph_vocabulary.rb:70`), so "A implements B" says A is the implementation of B. A traversal follows both
  directions by default (`traverse_graph_tool.rb:21`), so SynthTask still reaches its code. Question 2.
- **`caused_by` reads backwards** by design ("Effect caused_by Cause", `graph_vocabulary.rb:84-89`).
- **No type for "update", "refactor" or "move".** They say the work touched B, not that B implements it, and the
  vocabulary has no such type. The shadow counts them by verb; Question 2 offers one if the count is large.
- **No `relates_to`.** Its 0 of 143 came from bad evidence, but an untyped edge is what that rule made, and
  nothing on record says such an edge is wanted. An untyped mention is counted and never queued (Question 1).
- `ALLOWED_RELATION_TYPES` (`relationship_discovery_strategy.rb:6`) gains `implements` and `caused_by`, so the
  rule can queue them and the card's type select offers them (`_relationship_proposal.html.haml:8`).
- **Score and band.** 8, plus 2 when the term is B's full name, plus 2 when two or more of A's facts name B,
  plus 2 when the verb stands right before the term: 8 to 14, always the **medium** band (a confidence of about
  0.55 to 0.6, `review_row_classifier.rb:50-53`, `:134-142`). `AutoApplyRelationships` needs the high band and
  0.9, and it skips mention rows explicitly too (item 3).

**Example sentences for the specs** (A is the fact's holder):

| Fact, on A | Result |
|---|---|
| "Added SynthService to cache the lookups.", on SynthStep | `SynthService implements SynthStep` |
| "Implemented the new SynthService and SynthCache.", on SynthTask | two rows, `… implements SynthTask` |
| "SynthService was added in this step.", on SynthStep | `SynthService implements SynthStep` |
| "Refactored SynthService to read from SynthCache.", on SynthStep | untyped ("refactor") for SynthService; untyped for SynthCache (its verb's subject is SynthService) |
| "Fixes SynthIssue by warming SynthCache at boot.", on SynthFix | `SynthFix solves SynthIssue`; SynthCache untyped |
| "Blocked by SynthTask's migration.", on SynthStep | `SynthStep depends_on SynthTask` |
| "Caused by SynthCache's expiry.", on SynthIssue | `SynthIssue caused_by SynthCache` |
| "Limit the scope of the export.", on SynthTask (with `SynthExport::Scope`) | `skipped_plain_word` |
| "Removed SynthCache from SynthService.", on SynthStep | `skipped_removal` for SynthCache; SynthService untyped |

## 3. Limits, suppression and the lifecycle

- **Limits.**
  - Per holder: the strategy's 3 proposals per entity and run, shared with the other two rules (`:7`,
    `:207-214`).
  - Per mentioned entity: at most 5 pending mention rows naming B, counted in the queue. A much-named
    `SynthService` doesn't fill the queue in one night; the rest come as rows are resolved.
  - Per run: in trial 20 rows (item 6); once on, the kind's run cap of 200 (`review_row_classifier.rb:37`),
    shared with the other rules, and the soft backlog ceiling (`compaction_review_service/seed_limits.rb:51-63`).
- **The payload** keeps today's keys (`from_entity_id`, `to_entity_id`, `relation_type`, `confidence_band`,
  `score`, `supporting_observation_ids`, `explanation`, `evidence_terms`) and adds `rule: "mention"` and
  `evidence: { observation_id, entity_id, entity_name, excerpt, term, wording }` (the excerpt cut to 200
  characters, as R1c's). The other rules' new rows gain `rule` too (`issue_solution`, `named_dependency`), so
  their records can be told apart.
- **One signature per pair:** `relationship_proposal|mention|<lower id>|<higher id>`, a branch on `rule` in
  `Signatures`. A dismissal suppresses the pair for this rule, whatever type or direction was proposed or edited,
  and a new fact about the same pair doesn't bring it back. The other rules keep (from, to, type): their evidence
  is their own.
- **An applied row suppresses its pair too.** Today an applied row blocks its signature only until the cleanup
  deletes it, 30 days after it was resolved (`maintenance_report_row_cleanup_job.rb:15-23`,
  `compaction_review_service.rb:244-251`). A person who later deletes the edge isn't overruled by the next run.
- **The apply** is today's (`compaction_review_applier.rb:137-172`), but a mention row's edge carries `properties:
  { source: "relation_discovery", rule: "mention", observation_id: }`. Scan validation can leave it alone (item 5)
  and R4 can weigh it.
- **Ended edges (R2).** Any ended edge between A and B, of any type, stops the rule (`skipped_ended`): an end is a
  decision, and no unattended writer reactivates one.
- **Removal facts (R1c)** are skipped as evidence (item 1).
- **Policies.**
  - `Dangling` dismisses a mention row whose endpoint or fact is gone or inactive, or whose pair is now linked by
    any edge, of any type, in either direction. Today it checks the same triple only (`dangling_check.rb:22-28`).
  - `StillQualifies` dismisses a mention row the rule would no longer queue: `proposal_qualifies?`
    (`relationship_discovery_strategy.rb:30-40`, read at `still_qualifies.rb:60`) re-reads the fact, the term and
    the wording.
  - Neither suppresses. `AutoApplyRelationships` skips `rule: "mention"` rows (one line in its `eligible`).
- **Undo.** An apply is a review change set (`compaction_review_service.rb:52-57`): **Undo** on System › Activity
  deletes the edge and puts the row back as pending, and dismissing it then suppresses the pair.

## 4. Where it runs, and fresh keyword paths

- **In dream state only, in phase 5.** The phase already has the per-entity loop, the project scope, the pause
  checks, the review flush and the caps. Paths are computed in the background after writes (`FactKeywordsJob`),
  so a nightly reader finds them settled. A rule at scan time would read the paths the scan just made stale and
  duplicate the queueing. An operator who wants the rows right after a scan starts a run from System ›
  Background jobs.
- **Cost.** For each knowledge-type holder (at least 329 today: Task, Issue, PossibleSolution, Step, Feature and
  BestPractice alone), one name lookup and one relation query per run, plus the wording parse of the facts that
  name an entity (146 today). Other holders return at once.
- **Fresh paths after a scan (Question 5).** After its commit, a scan that created entities or added aliases
  (`@created_count`; the code map's `entities_created` and `entities_updated`, `skeleton_writer.rb:70-75`) marks
  its project's active facts pending, as the refresh task does (`FactKeywords.active_facts(project:)`,
  `fact_keywords.rb:77-85`), except the facts it has just computed, and requests `FactKeywordsJob`, which takes
  them 500 at a time (`fact_keywords_job.rb:14`). There is no LLM call, except in a rare case: a new alias that
  makes an old mention ambiguous leaves that fact with no mention, and such a fact's LLM words are asked again
  (`fact_keywords.rb:41-49`). A dry run marks nothing.

## 5. The scan side

What turns the island into connected knowledge, and keeps a scan from adding the noise Steve worries about:

1. **Fresh paths** (item 4).
2. **Validation leaves knowledge entities alone (Question 6).** In `ProjectScanValidator`, an entity of a
   knowledge type gets no check of its manual facts and no check of its edges (`project_scan_validator.rb:185-206`,
   `:363-388`); its scan-sourced facts are checked as before. Source files are the truth for code, not for a
   Task's history. Without this, the first scan of SynthApp queues a `move_observation` row for "Added
   SynthService …" (onto `SynthService`) and a `delete_observation` row for each Step fact that names nothing,
   up to the backlog ceiling.
3. **Discovery's edges aren't questioned.** An edge whose `properties.source` is `relation_discovery` is skipped
   like a code map edge (`project_scan_validator.rb:370`): `SynthService implements SynthStep` leaves a code
   entity for a target no source file names, which `:377-383` would queue for deletion on every scan.
4. **A scan no longer dismisses mention rows.** It dismisses a pending proposal between two scanned entities when
   the scan holds no relation between them (`project_scanner.rb:676-718`). A mention row's evidence is a fact,
   which the scan doesn't read, and the dismissal would suppress the pair for good.
5. **Name variants are measured, not matched.** An agent's File `app/services/synth_service.rb` next to the code
   map's `SynthService` stays two nodes, and a Step that names the path mentions the File. Matching through the
   code map's lookup keys (`RailsCodeMap::Entry#keys`, `rails_code_map.rb:27-32`; `zeitwerk_paths.rb:50-56`), or
   a merge across types, would be a scan change of its own. "Measure before the kickoff" counts the variants
   first.
6. **What stays as it is:** the name-only match and the kept type. An agent's `SynthService` typed `CodeItem`
   keeps its type and gains the code facts; the rule reads it as a code end, since `CodeItem` isn't a
   knowledge type.

## 6. Shadow, trial and the approval gate

One setting per rule: `relation_discovery_mention_mode`, `off`, `shadow`, `trial` or `on`, default **`shadow`**.
Nothing switches by itself: Steve changes it in Settings after the lead reads the counts.

- **Shadow: counting only.** The rule runs in phase 5 and queues nothing. Each run fills one internal report,
  `relation_discovery_shadow`, listed in `MaintenanceReport::INTERNAL_REPORT_TYPES` (`maintenance_report.rb:4-9`),
  so `get_maintenance_reports`' enum doesn't change. It holds:
  - counts: candidates; typed ones by edge type; `untyped` by verb; each skip reason of item 1 and `stale_path`;
    all of them by (holder type → mentioned type);
  - a sample of at most 50 would-be rows, at most 5 per type pair, each with the excerpt, the term, the wording
    and the proposed edge; untyped ones are included and marked.

  **Where it shows:** a line on the Dream State card on System › Background jobs ("Mention links (shadow): 41
  would be queued, 63 untyped, 112 skipped"), linking to a page with the counts and the sample. `bin/rails
  graph_mem:relation_discovery:report` prints the latest counts, and the sample's edges and fact text only with
  `SAMPLE=1`, so the lead's readings on production stay counts only. `dream_state_status` doesn't change: no new
  run stat.
- **Trial.** The rule queues real rows, at most 20 per run (the best by score), and the operator applies them (as
  proposed, or after changing the type or the direction) or dismisses them on the Review page, as today. The card
  line becomes the rule's record: "Mention links (trial): 18 resolved by the operator, 12 applied (9 as proposed),
  6 dismissed: 67%. The bar: 60% of 30". The page lists the same per type pair.
- **On.** The limits of item 3.
- **The bar (Question 4): 60% of at least 30 rows the operator resolved**, applied in any form. The row's
  `resolved_by` says who (`operator`, `agent`, `policy:<name>`, `maintenance_report_row.rb:8-9`); an agent's or a
  policy's resolution is shown apart and not counted. Whether the type was right shows as "applied as proposed"
  (`edited_payload` empty).
  - *Why 60%:* an operator who applies three rows of five still spends less than writing those edges by hand;
    below half, the queue costs more attention than it saves. The current rules sit near 25%, and this gate is
    there so a new rule doesn't add to that.
  - *A type pair below the bar* (5 or more resolved rows, under 40%) is flagged on the page; the operator takes
    its type out of the setting, or keeps it.
  - *The record outlives the cleanup:* resolved mention rows are kept 180 days rather than 30
    (`maintenance_report_row_cleanup_job.rb:15-23`).
- **`ReviewPolicyRunner#rates`** (`review_policy_runner.rb:85-92`) gains the rule and the resolver, so every
  rule's record, the issue/solution rule's included, can be read by person.
- **Auto-apply comes later, off by default.** Not in R3. A policy for mention rows would follow R2's
  `AutoApplyRelationReview`: off by default, typed rows only, and considered only after 50 or more rows the
  operator resolved were applied *as proposed* at 90% or more.

## 7. The other R3 rules

| Rule | Where it goes | Why |
|---|---|---|
| **Co-mention**: two entities named together in facts of a third, several times | later, its own section after the mention rule's trial | It reads the same paths, but it says the two share a context, not how they relate. With no wording there is no type, so it is the untyped case twice over; the mention rule's `untyped` count says first whether a type can be found. |
| **Embedding-near entities of different types** | later, after 1.98.0 | Nearness across types mostly means one thing typed twice, which is a merge question (dream state merges only the same type), not an edge, and it carries no type either. It would use the vector plan's `VectorQuery` (step 3, PR D, 1.98.0) with exact queries: the ANN path is deferred (`vector_search_mode` defaults to `exact`, [`mariadb-vector-search-plan.md`](mariadb-vector-search-plan.md), step 2), and 506 entities don't need it. |
| **A two-hop path implying a missing edge** | out | A traversal already finds a two-hop path (`max_depth` 2 by default, `traverse_graph_tool.rb:21`), so a shortcut edge adds a second path, not knowledge; and `part_of`, the one transitive type, is already a tree. |

## 8. The MCP surface

No new tool, parameter, schema, review kind or migration. The changes are in what existing rows and edges carry.
Tool counts stay 12 / 9 / 22.

### MCP-visible changes, for Steve's approval

**Steve approves this list in R3-3's review**, as he did for R2-2's. R3-1 carries entry 6 but its last clause;
R3-2 carries entry 1's `rule` key only (the shadow queues nothing); R3-3 carries the rest.

1. `relationship_proposal` rows carry `rule` (`issue_solution`, `named_dependency`, `mention`), and mention rows
   carry `evidence` (`observation_id`, `entity_id`, `entity_name`, `excerpt`, `term`, `wording`):
   `list_maintenance_review`, `get_maintenance_reports` and `apply_maintenance_review`'s `dry_run` preview show
   them (maintenance profile). Payloads have no output schema, so no snapshot changes.
2. Mention rows may propose `implements` or `caused_by`, besides `solves` and `depends_on`; the apply already
   takes any vocabulary type.
3. An applied mention row's edge carries `properties` (`source: "relation_discovery"`, `rule: "mention"`,
   `observation_id`), seen wherever a relation's `properties` are: `get_entities`, `traverse_graph`, the
   resources.
4. On a mention row, `dismiss_maintenance_review` and `apply_maintenance_review` suppress the pair, whatever the
   type or direction; other rows as today.
5. `review_policy_run` reports (`get_maintenance_reports`) carry rates by rule and resolver; `Dangling` and
   `StillQualifies` dismiss mention rows on their new conditions, counted there.
6. `scan_project` (maintenance): with Question 6's (a), no `scan_review` rows for the manual facts and edges of
   knowledge-type entities; a discovery edge is never queued for deletion; a scan no longer dismisses mention
   rows.
7. As any new edge does, an applied mention edge feeds search's structural boost and the trust score
   (`hybrid_search_strategy.rb:233`, `observation_trust_ranker.rb:60`).

**Not MCP-visible:** the two settings, the internal shadow report, the card line and the page, the rake task, the
paths' refresh (paths aren't MCP output) and the longer retention. `dream_state_status` is unchanged. Agent text:
with Question 6's (a), the skill reference's "Project Scan Validation" section
(`skills/graph-mem-mcp-toolset/references/maintenance.md:7-52`) says that knowledge entities are left alone; agent
text, not served over MCP.

## 9. Settings, migrations and docs

- **Settings** (rails-settings-cached, no migration; documented in `docs/app_settings_reference.md`):
  - `relation_discovery_mention_mode`: `off`, `shadow`, `trial` or `on`, default `shadow`;
  - `discovery_knowledge_types`: comma-separated, matched by canonical type, case-insensitively, as
    `dependency_like_types` is (`app_settings.rb:151`; `DependencyLikeTypes`, whose list handling the kickoff
    reuses rather than copies). Its default is checked against production's types at the kickoff, as R1b's was. A
    blank list turns the rule off and has validation check every entity, as today.
- **Migrations: none.** The rows already have `resolved_by` and `edited_payload`, relations have `properties`, a
  report type is a string checked in code, and settings are rows.
- **SQL exchange:** nothing changes; the edges' `properties` travel as they do.
- **Docs:**
  - `docs/dream_state.md`: phase 5's third rule, the mode, the shadow report, the card; its line "To accept a
    proposal: … create the relation manually" (`:167`) is outdated (the Review page and `apply_maintenance_review`
    apply rows) and is rewritten;
  - `docs/architecture.md`: scan validation and the path refresh, the policies table (`Dangling`,
    `StillQualifies`);
  - `docs/guides/ui-guide.md`: the card line, the sample page, the trial record;
  - the skill reference (above), and the CHANGELOG.

## Order, size and version

Three PRs; only the last carries a version.

| PR | What | Size (with specs) | Version |
|---|---|---|---|
| **R3-1** | The scan side (item 5, 1 to 3): the path refresh after a scan, validation leaving knowledge entities alone and never questioning a discovery edge; the `discovery_knowledge_types` setting (the validator reads it first); `docs/architecture.md`, the skill reference | about 650 | none, CHANGELOG under `[Unreleased]` |
| **R3-2** | The rule in shadow (items 1, 2, 4, 6's shadow): `MentionLinks`, `MentionWording` and its example specs, the mode setting, `rule` on every proposal, the internal report, the card line and the sample page, the rake task; `docs/dream_state.md` | about 2,100 | none |
| **R3-3** | Trial and on (items 3, 6): queueing with the caps, the pair signature and the suppression on apply, the edge's properties, the card's evidence and types, `Dangling` and `StillQualifies`, `AutoApplyRelationships`' skip, the scan's dismissal skipping mention rows (item 5, 4), rates by rule and resolver, the trial record, the retention; `docs/guides/ui-guide.md`; the 1.99.0 release | about 1,450 | **1.99.0** |

- **Why this order:** the scan side is small, independent and makes a production scan safe on its own; the shadow
  needs a release's worth of nights before anyone judges it; trial and on need the shadow's report to exist.
  Shipping all three in one release lets Steve move from shadow to trial with a Settings change (Question 8).
- **Against the vector search train:** **C → E → D → G → H → I** (1.98.0), then **R3-1 → R3-2 → R3-3** (1.99.0).
  R3 runs no vector query, so it needs nothing from 1.98.0. Two contacts: step 6c's FULLTEXT index on
  observations would make Question 5's (b) cheaper (a `MATCH` instead of a `LIKE`), and the embedding-near rule
  (item 7) would use D's `VectorQuery`. The vector plan's release table lists R3 as unnumbered; R3-1's kickoff
  writes 1.99.0 there.
- **Version:** `lib/graph_mem/version.rb` is 1.97.0 and 1.98.0 is the vector train's, so R3 is **1.99.0**. R3-3's
  kickoff confirms it, then runs `bin/rails graph_mem:sync_skill_version`. Each PR stays under the ~3,000-line
  stop, with the usual push-and-continue checkpoints. If R3-2 runs past it, the sample page moves to R3-3 and the
  rake task carries the shadow's readings alone.

## Measure before the kickoff

The rule's input appears after a scan (see "Measurements"), so it is sized twice: on production now, and on a copy
after a scan of graph_mem (Question 7). Counts only, read-only on production; any script is a throwaway, never
committed.

**On production, now:**

1. The 58 no-edge pairs in full, by type pair (including the 12 the brief didn't list), and for each: a knowledge
   end or code to code; the term shape that named B (full name, shaped alias, plain word); one `part_of` chain;
   an ended edge between them.
2. For the pairs that qualify: the wording class item 2 would give (build, fix, need, cause, untyped), and the
   untyped ones by verb ("update", "refactor", none).
3. The proposal record by rule (from `explanation`) and by `resolved_by` (operator, agent, `policy:*`), and how many
   were applied after an edit (`edited_payload`).
4. How stale the paths are: active facts whose text holds a distinctive term of a project entity created after the
   fact's `keywords_at`.

**On a copy, after a scan of graph_mem:** the graph_mem Project exported with graph_mem-sql and imported into a
scratch database on a development machine, the repository scanned there:

5. The scan's result: entities created (code map, model), reused by name, `type_mismatches`, relations created;
   global entities of a type that isn't dependency-like named like a new code entity.
6. Name variants: project entities whose name equals a code map entry's file, path alias or short name but not its
   name (an agent's File `app/services/synth_service.rb`).
7. The rows the scan's validation queued, by kind (`move_observation`, `delete_observation`, `delete_relation`)
   and by the entity's type, knowledge or not: the size of Question 6.
8. graph_mem's own share of today's counts (facts with a mention, pairs, no-edge pairs), three times on the copy:
   as imported; after `graph_mem:fact_keywords:refresh PROJECT=<the root's name>`, before the scan (stale paths
   alone); after the scan and a second refresh (the new code entities). Each by type pair and term shape (plain
   words in particular), with item 2's wording classes over the no-edge pairs.
9. Phase 5's duration on the copy before and after the scan (the issue/solution rule reads every Issue for each
   PossibleSolution, so it grows with the graph).

**What the kickoff does with it:**

- **Fewer than 30 qualifying no-edge pairs after the scan:** the trial would take months to reach 30 rows; the
  kickoff proposes a lower minimum or a larger trial cap.
- **More than two thirds of them untyped:** Questions 1 and 2 come back with the counts by verb before R3-2 starts
  (a `modifies` type, or a type from the pair).
- **More than 20 validation rows for knowledge entities on the copy:** R3-1 must ship before any scan of
  production.
- **Plain-word mentions under a quarter of all mentions:** the kickoff says whether the filter can admit a
  capitalized single word; above, it stays as planned.
- **More than 10 name variants:** a scan-side matching item is planned after R3.
- **A different default for `discovery_knowledge_types`** if production's types say so.

## Questions for Steve

Each question stands alone. The first option is the recommendation. Names are synthetic: SynthApp is the project,
SynthTask a Task, SynthStep one of its Steps, SynthIssue an Issue, SynthFix a PossibleSolution, SynthService and
SynthCache code a scan found.

**1. A fact names an entity, but its wording says nothing about how they relate. What does the rule do?**

The rule proposes an edge when a fact on one entity names another of its project and no edge links them. Its
type comes from the verb before the name ("added" → `implements`, "fixes" → `solves`). Many facts name an entity
with a verb that maps to nothing ("refactored", "updated") or with no verb at all.

- **(a) Nothing: it counts the mention in the shadow report, by verb (Recommended).** Only wording that names a
  relation queues a row. *Outcome:* on SynthStep, "Refactored SynthService for the cache" queues nothing and is
  counted under "refactor"; "Added SynthService …" queues `SynthService implements SynthStep`.
- **(b) A type from the two entity types.** A knowledge item and a code entity get `implements`, whatever the
  wording. *Outcome:* "Refactored SynthService …" also queues `SynthService implements SynthStep`, though the step
  only changed it.
- **(c) `relates_to`, behind its own approval gate.** Untyped mentions get a weak edge, judged apart from typed ones.
  *Outcome:* "Refactored SynthService …" queues `SynthStep relates_to SynthService`; the trial shows the typed and
  the `relates_to` rates side by side.

**2. A Task or a Step whose fact says it built some code: which edge?**

SynthStep's fact says "Added SynthService to cache the lookups", and a scan found `SynthService`. The vocabulary
has `implements`, read as "A is the implementation of B" (`implementation_of` and `provides` map to it), and no
type for "the work changed this code". A traversal follows edges both ways by default.

- **(a) `implements`, from the code to the work item, for build wording only (Recommended).** "A implements B" as the
  vocabulary reads it: A is the implementation of B. *Outcome:* "Added SynthService …" on SynthStep gives
  `SynthService implements SynthStep`; "Updated SynthService …" gives no row (counted).
- **(b) A new canonical type, `modifies`, from the work item to the code, for build and change wording.** One more
  vocabulary type, covering "add", "update", "refactor", "move". *Outcome:* both facts give `SynthStep modifies
  SynthService`.
- **(c) `implements`, from the work item to the code.** It reads like the fact ("the step implemented SynthService"),
  against the vocabulary's reading. *Outcome:* "Added SynthService …" gives `SynthStep implements SynthService`.

**3. How is a rule's sample judged before it queues rows for good?**

The rule ships in *shadow*: each nightly run counts what it would propose and keeps a sample of 50, and queues
nothing. It is turned on only when its proposals are judged right often enough (Question 4).

- **(a) Shadow, then a trial on the Review page (Recommended).** The shadow counts and keeps a sample; then at most
  20 real rows per run, applied or dismissed as usual, and the rate is read from them. *Outcome:* after the shadow
  reading Steve sets the mode to `trial`; over two weeks he applies 19 rows and dismisses 11, and the card says 63%.
- **(b) Shadow, with marks on the sample page; no rows.** Steve marks each sampled proposal right or wrong; nothing
  reaches the graph until `on`. *Outcome:* 32 of 50 samples marked right, 64%; the first real rows come with `on`.
- **(c) Shadow, judged in chat from the rake report.** The lead prints the sample, Steve answers in a session, and the
  verdict is written into this plan. *Outcome:* no page for the sample; the plan's "Measured" note says "32 of 50
  right".

**4. The bar to turn the rule on, over at least 30 rows the operator resolved**

The share of judged proposals that were right. Today's discovery rules sit near 25%; most of their approvals
came from an auto-apply policy, not a person. An agent's or a policy's resolution doesn't count toward the bar.

- **(a) 60% applied, as proposed or after an edit (Recommended).** *Outcome:* 19 of 30 applied (63%): the rule goes
  on.
- **(b) 75%.** *Outcome:* 19 of 30 isn't enough; 23 are needed.
- **(c) 50%.** *Outcome:* 15 of 30 is enough.

**5. When do older facts learn about new entities?**

A fact's keyword path (the project's entities it names) is computed when the fact is written or edited. An entity
that appears later, from a scan or an agent, isn't in the older facts' paths until they are computed again, so the
rule can't see those mentions.

- **(a) After a scan that created entities or added aliases, for that project's facts (Recommended).** *Outcome:*
  SynthStep's older fact "Added SynthService …" mentions `SynthService` minutes after the scan that wrote it; an
  entity an agent creates by hand is mentioned by older facts only after the next scan or the refresh task.
- **(b) Also after any entity write: a create, a rename, an alias change.** A background job marks pending the
  project's facts that hold one of the new terms. *Outcome:* an agent creates `SynthCache`, and within minutes the
  three older Step facts naming it mention it.
- **(c) By hand, as today** (`graph_mem:fact_keywords:refresh`). *Outcome:* after a scan, nothing changes until
  someone runs the task.

**6. The first scan's validation of Tasks, Steps and Issues**

After a scan, validation checks every entity of the project. A manual fact that names neither its entity nor the
project gets a review row: "move it" to an entity it names, else "delete it". Task and Step facts rarely name
their own Task or the project, and no scan has run on production yet.

- **(a) It leaves the manual facts and the edges of knowledge-type entities alone (Recommended).** Their
  scan-sourced facts are still checked. *Outcome:* the first scan of SynthApp queues no row for SynthStep's "Added
  SynthService …"; `SynthService`'s own facts are checked as before.
- **(b) It checks them, at most 20 such rows per scan.** *Outcome:* the first scan queues 20 rows like "move
  SynthStep's fact to SynthService", the next scan 20 more.
- **(c) As today.** *Outcome:* the first scan queues `move_observation` and `delete_observation` rows for Task and
  Step facts up to the backlog ceiling (300).

**7. Where does the measuring scan run?**

The rule's input mostly appears after a scan, which adds a code entity per file that older facts then name. The
plan's "Measure before the kickoff" wants those numbers from a scan of graph_mem's own repository.

- **(a) On a copy (Recommended).** The graph_mem Project exported with graph_mem-sql, imported into a scratch
  database on a development machine, scanned and counted there. *Outcome:* production stays unscanned until R3-1
  ships.
- **(b) On production.** *Outcome:* the real numbers at once, and Question 6's rows land in production's review
  queue now.
- **(c) No scan before the kickoff.** *Outcome:* the rule is sized on the 58 pairs; the first after-scan numbers
  are the shadow's, after the release.

**8. The release**

Three PRs: R3-1 the scan side (fresh paths, validation), R3-2 the rule in shadow, R3-3 trial, on and the release.
The vector search train (1.98.0) comes first.

- **(a) Three PRs, one release, 1.99.0, after 1.98.0; the mode ships as `shadow` and Steve switches it
  (Recommended).** *Outcome:* 1.99.0 counts mention links from its first night; trial and on need only a Settings
  change.
- **(b) The scan side first, as 1.97.1 before the 1.98.0 train; the rule in 1.99.0.** *Outcome:* a production scan
  is safe from Question 6's rows weeks earlier, for one more release.
- **(c) 1.99.0 with the scan side and the shadow; trial and on in a later release.** *Outcome:* the trial's code is
  written knowing the shadow's counts; the decision waits a release.

## What stays out

- **The other three rules** (item 7).
- **No new tool, parameter, schema, review kind or migration.**
- **No unattended edge.** No auto-apply for mention rows in R3, and `AutoApplyRelationships` skips them (item 6).
- **No LLM.** The wording is parsed deterministically. An LLM judge for untyped mentions, which the Dream State plan
  left open for R3 (its "What stays out"), can be discussed once the shadow counts them.
- **Keyword paths as they are:** `TermIndex`, its terms and its limits don't change; the distinctive-term filter is
  the rule's own.
- **Scan matching as it is:** no match across names or types, no change to the code map's names or its retype rule;
  name variants are only measured (item 5).
- **No links to global entities or across projects:** a path holds only its project's entities.
- **No relation weight or confidence** (R4).
- **The issue/solution and named-dependency rules** are unchanged but for the `rule` key.
- **No relation is ended or deleted** by anything here.
- Nothing here weakens the `/mcp` lockdown, the anonymizer or the cloud gate.
