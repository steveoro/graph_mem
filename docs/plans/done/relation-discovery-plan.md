# Plan: Dream State R3, relations from mentions

**✅ DONE:** shipped as **1.99.0** in seven PRs after the plan (#219): R3-0 as #230, the housekeeping PR as #231, R3-1 as
#233, the `tree_walk` fix as #235, R3-2 as #236, R3-3a as #237, and R3-3b (the idle trigger), which carried the release.
The two independent PRs of answer 23 follow it, for the next version (answer 33). See "As built (R3-3b)" at the end,
and item 9 and "What stays out" for what this plan leaves open.

> Status: draft, 2026-12-02, written on `main` at 1.97.0 (`8da09929`). It plans the Dream State plan's R3
> ([`dream-state-semantics-plan.md`](../dream-state-semantics-plan.md), "R3"), narrowed to the candidate rule that
> answers Steve's question about project scans, and places the other three (item 9). **Revised the same day with
> Steve's redesign** (see "Answers"): no review row per edge, but verbs learned from counts, one confirmation per
> verb, edges written automatically during idle time and suspended by their reverts, and an idle trigger for the
> scheduled run. Three PRs, released together as **1.99.0**, after the vector search plan's 1.98.0 train. Every
> question is answered (see "Answers", 1-20; 19 and 20 came during this plan's review, #219). File:line references are to `8da09929`; each kickoff rechecks them.
> **Amended 2026-12-04 with answers 21-26** (Steve), on `main` at 1.98.0 (`62e40e7c`): R3-0, compaction in time
> slices, opens the train ("R3-0"); R3-3 drops production's 3:00-5:30 schedule entries (item 8); the run starts after
> an idle hour, never at boot; a housekeeping PR and two independent PRs join the 1.99.0 train ("Order, size and
> version").
> **Amended at R3-1's kickoff, 2026-12-04, with answers 27-30** (Steve), on `main` at `c7bcee84`, after the
> measurements ("Kickoff measurements"): Documentation joins the knowledge types, R3-2's candidate bar drops to 3
> uses, the change verbs are seeded as a new `modifies`, and a `tree_walk` fix follows R3-1.
> **Amended 2026-12-09 with answer 32** (Steve), on `main` at `efff9d2d`: R3-3 ships as two PRs, R3-3a (writing the
> edges) and R3-3b (the idle trigger), which carries the 1.99.0 release.
> **Amended 2026-12-09 with answer 33** (Steve), on `main` at `1ae1a771`: 1.99.0 is released with R3-3b; answer 23's two
> independent PRs follow it, for the next version.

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
unattended writers never reactivate an ended edge (R2, [`done/relation-lifecycle-plan.md`](relation-lifecycle-plan.md),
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
     `Task, Step, Issue, PossibleSolution, Feature, TaskList, ProjectPlan, BestPractice, Workflow, Error`, and
     `Documentation` since answer 27). Code
     to code is left to the code map and the named-dependency rule (`skipped_code_pair`).
   - **No Project root** at either end, as for the other rules.
   - **No row in `memory_relations` between A and B**, either direction, any type, active or ended
     (`skipped_related`, `skipped_ended`): an end is a decision, and no unattended writer reactivates one.
   - **Not one `part_of` chain.** B isn't an ancestor or a descendant of A (`skipped_tree`).
   - **Not a suppressed pair**: one a person reverted, or whose exception row was dismissed (item 5). Both write the
     same suppression key, `relation_link|<lower id>|<higher id>`, so this check reads one signature
     (`skipped_suppressed`).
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
  by `MentionWording`, deterministic, no LLM. Its **key** is what `relation_verbs`, the seed (item 3) and the
  edges (item 5) store:
  - fillers are skipped ("the", "a", "an", "new", "our", "its", "missing", "existing"), and so is a list ("added
    SynthService and SynthCache" counts `add` for both);
  - the word is reduced to a base form by a short suffix list and its exceptions ("added" → `add`, "built" →
    `build`, "fixes" → `fix`, "wrote" → `write`, "relies" → `rely`); a word that isn't a verb form stays as written
    ("due", "because", "regression");
  - **a preposition or particle** right before B, from a closed list (`about`, `after`, `around`, `by`, `for`,
    `from`, `in`, `into`, `of`, `on`, `to`, `with`), takes the word before it, reduced the same way, and the key
    keeps both: "caused by" → `cause by`, "depends on" → `depend on`, "relies on" → `rely on`, "blocked by" →
    `block by`, "waits for" → `wait for`, "worked around" → `work around`, "due to" → `due to`, "because of" →
    `because of`, "regression from" → `regression from`, "read from" → `read from`. A verb with and without its
    particle is two keys: "fixed SynthIssue" is `fix`, "fixed by SynthFix" is `fix by`, with the opposite meaning;
  - a passive counts as its verb: "SynthService was added" → `add`;
  - **the holder must be the implied subject**: when another entity's term stands between the clause's start and
    the verb ("SynthService now calls SynthCache", on SynthStep), the use is counted as `other_subject`, never
    under the verb;
  - **a negated use** is counted as `negated`, never under the verb, exactly like `other_subject`: a negator anywhere
    in the clause before B, right before it included ("Never touched SynthService", "Did not fix SynthIssue", "Not
    caused by SynthService"). The negators are a closed list of whole words, in any case: `not`, `never`, `no`,
    `nor`, `neither`, `cannot`, `without`, `instead of`, `rather than`, and any word ending in `n't`. It over-matches ("Not sure, but
    added SynthService" is `negated` too, since a clause is cut only at the marks above): a lost use is acceptable,
    an edge stating the opposite of the fact isn't (PR #236's review);
  - **what a key may hold:** the verb comes from fact text, which agents write, and lands in every edge's
    `properties.verb` (item 5, MCP-visible). So a key is one or two words of lowercase ASCII letters (`a`-`z`), the
    second only from the particle list, at most 24 characters. Anything else (digits, markup, `TODO:`, an emoji, a
    quoted string, a third word) counts as `none`;
  - no word before B: the verb is `none`.
- **The shape** of a use is the holder's class and B's class, each one of: *issue* (Issue, Error), *knowledge*
  (the other knowledge types) or *code* (anything else that isn't a Project). Code to code never qualifies (item 1),
  so there are eight shapes: knowledge → code, issue → code, knowledge → issue, and so on.
- **What a run counts**, per verb and shape: uses, distinct pairs, distinct holders, the passive share, and per
  (holder type → mentioned type); plus the skip counts of item 1. They are written, with up to three example fact
  ids per verb, into the run's internal report (`relation_discovery_run`, listed in
  `MaintenanceReport::INTERNAL_REPORT_TYPES`, `maintenance_report.rb:4-9`, so `get_maintenance_reports`' enum
  doesn't change) as the phase goes, and into `relation_verbs` (item 3) when the phase ends (in a job right after it, outside the run's lock). Counts are recomputed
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
| "Blocked by SynthTask's migration.", on SynthStep | `block by`, knowledge → knowledge |
| "Caused by SynthCache's expiry.", on SynthIssue | `cause by`, issue → code |
| "Fixed by SynthFix's patch.", on SynthIssue | `fix by`, issue → knowledge (not a seed key: learned, if ever) |
| "Due to SynthCache dropping keys.", on SynthIssue | `due to`, issue → code |
| "Tested v2 of SynthService.", on SynthStep | `none`: "v2 of" holds a digit, outside a key's alphabet |
| "Never touched SynthService here.", on SynthStep | `negated` |
| "Did not fix SynthIssue yet.", on SynthFix | `negated` |
| "Not caused by SynthService.", on SynthIssue | `negated` |
| "Didn't add SynthCache.", on SynthStep | `negated`: a word ending in `n't` |
| "Used SynthCache instead of SynthService.", on SynthStep | `use` for SynthCache; `negated` for SynthService |
| "Limit the scope of the export.", on SynthTask (with `SynthExport::Scope`) | `skipped_plain_word` |
| "Removed SynthCache from SynthService.", on SynthStep | `skipped_removal` for both: a removal fact naming each |

*Spec:* `MentionWording` reads every row above to its key, and every phrase of answer 13 to its seed key (item
3's seed table), so a seed row can't silently match nothing.

## 3. Adopting a verb: one confirmation per verb

- **Storage:** `relation_verbs`, one row per (verb, shape): `status` (`counting`, `candidate`, `confirmed`,
  `suspended`, `ignored`), the mapping (`relation_type`, `direction`: from the holder or to the holder), the
  latest counts, `applied_count` and `reverted_count` over the last 90 days, `resumed_at` (item 5), the suggestion
  (`suggested_type`, `suggested_direction`, `suggested_similarity`, `suggested_from_verb`), `source` (`seed`,
  `learned`), who confirmed it and when. A new table (item 11).
- **A verb becomes a candidate** when its main shape has at least `relation_verb_min_count` of its uses (Steve's
  "bias", a setting) from at least `relation_verb_min_holders` distinct holders, both counted in that shape, and that
  shape holds at least `relation_verb_min_consistency` of the verb's uses (the measure of "consistent"; answer 14
  set 10, 3 and 70%, answer 28 lowers the count to 3). The edges of the bar:
  - **every bound is inclusive:** 3 uses, 3 holders, and 7 uses of 10 make a candidate;
  - **the denominator** is the verb's counted uses across every shape, which are qualifying uses only: pairs that
    passed item 1's checks. A use whose pair failed one (`skipped_related` and the rest), `negated`, `other_subject`
    and `none` aren't in it, so "70%" isn't "every time the word appears";
  - **the main shape** is the one with most uses; on a tie, the one with more holders, then the first in the fixed
    order knowledge → code, issue → code, knowledge → issue, knowledge → knowledge, issue → knowledge, issue →
    issue, code → knowledge, code → issue;
  - **when counts drop** before a confirmation (an agent linked the pairs meanwhile), a candidate below the bar goes
    back to `counting` at the end of the run, keeping its suggestion; a confirmed, suspended or ignored verb keeps
    its status whatever its counts, since those are decisions.

  The counts can't tell the direction; the suggestion does (below). `none`, `other_subject` and `negated` never
  become candidates.
- **The suggestion, by embedding similarity**, through the existing `EmbeddingService` (`embedding_service.rb:81`,
  `#embed`) and its configured endpoint:
  - each (verb, shape) is embedded once, as a short phrase of role words and the verb, never a name or a fact ("a
    work item added code", "an issue caused by code"): one call per (verb, shape), not per use. Whether 0.85 in this
    frame separates a verb from its opposite is measured before the kickoff (its item 10); if it doesn't, the frame
    changes, not the number;
  - against the **confirmed verbs** of the same shape: a verb at least 0.85 similar to one ("set up" next to a
    confirmed `add`) is suggested as that verb's mapping. This is also the **fallback measure**: such a verb becomes
    a candidate below the count, as a variant of the confirmed one, once it has **at least 3 uses from 2 holders** in
    that shape (a floor, inclusive, so one fact on one entity can't make a candidate);
  - otherwise against the **relation types' glosses**, one sentence per type ("code implements a work item: it is
    the implementation of it"; "a work item solves an issue"; learned types carry the gloss the operator wrote,
    item 4): the nearest type is suggested, with the direction its gloss reads in that shape;
  - with no embedding endpoint, the suggestion is the spelling-nearest type (`GraphVocabulary.suggestion`,
    `graph_vocabulary.rb:104-111`) and no verb comes up early;
  - gloss and phrase vectors are cached (by model and text): a (verb, shape) is embedded when it first reaches the
    early path's floor, and not again.
- **Where the confirmation lives:** the Relation types page under System › Background jobs
  (`/system/jobs/relation_types`, R1a) becomes **Relation vocabulary**, with a *Verbs* section above the types:
  - *candidates* first, each with its counts, its main shape and its (holder type → mentioned type) split, three
    example facts (operator only), and the suggested mapping preselected: **Confirm** (one click), **Change…**
    (another type, the other direction, or a new type, item 4) or **Ignore** (counted, never applied). **No verb
    maps to `part_of` or `relates_to`**, nor to a variant of either (answer 31): Confirm and Change… refuse them,
    Change… doesn't offer them, and no suggestion names them (neither has a gloss);
  - *confirmed* verbs with their applied and reverted counts, **Suspend** and **Change…**;
  - *suspended* verbs with why (item 5), **Resume** (sets `resumed_at`, so its counts restart from there, item 5) or
    **Change…**;
  - *counting* verbs below the bar, read-only.

  The Background jobs card is renamed with it and shows the counts ("2 verbs to confirm · 1 suspended · 94
  unmapped types"); Home shows one line when a verb waits or was suspended, which is the "exception" the operator
  sees. **No MCP tool confirms a verb:** confirmation is the operator's, so nothing changes for agents.
- A confirmation covers the verb in its main shape. The same verb in another shape is its own row, and comes up
  only if it reaches the bar there.
- **The seed (answer 13), as `MentionWording` keys it.** R3-2 writes one `relation_verbs` row per (key, shape)
  below, `source: seed`, `status: confirmed`: answer 13 is the confirmation. Answer 13's "work item" is a holder of
  class knowledge (Task, Step and the like) or, where the wording fits, issue. An Issue saying "Added SynthGuard"
  names the code that addresses it, so build keys take issue holders too; an Issue saying "Fixed SynthIssue2" doesn't
  solve it, so fix keys keep a knowledge holder; need keys run between any two work items.

  | Key | Answer 13's phrase | Shapes | Type | Direction |
  |---|---|---|---|---|
  | `add` | add | knowledge → code, issue → code | `implements` | to the holder: `SynthService implements SynthStep` |
  | `implement` | implement | knowledge → code, issue → code | `implements` | to the holder |
  | `build` | build | knowledge → code, issue → code | `implements` | to the holder |
  | `create` | create | knowledge → code, issue → code | `implements` | to the holder |
  | `introduce` | introduce | knowledge → code, issue → code | `implements` | to the holder |
  | `write` | write | knowledge → code, issue → code | `implements` | to the holder |
  | `fix` | fix | knowledge → issue | `solves` | from the holder: `SynthFix solves SynthIssue` |
  | `solve` | solve | knowledge → issue | `solves` | from the holder |
  | `resolve` | resolve | knowledge → issue | `solves` | from the holder |
  | `work around` | work around | knowledge → issue | `solves` | from the holder |
  | `cause by` | caused by | issue → code | `caused_by` | from the holder: `SynthIssue caused_by SynthCache` |
  | `due to` | due to | issue → code | `caused_by` | from the holder |
  | `because of` | because of | issue → code | `caused_by` | from the holder |
  | `regression from` | regression from | issue → code | `caused_by` | from the holder |
  | `need` | needs | the four between work items* | `depends_on` | from the holder: `SynthStep depends_on SynthTask` |
  | `require` | requires | the four between work items* | `depends_on` | from the holder |
  | `depend on` | depends on | the four between work items* | `depends_on` | from the holder |
  | `rely on` | relies on | the four between work items* | `depends_on` | from the holder |
  | `block by` | blocked by | the four between work items* | `depends_on` | from the holder |
  | `wait for` | waits for | the four between work items* | `depends_on` | from the holder |
  | `refactor` | refactor (answer 29) | knowledge → code | `modifies` | from the holder: `SynthStep modifies SynthService` |
  | `update` | update (answer 29) | knowledge → code | `modifies` | from the holder |
  | `touch` | touch (answer 29) | knowledge → code | `modifies` | from the holder |
  | `change` | change (answer 29) | knowledge → code | `modifies` | from the holder |

  \* knowledge → knowledge, knowledge → issue, issue → knowledge, issue → issue. That is 24 keys and 48 rows (12
  build, 4 fix, 4 cause, 24 need, 4 change). The `MentionWording` spec (item 2) pins each phrase to its key.
  `modifies` is a learned type (item 4), which R3-2 creates before it writes the change rows.

## 4. New relation types

A confirmation can map a verb to an existing type (the verb is then one more way to say it) or create a new
canonical type: "yes, definitely" (Steve). How a new type joins the vocabulary:

- **`relation_type_mappings`:** the new type is an accepted type, a row mapping it to itself, exactly as R1a's
  **accept** stores one (`relation_type_decision.rb:6-8`), plus its gloss in a new `description` column (item 11).
  The code constant `GraphVocabulary::RELATION_TYPES` doesn't change at runtime.
- **`modifies` is the first** (answer 29): R3-2 creates it this way, with its gloss, so the seed's change verbs
  (item 3) map to it.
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
    one of its variants: **no `relates_to`**, whose 0 of 143 left no sign that an untyped edge is wanted. Since
    answer 31 no verb maps to either of the two, whether by a new name or an existing type (item 3);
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
  both mappings in its `evidence` and the card's select offering both. Its signature is the pair key
  `relation_link|<lower id>|<higher id>` (a branch on `rule` in `compaction_review_service/signatures.rb`), the
  same key a revert writes, so a Dismiss suppresses the pair and a reverted pair never gets a row. `Dangling` dismisses it once any edge links the two; `AutoApplyRelationships`
  skips it.
- **Caps per run:** `relation_links_per_run` edges in all, and per verb and per mentioned entity (answer 15).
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
  sets. **A revert is a delete of the edge or an Undo of its run, only** (answer 19):
  - the run's change set undone (`change_sets.undone_at`): every edge of it;
  - a later delete of the edge **by a person or an agent**: **Remove**, `graph_delete` `delete_relation`, REST
    `DELETE`, or a person applying a `delete_relation` review row. A delete counts even when the edge was ended first:
    deleting is how graph_mem says an edge was wrong (R2, item 5). **graph_mem's own unattended deletes never count**
    (Graphy #219, round 2), since they don't mean "wrong":
    - an entity delete or merge (the kickoff pins how those are told apart);
    - a retype through review (`compaction_review_applier/relation_retype.rb:135-140`: destroy, then the same pair
      under the new type, `deletion_reason` "relation type canonicalized: replaced through review"), which is how
      mapping a learned type's variant onto a canonical type retypes discovery edges;
    - the integrity repairer's duplicate removal (`relation_integrity_repairer.rb:250-256`, reason "duplicate");
    - a scan's membership collision (`project_scanner/membership_sync.rb:53`) and the dependency retype
      (`relation_retype_dependency.rb:208`);
    - any delete whose transaction recreates an edge between the same pair.

    The kickoff reads them by `deletion_reason` and actor, and a spec row pins "a discovery edge retyped through
    review is not a revert and suppresses nothing".

  **An end is not a revert** (answer 19). An edge ended by anyone (an operator's **End…**, an agent's
  `end_relation`, R2-3's `AutoApplyRelationReview`, or the dream-state actor) was right when written and stopped
  being true. It adds nothing to `reverted_count` and suppresses nothing. The ended row itself keeps the rule off the
  pair (item 1, `skipped_ended`), so the rule doesn't write it again.

  For each revert:
  - **the pair is never proposed again**: a permanent suppression (`maintenance_report_suppressions`, the pair key
    `relation_link|<lower id>|<higher id>` of item 1, a new source `reverted` in
    `MaintenanceReportSuppression::SOURCES`, `maintenance_report_suppression.rb:9`), so it outlives the 90 days of
    audit rows. Re-adding the edge by hand stays the operator's or an agent's choice;
  - **the verb's `reverted_count` grows.** When reverted ÷ applied **reaches** `relation_verb_max_revert_rate`, with
    at least the minimum of applied edges (both inclusive, answer 15: 2 reverted of 10 applied suspends at 20%), the
    verb is **suspended**: its edges stop, the page and Home say so and why ("6 of 30 removed"). Both counts take the
    verb's edges applied in the last 90 days and after its `resumed_at`, if it has one.

  An Undo of a whole run counts every edge in it, so it can suspend several verbs at once; the page shows each
  one's removals. **Resume** sets `resumed_at` to now: the next run counts only the edges applied after it, so it
  doesn't suspend the verb again on the same reverts.
- **Undo:** the run's change set on System › Activity deletes its edges; a single edge goes with **Remove**
  (Explore or the *Last run* list) or `graph_delete` `delete_relation`. Both count as reverts; `end_relation`
  doesn't (answer 19).
- **Specs for the revert reading:**
  - an edge the operator removes is a revert: its pair is suppressed and its verb's `reverted_count` grows;
  - an Undo of the run reverts every edge in it;
  - an edge deleted with its entity (an entity delete or merge) is not a revert;
  - **an edge ended by the removal-fact policy (`AutoApplyRelationReview`) is not a revert and suppresses nothing**;
  - **an edge an operator ended is not a revert**, and neither is one an agent ended with `end_relation`;
  - an ended edge deleted later is a revert;
  - 2 reverts of 10 applied edges suspend the verb; 1 of 10 doesn't; 2 of 9 doesn't (under the minimum);
  - after **Resume**, the next run doesn't suspend the verb on the reverts from before `resumed_at`.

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
3. **Edges into knowledge aren't questioned either.** `validate_entity_relations` checks each entity's *outgoing*
   usage edges (`project_scan_validator.rb:363-388`), so 7.2 alone doesn't reach `SynthService implements
   SynthStep`: it leaves a code entity for a target no source file names, and `:377-383` would queue it for
   deletion on every scan. Validation also skips:
   - an edge whose `properties.source` is `relation_discovery`, like a code map edge (`:370`);
   - **any usage edge whose target is a knowledge-type entity, whatever its source**, an agent's own `SynthService
     implements SynthTask` too. With 7.2, answer 6's "leaves … edges of knowledge-type entities alone" covers the
     edges into them as well as out of them.

   *Specs:* a manual `SynthService implements SynthTask` queues no row; a discovery edge queues no row; a knowledge
   entity's own outgoing `depends_on` queues no row (7.2); a manual code-to-code `SynthService depends_on
   SynthCache` whose target the files no longer name is still queued, as today.

   *Found at R3-1's kickoff, for Steve's confirmation on its PR* ("Kickoff measurements", point 4): the scanner's own
   missing-entity pass (`project_scanner.rb`, `mark_missing_entities`), not the validator, queues a `delete_entity`
   row for every entity of the subtree the scan didn't find that has no active fact left, so every factless Task or
   Issue on each complete scan. R3-1 skips that row for a knowledge-type entity, behind the same setting, unless the
   scan has just obsoleted its last scan-written facts, or an earlier scan wrote one of its active outgoing relations
   (a knowledge item a scan created; the relations since the PR's first review).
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
  - answer 18 says which requests count.
- **The starter is `ScheduledRunCatchUpJob`, evolved** (not a second job): it keeps its boot grace, its resume of
  an interrupted run and its rule that a run the operator paused stays paused; it runs every 5 minutes instead of
  15. Its start rule changes from "the 3:00 slot was missed" to:
  - no activity for `scheduled_run_idle_minutes` (default 60), counted from the latest activity or the
    supervisor's start, whichever is later, so a machine just booted isn't idle;
  - no scheduled run started since the latest activity (one run per idle period), nor within the minimum gap
    (answer 16);
  - trigger `idle` in the run's details, next to `manual`, `catch-up` and `sql_import`
    (`scheduled_run_job.rb:35-38`).
- **Yielding when someone comes back:** when activity arrives while an idle-started run is going, the starter asks
  it to stop between steps (`ScheduledRunJob.stop!`; the compaction step pauses through its own pause, as today),
  marks it paused for activity, and resumes it at its step after the next idle hour. Only such a run is resumed by
  itself. Compaction also keeps pausing when an MCP tool writes (`CompactionValve`).
- **Resumes, fallbacks and the gap:**
  - **a resume isn't a new start.** A run paused for activity blocks a new one until it finishes: the next idle
    period resumes it at its step instead of starting another. The 6-hour gap (answer 16) counts from the run's
    first start;
  - **no compaction run starts at a fixed time any more** (answer 21), so the gap counts the scheduled run's starts
    only (answer 24: a compaction run the operator starts doesn't count); the catch-up's reading of compaction runs (`scheduled_run_catch_up_job.rb:154-157`) goes with its start rule;
  - **a run the operator paused stays paused and blocks new idle starts** until the operator resumes or cancels it,
    as the catch-up keeps "a run the operator paused stays paused" today (Graphy #219, round 2). A spec row: "an
    operator-paused run, then an idle hour: nothing starts, nothing resumes";
  - **the 24-hour fallback run** (answer 17) is a scheduled run like an idle one: it yields the same way, stopping
    between steps, and is resumed the way it started: after the next idle hour or, while no run has finished for 24
    hours, after 15 idle minutes;
  - **the fixed-time jobs left** (answer 21: the backups, garbage collection, the export cleanup) are single jobs,
    not a run with steps, and run as today. Compaction has no fixed time any more: it runs as a run's step, which
    yields through its own pause (`CompactionRun#request_pause!`, as `scheduled_run_job.rb:104` asks), or from the
    operator's **Start**.
  - *Specs:* paused for activity at 9:30 and idle again from 10:00: at 11:00 the paused run resumes and no new run
    starts; a run first started at 13:00, paused at 13:40 and resumed at 15:00 leaves the next new start at 19:00;
    the 24-hour fallback run stops between steps when a tool call arrives; a run the operator paused is never resumed
    by itself.
- **The fixed times and the catch-up rule** (answers 17 and 21): **R3-3 drops production's 3:00-5:30 entries** from
  `config/recurring.yml` (`:42-45`, `:46-49`, `:59-78`): dream-state compaction, the embedding backfill, keyword
  paths, the stale scan, the review policy, the maintenance report row cleanup and the change-set prune. The idle
  trigger also covers a host left on at night, so the fixed night times are redundant. It keeps the backups at 13:00
  and 17:00, garbage collection at 14:00, the hourly export cleanup and the starter, and adds the fallback for a day
  with no idle hour (answer 17). What reads the dropped entries:
  - **the run's steps** become `ScheduledRun::ORDER` itself, each behind its setting (`SETTINGS`), instead of every
    entry of this environment's `recurring.yml` section (`scheduled_run.rb:84-92`), so the dropped jobs stay steps. A
    step shows its `recurring.yml` schedule while it has one (the backups, garbage collection, the export cleanup),
    none otherwise. Development's section has no backup and no garbage collection, so its run gains those two steps,
    each behind its own setting (answer 26);
  - **`ScheduledRunCatchUpJob#due_since`** (`scheduled_run_catch_up_job.rb:115-117`) is the previous fire time of the
    compaction entry, the catch-up's "slot missed" rule; with no entry it would fall back to 20 hours ago
    (`OVERDUE_AFTER`). R3-3 removes it with that rule (`overdue_blocker`, `previous_slot`, `OVERDUE_AFTER`, `:34-35`,
    `:72-79`, `:109-133`): the idle hour, the 6-hour gap and the 24-hour fallback replace it;
  - **the review digest** reads the compaction entry for Review's inbox-zero line "Next compaction run …"
    (`ReviewDigest#next_compaction_at`, `review_digest.rb:77-84`; `review/_inbox_zero.html.haml:2`, `:12-13`). With no
    entry it is nil and production hides the line; an idle start has no next time to show, so R3-3 replaces the
    method and its line with the last maintenance run (answer 25): "Last maintenance run <finished at>, <done> of
    <total> steps done", read from the scheduled run's own row (`ScheduledRunJob.current`, its OperationProgress),
    shown only when a run has finished.
- **The setting:** `scheduled_run_catch_up_enabled` (`app_settings.rb:20`) keeps switching the automatic start on
  and off; its label and help say "Start the scheduled jobs when the machine is idle".

## 9. The other R3 rules

| Rule | Where it goes | Why |
|---|---|---|
| **Co-mention**: two entities named together in facts of a third, several times | later, after the mention rule has run with auto-apply | It reads the same paths, but it says the two share a context, not how they relate: there is no verb between them to learn. |
| **Embedding-near entities of different types** | later, after 1.98.0 | Nearness across types mostly means one thing typed twice, which is a merge question (dream state merges only the same type), not an edge, and it carries no verb either. It would use the vector plan's `VectorQuery` (step 3, PR D, 1.98.0) with exact queries: the ANN path is deferred, and PR C shipped no `vector_search_mode` ([`mariadb-vector-search-plan.md`](mariadb-vector-search-plan.md), step 2, "Decisions (Dec 2, 2026)"), and 506 entities don't need it. |
| **A two-hop path implying a missing edge** | out | A traversal already finds a two-hop path (`max_depth` 2 by default, `traverse_graph_tool.rb:21`), so a shortcut edge adds a second path, not knowledge; and `part_of`, the one transitive type, is already a tree. |

## 10. The MCP surface

No new tool, parameter, schema or review kind; `tools/list` and its snapshots don't change. Tool counts stay
12 / 9 / 22. The changes are in the data the rule writes and in what existing rows carry.

### MCP-visible changes, for Steve's approval

**Steve approved all six entries on 2026-12-02** (#219, answer 20), ahead of the PRs that ship them. Each PR's review
checks that what it ships matches its entries: R3-1 entry 5 but its last clause; R3-2 entries 2 and 3 (a learned type
exists from R3-2 on); R3-3a entries 1 and 4 and entry 5's last clause; R3-3b entry 6 (answer 32). Answers 6 and 7
approved the design; answer 20 this list.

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
   entities; neither a discovery edge nor any usage edge into a knowledge-type entity is queued for deletion; a scan
   doesn't dismiss the exception rows.
6. **When maintenance runs:** the scheduled run starts after an idle hour and stops when a tool call arrives, so
   compaction no longer runs at 20 minutes after boot while an agent works. No output changes; an agent sees it
   only as fewer pauses and fewer concurrent jobs.

**Beyond the six, for Steve's confirmation on R3-1's PR:** `scan_project` no longer queues a `delete_entity` row
for a knowledge-type entity the scan didn't find, unless the scan has just obsoleted its last scan-written facts,
or an earlier scan wrote one of its active outgoing relations (item 7, after point 3).

**Not MCP-visible:** the Relation vocabulary page and every confirmation (operator only), the settings, the
internal run report, the activity stamps and the trigger. `dream_state_status` and `get_maintenance_reports`' enum
are unchanged. Agent text: the skill reference's "Project Scan Validation" section
(`skills/graph-mem-mcp-toolset/references/maintenance.md:7-52`) says that knowledge entities are left alone (answer 6);
agent text, not served over MCP.

## 11. Settings, migrations and docs

- **Settings** (rails-settings-cached, no migration; `docs/app_settings_reference.md`):
  - `discovery_knowledge_types` (R3-1): comma-separated, matched by canonical type, case-insensitively, as
    `dependency_like_types` is (`app_settings.rb:151`; `DependencyLikeTypes`, whose list handling the kickoff reuses
    rather than copies). Its default is answer 27's, checked against production's types at the kickoff. A blank
    list turns the rule off and has validation check every entity, as today;
  - `relation_verb_min_count`, `relation_verb_min_holders`, `relation_verb_min_consistency` (R3-2; answers 14 and 28:
    3, 3 and 70%);
  - `relation_links_auto_apply` (default off), `relation_links_per_run`, `relation_verb_max_revert_rate` (R3-3a;
    answer 15); the per-verb and per-entity caps and the minimum of applied edges are constants;
  - `scheduled_run_idle_minutes` (default 60) and the minimum gap (R3-3b; answer 16).
- **Migrations: two, outside the graph tables.**
  - R3-2: `relation_verbs` (item 3; unique on verb and shape) and a nullable `description` on
    `relation_type_mappings` (item 4);
  - R3-3b: `activity_marks` (item 8).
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

## R3-0. Compaction in time slices

Added by answer 23, first in the train. File:line references here are to `62e40e7c` (1.98.0).

- **The problem.** Production's daily maintenance run fans out into about 1,030 `DreamStateCompactionJob` jobs a
  day, all enqueued within about 55 seconds:

  | UTC day | Jobs |
  |---|---|
  | 2026-12-01 | 1,030 |
  | 2026-12-02 | 1,032 |
  | 2026-12-03 | 1,032 |
  | 2026-12-04 | 1,033 |

  That is one compaction run a day, about 1,027 `entities_processed` and no errors, on a graph of 509 entities. The
  cause is `DreamStateCompactor::BATCH_SIZE` (`DREAM_STATE_BATCH_SIZE`, default 1, clamped 1..50,
  `dream_state_compactor.rb:23`): each job processes one entity of one phase, then enqueues the next
  (`dream_state_compaction_job.rb:46-51`). The count grows with the graph: at 50k entities, about 100k Solid Queue
  rows and over an hour of per-job overhead.
- **Why not a larger batch.** A batch runs inside `run.with_lock`, whose transaction wraps the whole batch, and
  takes the membership lock first in `orphans` and `tree_walk` (`DreamStateCompactor.with_membership_lock`). One
  entity per batch keeps that transaction, the run row's lock and the membership lock short, and a pause request
  (`CompactionValve`, the operator's **Pause**, `ScheduledRunJob.stop!`) is honoured after every entity. A larger
  batch would hold all three for the whole batch.
- **The slice.** `DreamStateCompactionJob#perform` loops. Each iteration is today's unit of work: the membership lock
  when the phase needs it, `run.with_lock`, one `process_batch!`, the locked-phase re-check. Then the job reads the
  clock. It loops while the result is `:continued` and the slice isn't used up; a slice that ends with work left
  enqueues one follow-up job, as today. The slice is `DreamStateCompactionJob::SLICE_SECONDS`, 2 seconds by default,
  `DREAM_STATE_SLICE_SECONDS` in the same style as the batch size (whole seconds, clamped 0..30).
- **No lock lasts longer.** Each iteration takes and releases its locks, so no transaction and no hold of the run
  row or the membership lock lasts longer than one of today's batches, and a pause request waits for the run row no
  longer than today. Pause and stop are honoured between entities and between iterations; the phase is read fresh
  at every iteration, so a run that moves into a membership phase takes the membership lock at its next iteration.
- **Everything else as today:** the preflight integrity sweep once per run; a `ProjectMembership::LockTimeout`
  retried after `LOCK_RETRY_WAIT`; a failure marking the run failed and failing its OperationProgress; the review
  policies enqueued once on completion; the per-entity progress broadcasts; the `relation_types` and
  `dependency_edges` batches; and how `ScheduledRunJob` and `CompactionRunner` see a live compaction job
  (`unfinished("DreamStateCompactionJob")`, `compaction_job_live?`), which fewer, longer jobs keep true for the
  whole run.
- **The rollback switch:** `DREAM_STATE_SLICE_SECONDS=0` is one batch per job, today's behaviour, with no code
  change: `docker-compose.yml` passes it to the app with its default, so `.env` and `bin/up` apply it; a blank or
  non-numeric value means the default (Graphy, #230).
- **Measured** on the test database with a synthetic graph of about 500 entities: the jobs per full run and its wall
  time, at slice 0 and at the default slice (R3-0's PR).

## Order, size and version

R3-0, then four PRs (answer 32 splits R3-3 in two); only R3-3b carries a version. Answer 23 puts a housekeeping PR
after R3-0 and two independent PRs after R3-3b; they aren't R3 and have no row here. Answer 33 releases 1.99.0 with
R3-3b, so the two independent PRs follow the release under `[Unreleased]`, for the next version. Answer 30 puts the
`tree_walk` fix right after R3-1; it isn't R3 either, but its row says why it comes there.

| PR | What | Size (with specs) | Version |
|---|---|---|---|
| **R3-0** | Compaction in time slices ("R3-0"): `DreamStateCompactionJob` runs batches for about 2 seconds per job, `DREAM_STATE_SLICE_SECONDS`, 0 the rollback switch; its specs; `docs/dream_state.md` | about 400 | none, CHANGELOG under `[Unreleased]` |
| **R3-1** | The scan side (item 7, 1 to 3): the path refresh after a scan, validation leaving knowledge entities alone and never questioning a discovery edge or an edge into a knowledge entity; the `discovery_knowledge_types` setting; `docs/architecture.md`, the skill reference. Its review checks it ships the approved MCP entry 5 but its last clause (item 10) | about 700 | none, CHANGELOG under `[Unreleased]` |
| **`tree_walk` fix** | Answer 30: the `tree_walk` phase stops building its entity list with one query per entity, on every batch (`CompactionTraversal#tree_walk_ids`); after the copy's scan it took 190 s instead of 4.56 s ("Kickoff measurements", 9), so it lands before R3-2 adds work to every run. Measured on the copy (607 entities, 596 child edges): building the list took 381 ms in 596 queries before and 1.7 ms in 3 after, the same ids in the same order | small | none, CHANGELOG under `[Unreleased]` |
| **R3-2** | Counting and learning (items 1 to 4): `MentionLinks`, `MentionWording` and its example specs, the counts and the run report, the `relation_verbs` migration and model, adoption, the embedding suggestions and glosses, the seed (answers 13 and 29), `RelationVocabulary` and its readers, the new-type path with its refusals and **Map here**, `modifies` (answer 29), the Relation vocabulary page, card and Home line; `docs/dream_state.md`. Its review checks it ships the approved MCP entries 2 and 3 | about 2,650 | none |
| **R3-3a** | Writing (items 5 and 7.4): auto-apply with its caps, the change set and the digest, the exception row, the revert reading, the suppressions and the suspension; a scan leaves the exception rows alone; `docs/guides/ui-guide.md`'s *Last run* list, Remove and suspension line. Its review checks it ships the approved MCP entries 1 and 4 and entry 5's last clause | about 2,000 | none, CHANGELOG under `[Unreleased]` |
| **R3-3b** | The idle trigger (item 8): the `activity_marks` migration, the stamps, the idle start, the yield and resume; production's night entries dropped and the steps read from `ScheduledRun::ORDER` (answer 21); the advisory lock in `FactKeywordsJob#perform` (answer 23); `docs/guides/ui-guide.md`'s trigger parts; the 1.99.0 release (answer 33). Its review checks it ships the approved MCP entry 6 | about 1,000 | **1.99.0**, shipped |

- **Why this order:** the scan side is small, independent and makes a production scan safe on its own. Counting
  and confirmation come before anything writes edges, so the first release's runs already show the verbs Steve will
  confirm; auto-apply ships off and needs only a Settings change. The trigger lands in the same release as
  auto-apply, right after it (answer 32), since both change what an unattended run does.
- **If R3-2 passes the ~3,000-line stop,** the new-type path moves to R3-3 (learned verbs then map only to existing
  types until the release), and `modifies` with its four seed rows (answer 29) move with it.
- **Against the vector search train:** **C → E → D → G → H → I** (1.98.0), then **R3-0 → housekeeping → R3-1 →
  the `tree_walk` fix → R3-2 → R3-3a → R3-3b** (1.99.0, answers 23, 30, 32 and 33), then **the two independent PRs**,
  under `[Unreleased]`, for the next version (answer 33).
  R3 runs no vector query, so it needs nothing from 1.98.0; its embeddings are a handful of short phrases through
  `EmbeddingService`, compared in Ruby. Two contacts: PR I moves v2's `max_schema` before R3's migrations do, and
  the embedding-near rule (item 9) would use D's `VectorQuery`. The vector plan's release table listed R3 as
  unnumbered; R3-1's kickoff wrote 1.99.0 there.
- **Version:** `lib/graph_mem/version.rb` is 1.97.0 and 1.98.0 is the vector train's, so R3 is **1.99.0**. R3-3b's
  kickoff confirms it (answer 32), then runs `bin/rails graph_mem:sync_skill_version`. Answer 33 confirms it: 1.99.0
  is released with R3-3b, and the two independent PRs of answer 23 are not in it. Each PR stays under the ~3,000-line
  stop, with the usual push-and-continue checkpoints.

## Measure before the kickoff

The rule's input appears after a scan (see "Measurements"), so it is sized twice: on production now, and on a copy
after a scan of graph_mem (answer 7). Counts only, read-only on production; any script is a throwaway, never
committed.

**On production, now:**

1. The 58 no-edge pairs in full, by type pair (including the 12 the brief didn't list), and for each: a knowledge
   end or code to code; the term shape that named B (full name, shaped alias, plain word); one `part_of` chain;
   an ended edge between them.
2. Their verbs, by item 2's reading and shape: how many distinct verbs, how many uses the seed (answer 13) would
   cover, and how many verbs each preset of answer 14 would make candidates.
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

**Anywhere, with production's embedding model** (`nomic-embed-text` by default, `embedding_config.rb:5-10`), no graph
needed:

10. **The embedding frame.** The seed keys and a short antonym list (add/remove, fix/break, enable/disable,
    build/drop) embedded in item 3's frame ("a work item added code" against "a work item removed code"), with
    their similarities: each antonym pair, and each antonym against the nearest seed key.

**What the kickoff does with it:**

- **An antonym at or above 0.85 in the frame:** the frame changes (the verb alone, or the verb with the mentioned
  role only) and is measured again; answer 14's 0.85 stays.
- **No verb but the seed's passes answer 14's bar on the copy:** the kickoff proposes a lower count, or more seed
  verbs, before R3-2 starts.
- **The seed covers under a third of the qualifying uses:** the change verbs ("update", "refactor") are shown with
  their counts, for Steve to confirm them first in the vocabulary.
- **The validation rows for knowledge entities on the copy** (scanned before R3-1) say what R3-1 saves; production
  waits for R3-1 whatever the count (answer 7).
- **Plain-word mentions under a quarter of all mentions:** the kickoff says whether the filter can admit a
  capitalized single word; above, it stays as planned.
- **More than 10 name variants:** a scan-side matching item is planned after R3.
- **Fewer than one idle hour a day:** answer 17's fallback matters more than the idle rule; the kickoff says so.
- **A different default for `discovery_knowledge_types`** if production's types say so.

## Kickoff measurements (2026-12-04)

Taken at R3-1's kickoff on `c7bcee84`, counts only: production read-only (509 entities, 3,765 active facts), and a
copy, the graph_mem Project exported with graph_mem-sql into a scratch database on a development machine and scanned
there. The numbers follow "Measure before the kickoff".

| # | What | Count |
|---|---|---|
| 1 | No-edge pairs on production (58 on 2026-12-02) | 55: 44 with a knowledge end, 11 code to code |
| 1 | ... the term that named B | full name 38, a shaped spelling that matches only without case, spaces, `_` and `-` 11, a shaped alias 4, a plain word 2 |
| 1 | ... top type pairs | Step→CodeItem 10, Step→Task 7, Task→ViewModel 6 |
| 2 | Qualifying uses on production, with a verb, distinct verbs | 49, 28, 16 |
| 2 | ... top verbs | `refactor` 10 (1 holder), `part of` 3, `fix` 2 |
| 2 | ... the seed's share; candidates at 10 / 3 / 70% and at 3 / 3 / 70% | 4.1%; 0 and 1 (`part of`) |
| 3 | Idle hours on each full up day, MCP only (the host is up about ten hours on weekdays) | 2.2 to 8.4 |
| 3 | Compaction runs in 30 days, in the 3:00 slot | 14, 0 |
| 4 | Stale paths on production | 12 facts |
| 5 | The copy's scan, code map only (no model was reached, see below) | 501 s; 520 entities created (503 by the code map, 17 by the deterministic fallback), 780 relations, 563 facts, 0 type mismatches |
| 5 | Global entities named like a new code entity | 0 |
| 6 | Name variants; name clashes with global entities | 0; 0 |
| 7 | The scan's validation rows | 263; 209 (79%) on knowledge-type entities: 138 `delete_observation`, 70 `move_observation`, 1 `delete_entity` |
| 8 | graph_mem's no-edge pairs: as imported, after a refresh, after the scan and a refresh | 29, 31, **336** |
| 8 | ... qualifying uses, the same three times | 28, 37, **191** |
| 8 | ... after the scan: plain-word mentions; the seed's share; candidates at 10 / 3 / 70% and at 3 / 3 / 70% | 64.2%; 3.7%; 0 and 3 (`update`, `test`, `part of`) |
| 9 | Phase 5 before and after the scan | 1.56 s, 11.41 s (about 18.5 ms per entity, linear) |
| 9 | ... its `tree_walk` before and after | 4.56 s, **190 s** (52 → 313 ms per entity) |
| 10 | Antonym pairs in the frame (`nomic-embed-text`) | enable/disable 0.903; fix/break 0.887 (issue frame), 0.854 (code frame); add/remove 0.822; build/drop 0.769 |
| 10 | ... an antonym against its nearest seed key | enable→implement 0.915, break→fix 0.887, break→write 0.878 |
| 10 | ... the lowest similarity within a seed group | cause 0.761, need 0.749 |

What the kickoff does with them, point by point:

1. **An antonym at or above 0.85: yes** (enable/disable, fix/break). R3-2 changes the frame (the verb alone, or with
   the mentioned role only) and measures again; answer 14's 0.85 stays.
2. **No verb passes answer 14's bar,** on production or on the copy: answer 28 lowers the count to 3.
3. **The seed covers under a third** (4.1% on production, 3.7% on the copy after the scan). The change verbs went to
   Steve first: `refactor` (10 uses, 1 holder), `update` (3 uses from 3 holders, on the copy), `touch` (3), `change`
   (1). Answer 29 seeds them.
4. **79% of the copy's validation rows are on knowledge entities:** R3-1 doesn't queue the validator's 208. The
   209th, the `delete_entity`, comes from the scanner's missing-entity pass, not the validator, so item 7 doesn't
   cover it; R3-1 looks into it.
   *Measured again on R3-1's branch (2026-12-08):* a fresh export of the same project, scanned the same way with
   `main`'s code and with R3-1's. The 263 rows are the same; with answer 27's list (`Documentation` added, 8 more
   rows) 217 are on knowledge entities: 144 `delete_observation`, 72 `move_observation`, 1 `delete_entity`.
   R3-1's scan queues the other 46, all on code entities and identical in both runs.
5. **Plain words are 64.2% of the mentions after the scan,** above a quarter: the filter stays as planned.
6. **No name variants:** no scan-side matching item.
7. **Idle time is enough:** every full up day had an idle hour, so the idle rule fires daily; answer 17's 24-hour
   fallback matters after days off. No compaction run started in the 3:00 slot: the host is off at night (answer 21).
8. **`discovery_knowledge_types`:** the default matches 343 of the 509 entities; Documentation (6) is the one type
   with weight to add (answer 27).

Found on the way:

- **The antonym frame changes in R3-2** (point 1), as this plan foresaw; R3-2 measures it again.
- **graph_mem's own source holds 17 files of token-shaped text,** so the anonymizer refuses the scan parts that
  carry them (`collision`): on the copy, part 1 was refused the cloud model, and a production scan of graph_mem would
  be refused it for the same reason. Production's graph_mem root also has no `cloud_root`.
- **The scan LLM's 120 s timeout is too short** for Devin and for Ollama's gemma3:4b on graph_mem's parts: on the
  copy part 2 timed out on Devin, and gemma3:4b twice, so the deterministic fallback wrote the 17 items.
- **`tree_walk` rebuilds its whole entity list for every batch,** so its cost per entity grew about 6x with the
  scan's 520 entities (point 9): answer 30.

## R3-2 measurements (2026-12-08)

**The frame** (kickoff point 1), on `nomic-embed-text`, short phrases only; the highest antonym pair (add/remove,
fix/break in the issue and code shapes, enable/disable, build/drop) and the seed groups' pairs at or above 0.85:

| Frame | Example | Highest antonym | Antonym nearest a seed key | Within-group pairs >= 0.85 (of 48) |
|---|---|---|---|---|
| A: holder, verb, mentioned (kickoff) | "a work item added code" | 0.903 (enable/disable) | enable→implement 0.915 | 32 |
| B: the key alone | "add", "cause by" | 0.649 | enable→require 0.625 | 2 |
| **C: the key, the mentioned role** | "add code", "fix an issue" | **0.806** (fix/break) | break→fix 0.806 | **11** |
| D: "to" + the key + the mentioned role | "to add code" | 0.818 (fix/break, code) | break→fix 0.812 | 11 |

R3-2 uses C: every antonym under 0.85 and, tied with D, the most within-group pairs (fix 5 of 6, cause 3 of 6, need
3 of 15, build and change none). A within-group pair at 0.85 is rare in any frame that separates antonyms, so the
early path seldom fires and the suggestion is a preselection the operator confirms. Against the glosses, frame C's
nearest type is the seed's type for 18 of the 24 seed keys (the build keys split between `implements` and
`tested_by`, `touch` reads `tested_by`).

**The copy** (the kickoff's scanned copy, cloned; phase 5's counting only, the second of two runs, after two wording
fixes the first showed: a list closed by ", and", and a bare "or" before a name): 606 entities in 3.8 s, plus 0.7 s to write the counts and decide; 193 qualifying uses, 90 with
a verb key (56 distinct verbs, 58 (verb, shape) rows), 81 of them knowledge → code. Skips: `skipped_plain_word` 343,
`skipped_code_pair` 88, `none` 68, `other_subject` 35, `skipped_related` 6, `skipped_removal` 6, the others 0. The
seed covers 24 of the 90 uses (27%; `refactor` 10, `update` 3, `touch` 3). At 3 / 3 / 70% two verbs are candidates:
`test` (knowledge → code, suggested `tested_by`) and **`part of`** (knowledge → knowledge, 3 uses from 3 holders,
suggested `depends_on` as a variant of `need` at 0.867). No verb became a candidate by the early path alone.
Confirming `part of` as `part_of` would have had R3-3's auto-apply write ownership edges: answer 31 rules it out.

## Answers (Steve, 2026-12-02)

The first draft asked eight questions. Steve reviewed it and **changed the design**: the shadow, trial and on
modes fed the Review queue one row per edge, and he wants maximum automation, with review by exception. He approved
the redesign below, which supersedes the first four questions, and took the recommendation on the other four (5 to
8, the last adapted).

1. **Superseded: what an untyped mention does** (the draft: count it, never queue it). Every mention is counted
   under its verb (item 2); a verb gets a relation only through one confirmation or the seed (item 3, answer 13).
2. **Superseded: the build edge's type and direction** (the draft: `implements`, code → work item, or a new
   `modifies`, or `implements` the other way). Decided per verb at its confirmation (item 3); the seed vocabulary
   decides day one (answer 13).
3. **Superseded: how a sample is judged** (the draft: shadow, then a trial of review rows). No per-edge review:
   one confirmation per verb, with an embedding suggestion as its default choice (item 3), then automatic edges
   suspended by their reverts (item 5).
4. **Superseded: the bar to turn the rule on** (the draft: 60% of 30 resolved rows). Replaced by the adoption
   threshold, Steve's "bias", and the revert threshold (answers 14 and 15).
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
13. **The seed vocabulary: four mappings, confirmed by this answer** (as recommended; item 3):
    - build verbs (add, implement, build, create, introduce, write), a work item naming code → `implements`, code → work item;
    - fix verbs (fix, solve, resolve, work around) naming an Issue or Error → `solves`, work item → issue;
    - cause phrases (caused by, due to, because of, regression from) on an Issue naming code → `caused_by`, issue → code;
    - need phrases (needs, requires, depends on, relies on, blocked by, waits for) between two work items → `depends_on`, from the holder.

    Change verbs ("update", "refactor", "move") are left to learning (**amended by answer 29**: refactor, update,
    touch and change are seeded as `modifies`). Its concrete rows, keyed as `MentionWording`
    reads the phrases, are item 3's seed table (Graphy, #219); the meaning is unchanged.
14. **A verb becomes a candidate at 10 uses in its main shape, from 3 different holders, that shape holding 70% of its
    uses;** a verb at least 0.85 similar to a confirmed one comes up earlier, as its variant (as recommended; item 3).
    **Amended by answer 28:** 3 uses.
15. **Run limits:**
    - at most 100 edges per run, 25 per verb and 10 per entity named;
    - a verb is suspended when 20% of its edges of the last 90 days were reverted, counted from 10 edges (as recommended; item 5).
16. **The idle hour starts a run once per idle period, at most once every 6 hours** (as recommended; item 8). A new run
    needs new activity, then another idle hour, and 6 hours since the last start.
17. **The idle rule replaces the catch-up's start rule:**
    - the fixed times of production's `config/recurring.yml` stay as a fallback (**amended by answer 21**: the
      3:00-5:30 entries go);
    - after 24 hours with no run, the first 15 idle minutes start one;
    - the idle hour counts from the boot too (as recommended; item 8).
18. **Activity is MCP tool calls, operator-UI requests except its live polls, and REST API requests** (as recommended;
    item 8).
19. **A revert is a delete of the edge or an Undo of its run, only** (Steve, on Graphy's finding in #219). Ending an
    edge, by anyone (an operator's End…, an agent's `end_relation`, R2-3's `AutoApplyRelationReview`, or the
    dream-state actor), means it stopped being true: it is not a revert and suppresses nothing (item 5).
20. **Steve approved all six MCP-visible entries of item 10 on 2026-12-02** (#219), ahead of the PRs that ship them;
    each PR's review checks that it ships what was approved.

Answers 21 to 26 came on 2026-12-04, after the plan merged (#219):

21. **R3-3 drops the 3:00-5:30 entries of production's `config/recurring.yml`** (Steve, 2026-12-04; item 8). The
    production host is never on at night, and the idle trigger also covers a host left on at night, so the fixed night
    times are redundant:
    - dropped: dream-state compaction, the embedding backfill, keyword paths, the stale scan, the review policy, the
      maintenance report row cleanup and the change-set prune;
    - kept: the backups at 13:00 and 17:00, garbage collection at 14:00, the hourly export cleanup and the starter;
    - the run's step list moves from every entry of `recurring.yml` to `ScheduledRun::ORDER` itself, with `SETTINGS`;
    - this amends answer 17's "fixed times stay as a fallback". Item 8 says what R3-3 does with the catch-up's
      `due_since` and the review digest's next compaction time, which read the compaction entry.
22. **The run starts after an idle hour, not at boot** (Steve, 2026-12-04; answer 17, confirmed again). On 2026-12-04
    the boot-time run's judge calls held the host bridge's devin profile while inline summaries arrived, which got
    `bridge_busy`. The boot catch-up's start rule goes, as planned; its resume of an interrupted run stays.
23. **The train, in this order** (Steve, 2026-12-04); all of it ships as 1.99.0 unless Steve splits it:
    1. R3-0, compaction in time slices ("R3-0");
    2. a housekeeping PR:
       - a spec capping every tool description at 2,048 characters;
       - the stale `search_entities` line in `docs/operator/embeddings.md`;
       - removing the unused `dm-*` rules in `app/assets/stylesheets/graph.css` and the unused `test/` folder;
       - pruning `docs/plans/ideas/further_development_ideas.md`;
       - moving `docs/plans/ideas/realtime_operation_progress_todo.md` to done, its three open items carried to the
         backlog;
    3. R3-1 → R3-2 → R3-3, where R3-3 also gets a database advisory lock in `FactKeywordsJob#perform`: the scheduled
       run's `perform_now` skips `limits_concurrency` (`fact_keywords_job.rb:12`), so the step can overlap a queued
       job; whichever path doesn't get the lock skips;
    4. two independent PRs (**amended by answer 33**: after the 1.99.0 release, for the next version):
       - operator UI: a number typed on the Search page opens that entity id; Activity feed filters (kind, actor,
         tool); an app-wide "?" keyboard help overlay;
       - a graph stats page on one shared stats service, replacing the copies in `GetGraphStatsTool`,
         `Api::V1::MaintenanceController#stats` and `MaintenanceDashboardSnapshot#graph_stats`, with the tool's output
         byte-identical.
24. **Only the scheduled run's starts count toward the 6-hour gap** (Steve, 2026-12-04; item 8): a compaction run the
    operator starts from the Dream state card doesn't block the next idle run, whose compaction step then runs again
    (about a minute at production's size since R3-0), and its other steps run too.
25. **Review's inbox-zero line shows the last maintenance run** instead of the next 3:00 compaction (Steve,
    2026-12-04; item 8): when it finished and how many of its steps were done, from the scheduled run's own row.
26. **One step list in every environment** (Steve, 2026-12-04; item 8): `ScheduledRun::ORDER`, each step behind its
    own setting, so development's run gains the backup and garbage collection steps.

Answers 27 to 30 came on 2026-12-04, at R3-1's kickoff, from its measurements ("Kickoff measurements"):

27. **`discovery_knowledge_types` defaults to Task, Issue, PossibleSolution, Step, Feature, BestPractice, TaskList,
    Workflow, ProjectPlan, Error and Documentation** (Steve, 2026-12-04; items 1 and 11): the plan's list plus
    Documentation, the one type the measurements gave weight to add.
28. **R3-2's candidate bar is 3 uses, from 3 holders, the main shape holding 70%** (Steve, 2026-12-04; item 3). This
    amends answer 14's 10 uses; its 3 holders, its 70% and its 0.85 similarity stay. At 10 uses no verb passed, on
    production or on the copy.
29. **A seed group of change verbs: refactor, update, touch and change → `modifies`** (Steve, 2026-12-04; item 3), a
    work item naming code, from the holder: `SynthStep modifies SynthService`. `modifies` is a new relation type,
    knowledge → code, which R3-2 creates through its new-type path (item 4) before it writes the four seed rows. This
    amends answer 13, which left the change verbs to learning ("move" still is).
30. **The `tree_walk` fix is a small PR right after R3-1** (Steve, 2026-12-04; "Order, size and version"). The phase
    rebuilds its whole entity list for every batch (`CompactionTraversal#tree_walk_ids`); on the copy it went from
    4.56 s to 190 s after the scan.
31. **A verb can't map to `part_of` or `relates_to`**, nor to a variant of either (Steve, 2026-12-08; items 3 and 4).
    The mention rule counts only pairs outside the holder's `part_of` chain, and every project member already has a
    parent, so a verb applied as `part_of` would be refused by the single-parent rule or would move the entity, and
    its revert couldn't work, since a `part_of` can't be ended (R2). Ownership stays with today's writers: agents,
    the scan and the orphan phase. Confirm and Change… refuse both, Change… doesn't offer them, and no suggestion
    names them. On the copy the `part of` candidate's suggestion was `depends_on`, which stays possible.
32. **R3-3 ships as two PRs** (Steve, 2026-12-09; "Order, size and version"):
    - R3-3a, "writing": item 5, item 7 point 4, and the MCP entries 1 and 4 and entry 5's last clause (item 10). No
      version: its CHANGELOG lines go under `[Unreleased]`;
    - R3-3b, "the idle trigger": item 8, the `FactKeywordsJob` advisory lock (answer 23), MCP entry 6 and
      `docs/guides/ui-guide.md`'s trigger parts. It carries the **1.99.0** release.
33. **1.99.0 is released with R3-3b** (Steve, 2026-12-09; "Order, size and version"). The two independent PRs of
    answer 23 (the operator UI items, and the graph stats page) follow it under `[Unreleased]`, for the next version.

## Questions for Steve

None open: the draft's eight questions and the redesign's six are answered (see "Answers", 1-18), and so is the
one Graphy's first review of this plan raised (19). Answers 21 to 33 amend the merged plan.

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
  only when the run starts and that it yields, plus answer 21: production's night entries go, and the steps are read
  from `ScheduledRun::ORDER` (so development's run gains the backup and garbage collection steps, item 8).
- Nothing here weakens the `/mcp` lockdown, the anonymizer or the cloud gate.

## As built (R3-3b)

The idle trigger shipped as item 8 says. Choices item 8 and answers 16 to 18 left open:

- **Trigger and flags.** Idle and 24-hour fallback starts both record the trigger `idle`; `catch-up` stays readable
  on older rows. A run the starter started or resumed carries `yields: true`; the yield sets `paused_for: "activity"`
  and the status line "Paused for activity at: <step>"; a resume stamps `resumed_at`, so only activity after it
  stops the run again. The operator's Resume clears `yields` (that run finishes); the operator's Stop clears
  `paused_for` (that run waits for the operator).
- **A yielding run cut off by a shutdown** is paused for activity and resumed by the idle rule, the way it started;
  a run the operator started is resumed at once, as the catch-up did.
- **The gap** is a setting, `scheduled_run_min_gap_hours` (6, 1 to 24), next to `scheduled_run_idle_minutes` (60,
  15 to 720), both on Settings › Feature Flags. It counts the first start (`started_at`) of every scheduled run,
  the operator's and an SQL import's included; compaction runs don't count (answer 24).
- **The fallback** applies while no scheduled run has *completed* in the last 24 hours: the idle time needed, for a
  start or a resume, becomes the smaller of the setting and 15 minutes. "One run per idle period" and the gap still
  hold.
- **One run per idle period** needs activity after the last start; with a past run and no activity ever recorded,
  nothing starts.
- **Polls** that don't stamp: `System::JobsController#cards`, `ReviewController#live` and
  `Api::V1::ScanProjectsController#show`. Only signed-in UI requests and authenticated REST requests stamp (the
  API's after its own authentication); the login page never does. `activity_marks` has `source` and `active_at`
  only, written with an upsert that never moves a time back.
- **Kept names:** the recurring key `scheduled_run_catch_up`, the class `ScheduledRunCatchUpJob` and the setting
  `scheduled_run_catch_up_enabled` (relabelled), so nothing outside the app has to follow.
- **A wake from sleep counts as a boot** (Graphy's round 1 on the R3-3b PR). A suspended host keeps its Solid Queue
  supervisor, whose start is from before the sleep, so the starter remembers its own last tick (`activity_marks`
  source `starter`); a tick more than 15 minutes after it (three ticks missed, above
  `SolidQueue.process_alive_threshold`) records a wake (source `wake`). The wake restarts the boot grace and the idle
  period, as a supervisor's start does; it is never activity (not for one run per idle period, nor for a yield).
  After round 2, the gap is measured between the ticks' enqueue times (a tick busy workers perform late is no wake),
  and the boot grace holds back starts, resumes and cut-off runs only: a going run yields at once, even after a wake.
- **`FactKeywordsJob`'s lock** is `GET_LOCK('graph_mem.fact_keywords:<database>', 0)`: a run that doesn't get it
  returns 0 at once.
