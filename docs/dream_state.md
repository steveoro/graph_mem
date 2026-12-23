# Dream-State Compaction

GraphMem's **dream-state** mode is a background compaction pipeline that periodically optimizes the knowledge graph while MCP clients are idle or between batches. It canonicalizes stored relation types, proposes to turn a library a project only uses into the project's dependency, auto-parents orphan nodes, deduplicates identical observations, and auto-merges near-duplicate entities—queuing lower-confidence cases for operator or agent review.

The name evokes offline consolidation: work happens in the background on a predictable schedule, similar to how biological systems consolidate memory during sleep.

## Purpose

Agent sessions routinely produce graph clutter:

- **Relation type drift** — the same edge stored as `has_many`, `Has Many` and `has-many`, or under a synonym of a canonical type
- **Libraries held as parts** — a framework, gem or tool stored `part_of` the project that only uses it, so it sits in the project's scope and comes back in its searches
- **Structural orphans** — entities with no `part_of` parent that no Project `depends_on` (a Project's `depends_on` isn't a parent, but its target is no orphan)
- **Observation noise** — the same fact stored multiple times on one entity
- **Near-duplicate entities** — separate nodes that embeddings show are semantically almost identical

Dream-state compaction reduces search noise, keeps project hierarchies coherent, and shrinks redundant storage—without blocking live MCP traffic.

## Architecture

```
Solid Queue (recurring.yml)
        │
        ▼
DreamStateCompactionJob ──(next slice while :continued)──┐
        │                                                │
        ▼                                                │
DreamStateCompactor.process_batch!  ◄────────────────────┘
        │
        ├── RelationTypeSweep       (relation_types phase: relation ids)
        ├── DependencyEdgesPhase    (dependency_edges phase: dependency-like part_of edges)
        ├── RemovalEvidencePass     (dependency_edges phase, second pass: removal facts, R1c)
        ├── CompactionTraversal     (phase entity lists)
        ├── OrphanMatchingStrategy  (token match to Projects)
        └── NodeOperationsStrategy  (move_to_parent, merge_into)

CompactionRun (DB)  ←── cursor, phase, stats, pause state
CompactionValve     ←── cooperative pause from MCP tools
```


| Component                 | Location                                  | Role                                                                      |
| ------------------------- | ----------------------------------------- | ------------------------------------------------------------------------- |
| `DreamStateCompactionJob` | `app/jobs/dream_state_compaction_job.rb`  | Runs batches for a time slice per invocation (about 2 s, R3-0); re-enqueues itself once while work remains |
| `DreamStateCompactor`     | `app/strategies/dream_state_compactor.rb` | Core compaction logic for each phase (`DreamStateCompactor::RelationTypesPhase` for `relation_types`, `DreamStateCompactor::DependencyEdgesPhase` for `dependency_edges` and the orphans' `add` rows, `DreamStateCompactor::RemovalEvidencePass` for the second pass of `dependency_edges`) |
| `RelationTypeSweep`       | `app/services/relation_type_sweep.rb`     | Canonicalizes the stored relation types; also run by a rake task and a job |
| `CompactionRunner`        | `app/services/compaction_runner.rb`       | Starts/resumes runs; exposes `status_snapshot` for MCP, Home and Background jobs      |
| `CompactionRun`           | `app/models/compaction_run.rb`            | Persists run state, cursor, and cumulative stats                          |
| `CompactionTraversal`     | `app/strategies/compaction_traversal.rb`  | Deterministic entity ordering per phase                                   |
| `CompactionValve`         | `app/services/compaction_valve.rb`        | Requests cooperative pause when MCP tools need the graph                  |
| `DependencyLikeTypes`     | `app/services/dependency_like_types.rb`   | The dependency-like entity types (the `dependency_like_types` setting), matched by canonical type |
| `DependencyEvidence`      | `app/services/dependency_evidence.rb`     | The project facts that name a library with a use (or an ownership) phrase |
| `RemovalEvidence`         | `app/services/removal_evidence.rb`        | The Project's dependency edges and the project facts that say their entity was removed, replaced or dropped (R1c) |




## Compaction phases

Each run progresses through five phases in order:

### Phase 1: `relation_types`

**Set:** every relation, by id, 200 at a time (`RelationTypeSweep::BATCH_SIZE`). This phase walks relations, not entities.

A relation's type is normalized when it is written (see [mcp_tools.md](mcp_tools.md#relation-type-canonicalization)), but relations stored earlier, or written by a path that restores a stored type, can still carry a variant. `RelationTypeSweep` computes each stored type's canonical type: the type folded to lower snake case, then an operator's row in `relation_type_mappings`, else `GraphVocabulary::RELATION_TYPE_MAPPINGS` in code. A type nothing maps keeps its folded spelling.

**Per relation**, one outcome:

| Outcome | When | What happens |
| --- | --- | --- |
| `unchanged` | The stored type already is the canonical type | Nothing |
| `case_only` | The two types differ only in case or trailing spaces (the column compares them as equal) | Plain update in place; the row is its own twin, so it can't collide |
| `retyped` | A different type, and no relation of the canonical type on the same two entities | The type is updated in place |
| `merged` | A different type, and a relation of the canonical type already joins the same two entities (the twin) | The variant is deleted into the twin: the twin keeps the higher `weight` and `confidence`; if the twin has no `properties` it takes the variant's, otherwise the variant's are kept on the twin under `merged_from`. Since 1.97.0 the twin is active when either row was (an ended twin of an active variant is reactivated, with the variant's dates), and an ended variant always leaves a `merged_from` entry with its end (`status`, `ended_at`, `ended_reason`) and dates |
| `queued` | The canonical type is `part_of` and there is no `part_of` twin | Nothing is written. A `relation_retype` review row is queued instead (see the review table below) |

Four more counts keep the totals honest: `already_queued` (a row for it is pending, or you dismissed it), `skipped_part_of` (a stored `part_of` whose canonical type is another type; it can't happen today, and the sweep never retypes out of `part_of`), `skipped_ended` (1.97.0: an ended relation whose canonical type is `part_of`; it is never queued, since a `part_of` is never ended) and `error` (a relation that changed during the sweep, or failed validation; the sweep goes on and the next run retries it). They and the five outcomes add up to `scanned`. Ended relations are canonicalized like active ones. `skipped_ended` is a sweep count only, not a run stat.

A `part_of` edge decides which project an entity belongs to, and an update skips the create-time checks (one parent, no cycle) and the membership sync. So the sweep never creates, deletes or retypes a `part_of` edge, and never takes the membership lock.

**Writes:** each batch that writes is one change set of kind `dream.relation_types`, actor `compaction:<run id>`. That kind is not undoable (see "Relation type change sets" below). The run keeps one report for all its batches: a `relation_type_sweep` maintenance report listing every change that wasn't `unchanged`, up to 2,000 (the counts always cover the whole run). That report type is internal: `get_maintenance_reports` doesn't return it. Read it on **System › Background jobs › Relation types › View the changes**.

### Phase 2: `dependency_edges`

**Set:** every `part_of` edge from an entity of a **dependency-like type** to a Project root, by relation id, 200 at a time (`DreamStateCompactor::DependencyEdgesPhase::BATCH_SIZE`). The types are the `dependency_like_types` setting (Settings › Review policies, default `Framework, Gem, Tool, SoftwareLibrary, TestFramework`), matched by canonical type, so `lib`, `library`, `rubygem` and `tools` count too ([settings](app_settings_reference.md)). A blank setting has no candidates. Its cursor, a relation id, is `stats["dependency_cursor_id"]`.

A library a project only uses is not a part of it: held by `part_of`, it sits in the project's scope (`project_id`), comes back in the project's searches and is walked as one of its members. **Per edge**, nothing is written: a `relation_retype` review row with `operation: "swap"` is queued (see the review table below), whose Apply turns `library part_of Project` into `Project depends_on library` and moves the library, with its own `part_of` subtree, to the global scope. Its `evidence` is the entity's type and up to three facts of the project (its root and members) that name the entity, by its keyword path or by name, with a use phrase (uses, used, using, depends on, relies on, built on or with, requires): `DependencyEvidence.for_swap`, deterministic, no LLM, at most 200 candidate facts read. A row pending, applied or dismissed with the same signature (one per edge) is never queued again.

The phase only queues rows, so it takes no membership lock. Pause is checked after each batch. Applying the swaps can be left to the `auto_apply_relation_retype` policy (off by default), which applies one only when the entity is still dependency-like and no fact of the project says the project owns it.

**Second pass: removal facts (R1c).** Once the swaps are queued (`stats["dependency_pass"]` becomes `removal`, in the same job), the phase reads the edges between a Project and what it uses once more, to find the ones a fact says are over: `DreamStateCompactor::RemovalEvidencePass` with `RemovalEvidence`, deterministic, no LLM.

- **Edges:** every active `depends_on` from a Project root (an ended one is history: no new row, R2-2), and every `part_of` into a Project root from an entity of a dependency-like type (a library not swapped yet; the `dependency_like_types` setting, so a blank setting reads none), by relation id, 200 at a time, its cursor in `stats["removal_cursor_id"]`. An ordinary member's `part_of` is not read: its own facts say "removed" or "dropped" about other things (a change note), and the aim is an outdated library. A deeper member's `part_of` and a member's own `depends_on` are not read either.
- **Facts:** the project's active facts (held by its root or by a member) that name the edge's entity, by its keyword path or by its text (a global library is in no project's keyword path, so the text counts even when the path is computed), and contain a removal phrase: "removed", "replaced … by", "replaced … with" ("…" is up to three words, as in "replaced SynthLib with SynthParser"), "dropped", "no longer uses", "no longer used", "no longer depends on", "no longer needs", "migrated away from", "migrated off", "switched away from", "got rid of", "ripped out", "uninstalled" (`RemovalEvidence::PHRASES`, whole words, any case). At most 200 candidate facts are read per edge. A global library's own facts are not the project's, so they are not read.
- **Rows:** one `relation_review` row per (relation, fact), at most three new ones per relation and run, never queued again once pending, applied or dismissed (see the review table below). The phrase is matched anywhere in the fact, so a fact that names the entity as the replacement ("replaced OldLib with SynthLib") is queued too: dismiss it.

Then the phase ends. Like the swap pass, it writes nothing but review rows and takes no membership lock; pause is checked after each batch.

### Phase 3: `orphans`

**Entity set:** All non-`Project` entities with no `part_of` parent (no outgoing `part_of` edge, since `child part_of parent` runs from the child) that no Project `depends_on` (`OrphanMatchingStrategy#orphan_nodes`, R1b). A Project's `depends_on` isn't a parent relation, but its target is used by that project, so it is no orphan: without that rule, a swapped library would be an orphan again and this phase would parent it back by name, in a loop. The same rule holds for Explore's orphan list and `GET /data_exchange/orphan_nodes`, and the `still_qualifies` policy dismisses an `orphan_parent` row whose entity is no orphan any more. Another entity's `depends_on` doesn't count.

**Per entity:**

1. Tokenize the orphan name and score matches against every `Project` name and aliases.
2. **A dependency-like orphan** (R1b) is never parented: when a Project matches it, a `relation_retype` row with `operation: "add"` is queued instead (`Project depends_on entity`, the best match's project, its score and matched tokens as `evidence`). It is deliberately not a `relationship_proposal`, which the `auto_apply_relationships` policy could apply unattended. Applying it creates the edge, with no membership change (the orphan is global already); a dismissed one isn't queued again, and the `still_qualifies` policy dismisses an `orphan_parent` row left for such an entity.
3. If the best match scores **≥ 10** (`AUTO_ORPHAN_SCORE`), call `NodeOperationsStrategy#move_to_parent` to create a `part_of` link. Since R1b each auto-parent is one change set, `compaction.auto_parent` (actor `compaction:<run id>`), undoable from System › Activity like an auto-merge.
4. Otherwise, queue the orphan for review in a `compaction_review` report, with up to three `suggested_parents` (best score first). Applying the row (Review & Fix or `apply_maintenance_review`, also `dry_run`) without a chosen `parent_id` uses the first suggested parent that still exists (1.86.2); the Dangling review policy dismisses the row once its chosen parent, or every suggestion, is gone.

**Scoring highlights** (from `OrphanMatchingStrategy`):


| Match type                   | Score |
| ---------------------------- | ----- |
| Exact token in project name  | +10   |
| Substring in project name    | +5    |
| Exact token in project alias | +8    |
| Substring in project aliases | +3    |




### Phase 4: `tree_walk`

**Entity set:** Breadth-first walk from the `Project` roots (ordered by ID) down their `part_of` children: the children of an entity are the entities whose `part_of` edge points at it. `depends_on` edges aren't followed. Every non-`Project` entity the walk didn't reach (no `part_of` chain to a Project) is then appended, ordered by ID.

The list is built from one query for the `part_of` edges (grouped by parent in memory, a parent's children by ID; a child with two edges to one parent is queued twice and visited once), not one query per entity. Each batch builds it afresh, since a merge changes the graph, so a phase still does one O(N + E) build per batch; and `cursor_entity_id` finds its place by its index in the list, so the order must not change. After an auto-merge the cursor goes back to stay ahead of everything not processed yet ([batch processing and cursor](#batch-processing-and-cursor)). Edges are read whatever their status.

**Per entity:**

1. **Observation deduplication** — for each duplicate `content` on the entity, keep the lowest `id` and delete the rest.
2. **Entity merge scan** — if the entity has an embedding (`embedded_at` set; an unembedded entity's zero-vector placeholder is never compared, 1.93.5) and is not a `Project`:
  - Find up to 3 candidates with cosine distance **< 0.30** (`REVIEW_MERGE_DISTANCE`), excluding Projects, **requiring the same `entity_type`**, and `id > entity.id` for deterministic ordering.
  - If distance **< 0.10** (`AUTO_MERGE_DISTANCE`), auto-merge via `NodeOperationsStrategy#merge_into`.
  - Otherwise, queue a merge review item, but only when the pair's evidence score reaches `EntityMergeEvidence::REVIEW_SCORE` (6). Distance in the review band scores 4 and each shared observation adds 2 (max 6), so a distance-only pair is not queued. A shared observation counts only when `ObservationEvidence` finds it distinctive: at least 40 characters and held by at most 3 entities.

`Project` entities are never auto-merged or queued for merge review.

**What a merge does with the hierarchy (1.93.1).** Every merge follows one rule, whether it is the auto-merge here, a queued `entity_merge` row, `graph_delete` `merge_entities`, REST `merge_into` or Explore's merge: the target keeps its own relationships and its own parent, and everything that hung on the source moves to the target.

- All of the source's `part_of` children move to the target (and into its project, with their subtrees).
- The source's own parent edge is dropped when the target already has a parent, or when re-pointing it would make a `part_of` cycle. The dropped edge is in the merge snapshot, so undo restores it.
- When the target has no parent, it takes the source's. The target and its subtree then move into that parent's project, before the source's children follow.
- Undo puts both edges back and syncs the target back to its own scope.
- A name that is already taken in the scope a child or the target moves to refuses the merge, with nothing merged: a `422` on REST `merge_into` and in Explore, a failure reason on a review row,, and in the auto-merge the failure is logged for that entity and the run goes on.

The row's preview (and Explore's merge dialog) says which of the two happens to the parent edge, and whether the target changes project.

### Phase 5: `relationship_discovery`

**Entity set:** All non-`Project` entities ordered by ID.

**Per entity:** `RelationshipDiscoveryStrategy` scans observation text and entity metadata for explainable link candidates. The two rules below only propose, for review. The third rule (mentions) writes edges, and only those of confirmed verbs with `relation_links_auto_apply` on (R3-3a, [below](#writing-the-edges-and-correcting-itself-r3-3a)).

**Current rules:**

| Rule | Relation type | Evidence |
|------|---------------|----------|
| Issue/solution pairing | `solves` | `PossibleSolution` + `Issue` observations sharing at least 3 topic tokens, with fix/solve vs block/problem language |
| Named dependency | `depends_on` | Observation contains dependency language and references another entity by name or alias |

Each proposal is queued as `relationship_proposal` with `from_entity_id`, `to_entity_id`, `relation_type`, `confidence_band`, `score`, `supporting_observation_ids`, `explanation`, and optional `evidence_terms`.

There is no `relates_to` rule: identical observation content (even distinctive content) was dropped as evidence because none of its proposals were ever approved, and boilerplate lines ("Status: Completed") made cliques of them.

Safety filters: no self-links, no duplicate same-direction relations, no Project-root involvement, allowed relation types only, max 3 proposals per entity per run.

To accept a proposal, apply its row: on the Review page (the relation's ends and type can be changed first; the type list is the runtime vocabulary, learned types included), or with `apply_maintenance_review` (maintenance profile). Dismissing it suppresses the same proposal in later runs.

#### The third rule: mentions, counted (R3-2)

`RelationshipDiscoveryStrategy::MentionLinks` reads each visited entity's active facts (computing a pending keyword path first, `FactKeywords.ensure!`) and, for each entity of the same project a fact names, counts how the fact words it. The counting queues no row and writes no edge: the edges of confirmed verbs are written after it (R3-3a, below). A (fact, named entity) is a **use** when every check passes; otherwise it is counted under the first check that fails:

| Skip | Why |
|------|-----|
| `stale_path` | the name in the path no longer resolves in the project (renamed since) |
| `skipped_root` | a Project root at an end |
| `skipped_code_pair` | neither end is of a knowledge type (`discovery_knowledge_types`): code to code is the code map's |
| `skipped_related`, `skipped_ended` | a relation between the two, either direction, any type, active or ended |
| `skipped_tree` | one is the other's `part_of` ancestor |
| `skipped_suppressed` | the pair's `relation_link\|<lower id>\|<higher id>` suppression (written by a revert, or by a Dismiss of the pair's exception row; below) |
| `skipped_plain_word` | the fact names it by a single plain word ("scope" for `SynthExport::Scope`), not a name-shaped term |
| `skipped_removal` | a removal fact naming it (R1c's input) |
| `negated`, `other_subject`, `none` | a negator before the name, another entity is the clause's subject, or no verb key (below) |

**The verb** (`MentionWording`, deterministic) is the word right before the name in its clause, fillers and lists skipped, reduced to a base form ("added" → `add`, "built" → `build`); a particle (`by`, `on`, `for`, `to`, ...) keeps the word before it (`cause by`, `depend on`, `fix by`); a passive ("SynthService was added") counts as its verb. A **negator** anywhere in the clause before the name (`not`, `never`, `no`, `nor`, `neither`, `cannot`, `without`, `instead of`, `rather than`, or a word ending in `n't`: "Never touched SynthService", "Not caused by SynthCache") makes the use `negated`, never counted under the verb: it over-matches on purpose, since a lost use costs less than an edge stating the opposite of the fact. A key is one or two lowercase words of at most 24 characters: anything else is `none`. **The shape** is the holder's class and the named entity's: *issue* (Issue, Error), *knowledge* (the other knowledge types) or *code* (the rest).

Each holder's counts go into the run's internal report (`relation_discovery_run`, one per run, not listed by `get_maintenance_reports`): per (verb, shape) the uses, pairs, holders, passive uses, the (holder type > named type) split and up to three example facts, plus the skip counts. Right after the phase ends they are written into `relation_verbs`, one row per (verb, shape), by a job of its own (`RelationDiscoveryFinishJob`, enqueued by the phase's last batch and only once that batch commits), outside the run's row lock: the adoption below may call the embedding endpoint, and every mutating MCP tool waits for that lock (`CompactionValve`), so those calls must never hold it. The job writes the seed, the counts and the candidates in one transaction; a failure there is logged as `[DreamState] run <id>: counting the verbs failed: …` and rolled back, and the run, already completed with its review policies queued, isn't affected. The job does nothing for a run whose report is already finished. Counts are each run's own, never summed; a verb a run didn't see reads zero, and a learned verb still counting with no use is dropped. `dream_state_status` gains no stat.

**Adopting a verb.** In that job, a verb becomes a **candidate** when its main shape (most uses, then most holders, then a fixed order) has at least `relation_verb_min_count` uses (3) from `relation_verb_min_holders` holders (3), and holds `relation_verb_min_consistency` percent (70) of the verb's counted uses; every bound is inclusive. A verb at least 0.85 similar to a confirmed verb of its shape is a candidate from 3 uses and 2 holders, as that verb's variant. A candidate that falls below the bar goes back to `counting`; a confirmed, suspended or ignored verb keeps its status.

**The suggestion** preselects a mapping (never `part_of` or `relates_to`) by embedding similarity (`EmbeddingService`): a short phrase of the verb and the named end's role words ("add code", "fix an issue", "need a work item"), never a name or a fact, against the confirmed verbs of the shape, then against one-sentence glosses of the types. Without embeddings it is the spelling-nearest type. Vectors are cached by model and text.

**The seed:** 48 confirmed rows (`source: seed`): the build keys (`add`, `implement`, ...) map to `implements`, the fix keys to `solves`, the cause keys to `caused_by`, the need keys to `depends_on`, and `refactor`, `update`, `touch`, `change` to `modifies`, a learned type created first with its gloss. The seed is written at the end of a run's counting (the first run writes it; until then the Relation vocabulary page says so, and the page itself writes nothing); a row the operator decided is never rewritten.

**Learned relation types.** A new type is an accepted row of `relation_type_mappings` (the type mapped to itself) with its gloss in `description`. `RelationVocabulary.types` (the code vocabulary plus these) is what the Review page's type list, `apply_maintenance_review`, Explore's add-relation and the type mapping accept. `graph_write`'s schema examples stay the code vocabulary. A new name is refused when it folds to a known type, to `part_of` or `relates_to` or one of their variants, or comes without a gloss. Its accepted row can't be removed while a verb maps to it (R3-3a).

#### Writing the edges, and correcting itself (R3-3a)

After the counting, the same job (`RelationDiscoveryFinishJob`) runs `RelationLinkWriter`, outside the run's row lock and with no network call. A failure there is logged as `[DreamState] run <id>: writing the relation links failed: …` and leaves the counting committed; a run's pass runs once (its report keeps what it did, `links`).

**Reverts first, every run, switch on or off** (`RelationLinkReverts`). The pass reads what happened to the edges of its `dream.relation_links` change sets of the last 90 days (`AuditLog::MAX_AGE_DAYS`). A gone edge is a **revert** when its latest delete was:

- an **Undo of its run** (an `undo` change set of the run's set): every edge in it;
- a delete **by a person or an agent**: Explore's or the Relation vocabulary page's **Remove** (`explore.relation_remove`), `graph_delete` `delete_relation` (`graph.delete`), REST `DELETE` (`api.write`), or a `delete_relation` review row applied by a person or with `apply_maintenance_review` (`review.apply`, `review.bulk_apply`, `review.group_apply`). An edge ended first and deleted later counts.

graph_mem's own deletes never count, since they don't mean "wrong", and the audit rows tell them apart:

| Delete | Told apart by |
|--------|---------------|
| entity delete (`graph_delete` `delete_entity`, Explore, REST) | the same change set deletes one of the edge's ends |
| entity merge (Explore, review, auto-merge, `merge_entities`) | the same change set deletes an end; or its kind (`merge`, `compaction.auto_merge`, `maintenance.merge_node`) is not one of the above |
| retype through review | the same set creates an edge between the same pair; the reason `relation type canonicalized: replaced through review` |
| `relation_integrity` duplicate (review row or the repairer) | the reason `duplicate`; the repairer and the pre-flight write no change set |
| scan membership collision, dependency retype | `part_of` only (never written by this rule); their own reasons and kinds |
| review policies, the sweep, a compaction, Explore's entity actions | their kinds (`policy.*`, `dream.relation_types`, `compaction.*`, other `explore.*`) |
| Redo of a Remove; Undo of a Redo | read as the delete it repeats (the undo chain, at most 10 steps) |

**An end is never a revert** (answer 19): an ended edge still exists. Ended by an operator, an agent's `end_relation` or `AutoApplyRelationReview`, it was right when written; it suppresses nothing, and the rule never writes the pair again (an ended edge keeps it off, `skipped_ended`).

For each revert, **the pair is suppressed for good** (`maintenance_report_suppressions`, the pair key, source `reverted`, no expiry), and **the verb's counts** are refreshed: `applied_count` and `reverted_count` take its edges of the window applied after its `resumed_at`. A confirmed verb is **suspended** when reverted ÷ applied reaches `relation_verb_max_revert_rate` (20%), with at least 10 applied, both inclusive: 2 of 10 suspends, 1 of 10 or 2 of 9 doesn't. An Undo of a whole run can suspend several verbs at once. **Resume** sets `resumed_at`, so the old reverts don't suspend it again.

**Then, with `relation_links_auto_apply` on** (off by default), one pass over the run's candidate edges (each counted use) whose verb is confirmed in that shape. The edge runs the mapping's way: `direction` `to` reads towards the holder (`SynthService implements SynthStep` from SynthStep's "Added SynthService"). A verb that maps to `part_of` or `relates_to` is skipped (answer 31). **At write time** the pass checks again, each skip counted in the report: both entities and the fact (active) still there (`gone`), no edge between the two either way, any type, active or ended (`linked`), the pair not suppressed (`suppressed`). **Caps**: 25 edges per verb and shape, 10 per mentioned entity, `relation_links_per_run` (100) in all; what a cap leaves, the next run finds again.

**One edge per pair per run.** A pair whose facts give two different confirmed edges gets none: it gets the **one exception row**, a `relationship_proposal` with `rule: "mention"`, every mapping in `evidence.mappings` and the pair key as its signature, so a **Dismiss** suppresses the pair and a reverted pair never gets one. The card's type list offers each mapping first, as the edge it writes ("SynthService implements SynthStep (add)"), and applying a reading writes that edge, its way, even when two readings share a type and differ only in direction ("Needs SynthTaskB" on SynthTaskA, "Requires SynthTaskA" on SynthTaskB). Over MCP, `action_params.relation_type` alone writes the first reading of that type; to pick the other direction, pass its ends as `from_id` and `to_id`. Dangling dismisses the row once any edge links the two; `AutoApplyRelationships` never applies it; a project scan leaves it alone.

**One undoable change set per run**: kind `dream.relation_links`, actor `compaction:<run id>`, the audit undo. Each edge is a `MemoryRelation.create!` with `properties: { source: "relation_discovery", verb:, shape:, observation_id:, run_id: }`. Its summary is the **digest** ("37 relation links: add 21, fix 9, block by 7"), shown on System › Activity with its **Undo**, on the Dream State card ("Last links written <time>: …"), and above the Relation vocabulary page's list of its edges. A run that writes nothing opens no change set, so both keep showing the last pass that wrote links, and say when it ran.

## Batch processing and cursor

Compaction is **incremental**, not monolithic:

- A **batch** is `BATCH_SIZE` entities (`DREAM_STATE_BATCH_SIZE`, default 1, at most 50); in `relation_types` and `dependency_edges`, 200 relations. Each batch runs in its own transaction (`run.with_lock`, which locks the run row), after the membership lock in `orphans` and `tree_walk`
- A **job runs batches for a time slice** (R3-0): `DreamStateCompactionJob::SLICE_SECONDS`, 2 seconds by default (`DREAM_STATE_SLICE_SECONDS`, whole seconds, 0 to 30). After each batch it reads the clock; while the run continues and the slice lasts, it runs the next batch, under fresh locks. A slice that ends with work left enqueues one follow-up job. `DREAM_STATE_SLICE_SECONDS=0` is one batch per job, the behaviour before R3-0, with no code change: in Docker, put it in `.env` and run `bin/up` (`docker-compose.yml` passes it and `DREAM_STATE_BATCH_SIZE` to the app, with their defaults). A blank or non-numeric value means the default, not 0. Keep the slice under Solid Queue's shutdown timeout (5 s by default), so a restart lets the slice under way finish
- `CompactionRun#cursor_entity_id` records the last processed entity; the next batch resumes after it. The `relation_types` phase keeps its cursor, a relation id, in `stats["relation_cursor_id"]`, so `cursor_entity_id` stays empty while it runs
- **When the cursor entity is gone** (1.100.1): `orphans` and `relationship_discovery` list entities by id (`CompactionTraversal::ID_SORTED_PHASES`), so they resume after the cursor's id. `tree_walk`'s list is breadth-first, so it starts the phase over: it repeats entities but never skips one. Its own auto-merges don't leave it there: after one, the batch ends and the cursor goes back to the entity just before the first one of the rebuilt list the phase hasn't processed (a merged entity's children now hang under the survivor, which can come earlier in the list), or clears when that first one opens the list
- **Repeats after an auto-merge** (1.100.1): that rewind walks again every entity the phase processed after the moved children's new place (the survivor's depth plus one), once per merge, so the repeats grow with the merges times the size of that level; each repeat is a nearest-neighbour lookup and the fact dedupe. Repeats count in `entities_processed`, and the progress bar can reach its total before the phase ends. Auto-merges need near-identical entities of the same type, so they are rare; bounding the repeats is an open idea (`docs/plans/ideas/further_development_ideas.md`)
- When a phase's list is exhausted, the run advances to the next phase (or marks `completed`)
- Progress totals count the entities once per entity phase (`orphans`, `tree_walk`, `relationship_discovery`) plus the relations the first phase walks (`total_relations`, read when the run starts); `dependency_edges` adds nothing to them

`DreamStateCompactionJob` returns:


| Result       | Job behavior                                           |
| ------------ | ------------------------------------------------------ |
| `:continued` | Run the next batch while the slice lasts; then re-enqueue once, immediately, with the same `run_id` |
| `:paused`    | Stop; resume on next scheduled trigger or manual start |
| `:completed` | Stop; run marked finished; the review policies are enqueued when the run seeded review rows |

The slice changes how many jobs a run takes, not what a batch holds. A run on a graph of about 500 entities processes about 1,040 batches: one job each at slice 0, as before R3-0, and about 36 jobs at the default slice (measured on the test database with a synthetic graph, 74 s of batches either way, not counting Solid Queue's per-job overhead).

## The membership lock

An orphan's auto-parent (`orphans`) and an auto-merge (`tree_walk`) change a `part_of` edge, so they take the membership lock (`ProjectMembership.with_membership_lock`, see [architecture](architecture.md#project-membership-1931-1932-1933)). The lock must come **before** any transaction, and a batch runs inside two: the compactor's per-entity transaction, and `run.with_lock` in `DreamStateCompactionJob`, which wraps the whole batch. Since 1.93.2 both are covered. `DreamStateCompactor.with_membership_lock(phase)` takes the lock for the phases in `MEMBERSHIP_PHASES` (`orphans` and `tree_walk`) around each entity's transaction, and the job takes it around `run.with_lock`, so the first `GET_LOCK` of a batch has no transaction open and the inner ones just re-enter it. The other phases (`relation_types`, `dependency_edges`, `relationship_discovery`) don't take it: none writes a `part_of` edge (the relation sweep queues a `part_of` variant as a review row, `dependency_edges` queues swaps, and discovery only proposes). Cursor and pause handling are unchanged.

- **Hold time.** A batch is one entity by default (`DREAM_STATE_BATCH_SIZE`), so the lock is held for one entity's work: 23 to 52 ms per batch on the test database. Neither phase makes an LLM call (the orphan and merge evidence come from the database), so no network call runs inside it. A larger batch size holds it longer, for the whole batch. A time slice (R3-0) doesn't: the job releases the lock and the run row after every batch and takes them again for the next one, reading the phase afresh, so a run that moves into `orphans` mid-slice takes the lock from its next batch on.
- **A busy lock retries.** When an import, the backfill or a merge holds the lock for the full wait (`ProjectMembership::LOCK_TIMEOUT_SECONDS`), the job logs a warning and enqueues itself again after `DreamStateCompactionJob::LOCK_RETRY_WAIT` (1 minute) with the same run. The run isn't failed and its cursor hasn't moved, so the batch is simply tried again.
- **The merge survivor is re-embedded later.** The lock is never held across an embedding call. An interactive merge (REST, MCP, Explore, a review row) defers the survivor's inline embedding to the exit of the outermost lock block (1.93.3, `EmbeddingService::InlineDeferral`), so it is embedded before the call returns. Dream state is unattended batch work, so it suppresses inline embeddings inside its lock instead of deferring them, and the embedding backfill embeds the survivor. A merge changes the survivor's aliases, which clears its embedding stamp. After each auto-merge the compactor enqueues the embedding backfill once the merge has committed (`EmbeddingsMaintenanceEnqueuer`; the queue can live in its own database, so an earlier enqueue could start a backfill that doesn't see the survivor yet; a failed enqueue is logged and never undoes the merge). If a backfill is already running and has passed the survivor, the next backfill picks it up. Until the backfill runs, the survivor has no embedding and drops out of vector search.


Failed runs store the error message in `stats["error"]` and set status to `failed`. `CompactionRunner#acquire_run!` can resume a failed run when no other active run exists.

## Cooperative pause (CompactionValve)

Live MCP traffic takes priority over background compaction.

Before executing, these MCP tools call `CompactionValve.request_pause_if_running!`:

Canonical mutation tools `graph_write`, `graph_edit`, and `graph_delete`, plus
maintenance/heavy-read tools `summarize`, `suggest_merges`,
`detect_contradictions`, `apply_maintenance_review`, and
`dismiss_maintenance_review`. Reads through `search`, `get_entities` and the
other context and read tools don't pause it. `ToolMutationPolicy::COMPACTION_VALVE_TOOLS`
is the source of truth.

When a compaction run is `running`:

1. The valve sets `pause_requested` on the active `CompactionRun`.
2. The compactor checks the flag after each entity in the current batch (after each batch of 200 relations in `relation_types`); if set, it flushes pending review items, pauses the run, and yields. A paused run ends the job's slice, and no follow-up job is enqueued. A batch holds the run row's lock, so the request waits for the batch under way: the job releases the row between the batches of its slice, as it did between two jobs.
3. The valve polls up to **3 seconds** for the run to reach `paused` status.

Operators can also pause manually from **System › Background jobs** (`/system/jobs`, which posts to `POST /system/jobs/compaction/pause`).

Paused runs resume from `cursor_entity_id` (`relation_cursor_id` in the first phase) on the next scheduled job or when an operator clicks **Start / Resume**.

## Review queue (`compaction_review`)

Items that are not safe to apply automatically are batched into `MaintenanceReport` rows with `report_type: "compaction_review"`.


| `kind`          | Contents                                                                     |
| --------------- | ---------------------------------------------------------------------------- |
| `relation_retype` | `operation` `"retype"`: a stored variant whose canonical type is `part_of`. `"swap"` (R1b): a dependency-like entity's `part_of` a Project, to become `Project depends_on entity`. `"add"` (R1b): `Project depends_on` a dependency-like orphan. Keys: `operation`, `relation_id`, `from_entity_id`, `from_name`, `to_entity_id`, `to_name`, `old_type`, `new_type`, `reason`, plus `evidence` for swap and add (below) |
| `relation_review` | R1c (applied since R2-2, on the Review card since 1.97.0): a fact of a project says an entity the Project still `depends_on` (or a dependency-like entity it holds by a direct `part_of`) was removed, replaced or dropped. Keys: `relation_id`, `relation_type`, `from_entity_id`, `from_name`, `to_entity_id`, `to_name`, `evidence` (`observation_id`, `entity_id`, `entity_name`, `excerpt`: the fact, cut to 200 characters), `reason` (below) |
| `orphan_parent` | Orphan entity, top 3 suggested `Project` parents with scores, optional error |
| `entity_merge`  | Two entities, cosine distance, `recommendation: "review_manually"`           |
| `relationship_proposal` | Suggested link with relation type, confidence band, supporting observation IDs, explanation. With `rule: "mention"` (R3-3a): a pair whose confirmed verbs disagree, every mapping in `evidence.mappings` |


`relation_retype` rows of operation `retype` come from the `relation_types` phase, the rake task and the UI sweep alike. A `part_of` edge moves membership, so the row is applied by hand and one at a time: bulk apply, group apply and the auto-apply policies never touch it. **Apply** runs under the membership lock: it deletes the variant, creates the `part_of` edge through the normal path (one parent, no cycle) with the variant's `weight`, `confidence` and `properties`, and syncs the child's project. A refusal (a cycle, a name taken in the new project) is returned as an error and nothing is written. When the child already has another `part_of` parent (typically the Project itself, while the variant points at a more specific entity in it), the plain Apply would give it a second parent, so the row asks for a choice instead (its `reason` says so when it is queued): **Move under** the row's target (the variant and the old parent edge are deleted and the child moves under the target, with its subtree, through the same move as `reparent_entity`; the preview says from which parent to which and whether the project changes) or **Keep** the current parent (the variant becomes `relates_to`, merged into a `relates_to` twin with the sweep's rule if one exists; no membership change). Over MCP the choice is `action_params.parent_choice`, `"move"` or `"keep"`; without it the apply answers a validation error naming both. A row that is already done succeeds with nothing written; the Dangling policy dismisses a row whose relation is gone, already has the new type, has a twin of it (the next sweep merges into the twin), or whose type no longer maps to it. The row can't be edited, only applied or dismissed, and its undo is the ordinary audit undo (the `part_of` edge is removed and the variant comes back with its stored type; after Move the old parent comes back too, after Keep the variant gets its stored type back).

**`swap` and `add` rows (R1b).** A `swap` row comes from the `dependency_edges` phase. `relation_id` and the endpoints are the stored `part_of` edge (library → Project), `old_type` is `part_of` and `new_type` is `depends_on`; `evidence` is `{ entity_type, facts: [{ observation_id, entity_id, entity_name, content }] }`. **Apply** runs under the membership lock, in one savepoint: the `part_of` is deleted, `Project depends_on library` is created through the validating path (an existing one is kept) and the library's project is synced, so the library and its own `part_of` children become global (`project_id` NULL) and stay attached to it. Two refusals write nothing:

- a global entity already holds **the library's name**: the row answers so, and an `entity_merge` suggestion for the two is queued, the global one into the project's library (same type only, as a merge needs; with another type the row asks to rename or retype one). The merged library keeps this row's edge and takes the global one's edges and children, so the swap applies next and leaves one global node with a `depends_on` from each project. Since 1.96.0 an `entity_merge` is also queued for each pair of the same name and type across the two `part_of` subtrees (the global one's member into the library's): the library merge would move the global one's children into the project, where such a name is taken, so apply those first (an imported copy of a library brings such pairs, see [data_exchange.md](data_exchange.md#known-limits));
- **a child's name** is taken globally: the row answers naming the child, and nothing is queued (merging two unrelated children would be wrong). Rename or move the child, then apply again.

An `add` row comes from the `orphans` phase: `relation_id` and `old_type` are null, the endpoints are the edge to create (Project → entity), `new_type` is `depends_on` and `evidence` is `{ entity_type, score, matched_tokens }`. Apply creates the edge; nothing else changes.

A row whose edge is gone or already swapped, or whose `depends_on` exists, answers like a stale `retype` row (done: success with nothing written; gone: an error asking to dismiss it), and the Dangling policy dismisses it. Neither can be edited or bulk-applied. Undo is the ordinary audit undo: after a swap, the `depends_on` goes, the `part_of` comes back with its id and the library and its children return to the project's scope; redo makes them global again. The review card shows the operation, both endpoints, the scope effect ("SynthLib and its 2 children leave SynthApp's scope (they become global)") and the evidence. The `auto_apply_relation_retype` policy (off by default) applies `swap` rows only, never `retype` or `add`, and leaves a row for the operator when its library is no longer of a dependency-like type, a fact of the project names it with an ownership phrase ("part of this project", "our own", "maintained here", "vendored", "forked"), or the Project's `depends_on` it is ended (R2-2: a swap keeps an ended one ended, and says so). A `retype` row whose relation is ended is refused and dismissed by Dangling.

**`relation_review` rows (R1c)** come from the second pass of the `dependency_edges` phase, one per (relation, fact): the signature is the relation id and the fact's id, so a dismissal suppresses that pair only and a new fact about the same edge gets its own row. Since R2-2 (the relation lifecycle) the row has an apply, by hand and one by one: it **ends the relation**, which stays as history, hidden from default reads.

- **A `depends_on`:** ended with the reason `removal fact #<id> on '<entity>': <excerpt>`; `valid_until` takes the fact's `valid_from` when it has one (its `created_at` says when it was learned, not when it happened); `superseded_by_id` links the Project's active `depends_on` to the entity the fact names as the replacement (`RemovalEvidence::ObjectParse`: after "replaced … with/by", or "to", "for", "in favour of" after the entity; an entity of the project or a global one). Nothing creates that edge. No membership lock.
- **A library's `part_of`:** swapped as a `swap` row does and ended in one savepoint under the membership lock: the `part_of` goes, `Project depends_on library` is created ended, and the library turns global. The swap's refusals hold, with nothing written.
- **Re-checks:** the fact still active, the relation still active and of its type. An ended relation answers success with nothing written. A `part_of` swapped meanwhile ends the Project's `depends_on` instead ("'SynthLib' part_of 'SynthApp' was swapped (#57); ended …"). Any other gone or retyped edge answers an error asking to dismiss the row.
- **Undo** (System › Activity) reactivates the relation and clears its link; after a swap-and-end it also restores the `part_of` and the project scope.
- It is a destructive kind: bulk and group apply skip it, and it can't be edited. The Review card offers **End the relation…** (1.97.0: the confirm card shows what the preview says), **Dismiss** and **Snooze**; over MCP, `apply_maintenance_review` applies it (its `dry_run` previews what ends).
- **The `auto_apply_relation_review` policy** (1.97.0, off by default) is the only policy that applies it, and only on a `depends_on` row (a library's `part_of` row stays for the operator: its swap moves the library's scope). It ends the edge only when four rules agree; any doubt leaves the row:
  1. *The allow rule:* the fact names the entity as the removal's object (`RemovalEvidence::ObjectParse`): "removed SynthLib", "dropped the SynthLib gem", "migrated away from the old SynthLib", "replaced SynthLib with SynthParser", "removed SynthLib from the Gemfile". "migrated away from OldLib to SynthLib", "dropped OldLib for SynthLib", "SynthLib was removed", "removed SynthLib's wrapper" and "removed SynthLib from the test helpers" are left.
  2. *The block list:* the fact doesn't also name the entity right after "replaced … with", "replaced … by", "switched to", "migrated to", "moved to", "upgraded to", "in favour of" or "in favor of" (fillers such as "the" allowed): "removed the SynthLib gem and switched to SynthLib 3" is left.
  3. *A newer use fact wins:* no fact of the project newer than the removal fact (by `valid_from` when both have one, else `created_at`) names the entity with a use phrase (uses, used, depends on, relies on, built on or with, requires) and no removal phrase. A read capped at 200 candidate facts counts as one.
  4. *A revert sticks:* the relation's audit rows of the last 90 days hold no reactivation (`status` from `ended` to `active`) by anyone: an Undo of a run, the entity panel's **Reactivate**, an agent's `graph_write` re-add, a REST `PATCH`. After a revert the row comes back pending (Undo restores it, or the next removal pass queues it) and stays for the operator; their dismissal suppresses it as usual.

  At most 100 rows per run; each batch is one undoable change set (actor `policy:auto_apply_relation_review`), whose **Undo** makes its relations active again; a busy membership lock ends the step for the run.
- The Dangling policy dismisses it once its relation is ended or gone (a `part_of` row whose swap was applied meanwhile stays while the Project's `depends_on` is active) or its fact is gone or no longer active. The removal pass queues no new row on an ended edge.
- The phrase is matched anywhere in the fact, so a row can name the entity as the replacement ("migrated away from OldLib to SynthLib"): read the fact before applying, and dismiss such a row (the policy leaves it, by rule 1).

Reports are flushed at the end of each batch and when advancing phases. Read them via:

- **MCP:** `get_maintenance_reports(report_type: "compaction_review")`
- **Projects & Data › Background jobs:** Dream State card → "Compaction review queue" details

To action a queued merge: inspect the report, then call `graph_delete` with a
`merge_entities` operation.

To action a queued relationship proposal: inspect the evidence, then call
`graph_write` with a `create_relation` operation.

## Run stats

`CompactionRun#stats` accumulates counters during a run:


| Key                    | Meaning                            |
| ---------------------- | ---------------------------------- |
| `relations_processed`  | Relations the `relation_types` phase has scanned |
| `relation_cursor_id`   | The relation id that phase resumes after |
| `relation_types_fixed` | Relations retyped in place or fixed for case (`retyped` + `case_only`) |
| `relation_types_merged` | Variant relations merged into their canonical twin |
| `relation_retypes_queued` | `relation_retype` review rows (`retype`) the `relation_types` phase queued |
| `dependency_edges_checked` | Dependency-like `part_of` edges the `dependency_edges` phase read |
| `dependency_cursor_id` | The relation id that phase resumes after |
| `dependency_swaps_queued` | `relation_retype` `swap` rows queued |
| `dependency_adds_queued` | `relation_retype` `add` rows queued (dependency-like orphans) |
| `dependency_pass` | `removal` once the `dependency_edges` phase's swap pass is done and its removal pass runs (R1c) |
| `removal_edges_checked` | Edges (a Project's `depends_on`, a `part_of` into a Project) the removal pass read |
| `removal_cursor_id` | The relation id the removal pass resumes after |
| `relation_reviews_queued` | `relation_review` rows queued (R1c) |
| `relation_types_report_id` | The run's `relation_type_sweep` report |
| `total_relations`      | Relations counted when the run started (for the progress bar) |
| `entities_processed`   | Entities visited across the entity phases |
| `integrity_sweep_done` | The pre-flight integrity sweep ran for this run |
| `orphans_parented`     | Orphans auto-linked to a Project   |
| `orphans_queued`       | Orphans sent to review             |
| `observations_deduped` | Duplicate observation rows removed |
| `merges_auto`          | Entities auto-merged               |
| `merges_queued`        | Merge pairs sent to review         |
| `relationships_queued` | Relationship proposals sent to review |
| `error`                | Present when status is `failed`    |




## Scheduling and configuration



### When it runs: the idle trigger (R3-3b)


| Environment     | Compaction runs                                                                    |
| --------------- | ---------------------------------------------------------------------------------- |
| **production**  | As a step of the scheduled run, after an idle hour (no fixed time since 1.99.0)     |
| **development** | Every hour (`config/recurring.yml`), and as a step of the scheduled run            |


Compaction is a step of **Run all scheduled jobs now** (System › Background jobs, 1.81.0), which
runs `ScheduledRun::ORDER` once: the backup, garbage collection, compaction, the embedding backfill,
keyword paths, knowledge consolidation (R4-1a, below), the stale scan, the review policies and the cleanups,
each behind its own setting.
Since 1.99.0 (Dream State R3-3b) production has **no fixed night times**: the 3:00-5:30 entries of
`config/recurring.yml` are gone (the host is off at night, and the idle trigger also covers one left
on). Only the backups (13:00 and 17:00 GMT), garbage collection (14:00 GMT) and the hourly export
cleanup keep a time.

**The idle trigger.** `ScheduledRunCatchUpJob` (production, every 5 minutes) starts the run when
nothing has used graph_mem for `scheduled_run_idle_minutes` (default 60), counted from the latest
activity, from Solid Queue's start or from the last wake, whichever is latest (a machine just booted
or woken isn't idle). **A wake from sleep counts as a boot:** a suspended host keeps its Solid Queue
processes, so the trigger remembers its own last tick, and a tick more than 15 minutes after the
previous one (three ticks missed) is a wake. The wake starts the 20-minute boot grace and the idle
period, but it isn't activity: it never makes room for a new run nor stops one.
The gap is measured between the ticks' enqueue times (the scheduler enqueues them on time even while
busy workers perform them late), and a going run yields at once, even right after a boot or a wake.
Activity is an MCP tool call (the latest `tool_invocations` row), an operator-UI page or a REST API
request (`activity_marks`, stamped at most once a minute per process); the live polls of the
Background jobs cards and the Review rail, a scan's progress over REST and ActionCable aren't. It
starts **one run per idle period** (none since the latest activity) and none within
`scheduled_run_min_gap_hours` (default 6) of the last start; only the scheduled run's starts count,
so a compaction run you start from the card doesn't hold the next one back. The run's trigger reads
`idle`.

**Yield and resume.** When activity arrives during a run the trigger started, it asks the run to stop
between steps (compaction through its own pause, as Stop does), and the card says "Paused for
activity". After the next idle period it resumes the run at its step; a resume isn't a new start.
Compaction also keeps pausing when an MCP tool writes (`CompactionValve`, below). A run you pause
stays paused, and no new run starts, until you resume or start over; a run you resume runs to its
end. **The 24-hour fallback:** while no scheduled run has finished for 24 hours, 15 idle minutes are
enough to start or resume one. A run cut off by a shutdown is resumed the way it started: one the
trigger started after the next idle period, one you started at once (after 20 minutes awake).
Turn the trigger off with **Start the scheduled jobs when the machine is idle** (setting
`scheduled_run_catch_up_enabled`, on by default).

Resolved review rows are pruned by a separate job, `MaintenanceReportRowCleanupJob` (a step of the
scheduled run, after compaction): approved, dismissed and ignored rows older than
`compaction_review_row_retention_days` (default 30) are deleted; active rows are kept. Set the
retention in Settings › Telemetry. Suggestions you dismissed stay suppressed after their row is
gone (both the original and, if you edited it, the edited proposal); ignored ones can be proposed
again. Rows a project rescan dismisses on its own record no suppression.

The cleanup job also prunes `expired` rows, keeps a snoozed row until its snooze ends, and deletes
suppressions that expired more than the retention ago. The review policies run as a step of the scheduled run
(`ReviewPolicyJob`, before the cleanup) and after a compaction run that seeded rows; see
[architecture](architecture.md#review-queue-classification-limits-and-policies-ui-5a).

Change sets (UI-4a) are pruned by `ChangeSetPruneJob` (the scheduled run's step after the cleanup): snapshots older than 30
days are cleared (every undo window has passed), and sets older than 90 days that no audit row
references are deleted. Compaction auto-merges are change sets too (actor `compaction:<run_id>`),
so the operator can undo one for 7 days (see [architecture](architecture.md#change-sets-and-undo-ui-4a-1570)), and so are
orphan auto-parents since R1b (`compaction.auto_parent`, the audit undo, 30 days).

**The run's actor.** Every write of a run is attributed to `compaction:<run id>`: the change set
and every audit row of an auto-parent, an auto-merge and the relation type sweep, and the audit
rows of the observation dedupe (which has no change set). So the edges dream state created or
changed are countable by the `compaction:` prefix of their audit rows' actor (until 1.94.0 only
the relation type sweep's audit rows had it: the auto-merge set the actor on its change set alone,
and the auto-parent had none).

### Feature flag


| Setting                        | Default | Effect                                                           |
| ------------------------------ | ------- | ---------------------------------------------------------------- |
| `enable_dream_state_compactor` | `true`  | When `false`, scheduled and manual compaction starts are skipped |


Configure under **System › Settings › Feature Flags**.

## Knowledge consolidation

Dream State R4-1a to R4-3d (`docs/plans/done/knowledge-consolidation-plan.md`). At idle time an LLM gives each fact
of a project a **kind** and **topic labels**, and each member entity its aspects, from one shared vocabulary.
Nothing in the graph moves: labels are rows of their own (`topic_assignments`), beside the facts. Since R4-1b the
vocabulary grows by count, the operator curates it on its own page and labels entities on Explore. Since R4-2 facts
are compared by a shared theme ([contradiction detection](contradiction_detection.md#pairing-by-a-shared-theme)) and
the pass links a fix to the issue it resolves. Since R4-3a the pass summarizes the labels of long fact lists, and
agents read by topic over MCP ([topic labels on read](mcp_tools.md#topic-labels-on-read)).

**It ships off.** `knowledge_consolidation_enabled` (Feature flags, default off): off, the job builds no prompt,
facts are compared as if they had no label, and labels and links already written stay. `knowledge_consolidation_projects` limits it to some Project roots by name.

**What runs, and when.** `KnowledgeConsolidationJob` is a step of the scheduled run, after the keyword paths and
before the stale scan (development also has a 4:30 entry in `config/recurring.yml`). It is not a compaction
phase: it holds its own advisory lock, never the compaction run's, and doesn't start while a compaction run is
running. One pass, one project at a time:

1. **Facts:** every active fact of the root and the members, except scan and code-map facts (they read their
   entity's labels), with no state row, an edited text, or an attempt pending. Batches of 20 grouped by entity,
   then facts with an attempt behind them 5 at a time. The answer gives each fact 1-2 **aspects** from a closed
   list of 16, 0-3 **themes** (from the vocabulary first, at most 2 new ones per batch, never an entity's name)
   and a **kind** (`rule`, `how_it_works`, `decision`, `location`, `fix`, `issue`, `work_log`). An experience
   fact is a work log; the fix side of an agent's or operator's "fixed by" link is a fix.
2. **Entities:** every member (never a root or a global entity), aspects only, with its parent and up to 5
   same-project neighbours and their labels as a hint (never inherited).
3. **Aliases** (R4-3d, `KnowledgeConsolidation::Aliases`), once every project is labelled: see "Aliases" below.
4. **"Fixed by" links** (R4-2, `KnowledgeConsolidation::Resolutions`): see below.
5. **Topic summaries** (R4-3a, `KnowledgeConsolidation::Summarizer`): see below.
6. **The count** (R4-1b, `TopicLabelCount`), last, and skipped after a Stop: see "The vocabulary" below.

A theme on an entity comes from the operator (Explore) only: the pass gives entities aspects, and agents label
facts.

**Labels and links from agents** (R4-3b). An agent can label a fact as it writes it, and name the issues it fixes
(`graph_write`'s [`topics` and `fixes`](mcp_tools.md#labels-and-fixes-on-write)). Its names go through the vocabulary as
an answer's themes do, with the same caps, and are stored with source `agent`; an id becomes a `fact_resolutions` row
with source `agent`. Both are in the write's own change set. The pass still asks such a fact for its kind and labels.

The pass replaces only its own (`pass`) labels; the operator's and agents' stay. A fact the answer leaves out
gets an attempt; after 3 it is stamped with no label. The pass stops between LLM calls on Stop, after 60 calls,
and after 3 batches in a row with no usable answer ("LLM unavailable, N pending": nothing is written). Its
calls use the `consolidation` chain (`llm_chain_consolidation`, default `ollama`) with
`knowledge_consolidation_timeout` seconds each (420 by default).

**Only a cloud model's answers** (R4-3d). A local model labelled too many facts wrongly, so unless
`knowledge_consolidation_local_llm` is on the pass skips `ollama` in its chains, wherever it stands. A call no cloud
model answers is a failed one: nothing is written, no attempt is counted, and its facts wait for the next pass. The
judge's chain is read the same way for the "fixed by" links: when it names no cloud provider the step is left out, and
the digest says "fixes not linked (the judge chain names no cloud provider)". Every other caller of these chains still
falls back to Ollama.

**A batch the anonymizer refuses** (R4-3d). A text that looks like one of its masks refuses the whole prompt. The batch,
of facts or of entities, is then halved until that item is alone, and only that item gets an attempt: after 3 passes it
is stamped, and its project's links no longer wait for it. A refused prompt sends nothing and costs no call. When the
prompt is refused without any item too (a label in its lists, say), nothing is recorded. The other refusals (cloud off,
budget spent) aren't split.

**"Fixed by" links** (R4-2). A fix doesn't outdate the issue it solves: both facts stay active, and a row of
`fact_resolutions` links them. For each `fix` fact not checked yet, the pass takes the project's active `issue` facts
that are older, within the source fact similarity distance, and allowed by the theme rule (not the keyword one); it asks the
judge (`llm_chain_judge`) 8 at a time, and on `resolves` writes the link with source `pass`. Any other verdict writes
nothing, and there is never a review row. A fix with no such issue costs no call.

- The calls count in the pass's 60, after every project's labelling and the alias questions, and a pass that has used
  them up links nothing. Stop and the 3 batches without an answer apply as above.
- A project with a fact still waiting for its labels is left for a later pass: an issue may not have its kind yet.
- A fix is checked **once**, until its text changes or it is relabelled. It stays unchecked, and is tried again at the
  next pass, while the judge left an issue unanswered, or while no real search is possible: vector search is off, or
  the fix or an older issue has no embedding yet.
- A pair that has a link already, whoever gave it, is never asked or written again.
- An issue recorded later than its fix isn't linked, nor one that names another project.

**Topic summaries** (R4-3a). For each entity of a labelled project with more than 20 active facts, each label that at
least 5 of them carry as their own gets 1-2 sentences, one `consolidation` call per label, the biggest groups first.
`get_entities` shows them in the entity's `topic_outline`. They are derived text in a table of their own
(`topic_summaries`): no change set, no Undo, and they don't travel in exports.

- A summary is written again when its group's facts or their text change, and deleted when the group falls under 5
  facts or the entity to 20 or fewer.
- An answer that isn't one summary of at most 450 characters is dropped: the summary written before stays, and the
  group waits for the next pass.
- A fact the anonymizer refuses is left out of its groups' prompts, so the other facts still get their summary. The
  outline still counts it. When every fact is refused, or the entity's name is, nothing is sent and the group waits.
- The calls come out of the pass's 60, after the links, so a first round over many long lists takes several passes; the
  digest says how many are still to write. Stop and the 3 batches without an answer apply as above.
- The prompt holds one entity's facts, its name and the label as data, scoped to its project, under the same cloud
  rule as the labelling.

**Cloud-off projects.** A project is labelled only when its prompts can reach a cloud entry: its Cloud switch is
on and the chain names a cloud provider. The others are skipped and named in the pass's report ("SynthKit: not
labelled (cloud off)"), unless `knowledge_consolidation_local_llm` is on, which lets Ollama answer. Each batch holds one project's data,
and a cloud send goes through the gate and the anonymizer as every cloud call does.

**The vocabulary** (`topic_labels`): the 16 aspects, 32 seed themes and their 46 aliases (`TopicLabelSeed`, written at
the start of each pass and before an agent's first label), and the themes the answers (`counting`, `source: learned`)
and the agents (`source: agent`) add. A theme maps onto a label by key (a variant reads as its canonical label, an
ignored one drops the theme), else by embedding within 0.05 of an adopted theme, else it is new. A cloud-capable prompt lists only seeds, its own project's labels and labels a
cloud-allowed project used in its own words, never one holding a name the anonymizer would mask.

**Aliases** (R4-3b). An alias is another name for a label, stored as a variant of it: "docs" reads as "documentation",
"auth" as "authentication", wherever a label is named (an answer, an agent's `topics`, a filter, the lookup, Explore, an
import). An alias of an aspect is a theme's row that reads as the aspect, and its uses count for the aspect; a theme in
an answer that reads as an aspect takes one of the fact's 2 aspects, or is dropped when both are given. The 46 built-in
ones are never written over a label the operator decided on or added; a counting or adopted theme of the pass or an agent
with such a name becomes the alias. The operator adds others on the page below.

The pass finds some itself (R4-3d). After the labelling it asks the LLM about the new counting themes of each project:
does this word mean the same topic as one of the labels, or none? A yes makes the word that label's alias, for every
project; a none, the usual answer, changes nothing.

- One call per project and pass takes up to 50 words, out of the pass's 60 calls. The labels and the words listed follow
  the cloud rule for prompts, and an answer counts only when it is a label of the list.
- A word is asked about once. Either answer puts the pass's name in the label's `decided_by` and leaves `decided_at`
  empty: the word isn't decided, so it still counts, folds and is adopted. A word with no answer (no call left, a refusal,
  a failure) is asked again at the next pass.
- The digest names the aliases ("2 aliases found (permissions: authorization, …)"), and the page marks them. **Restore**
  takes one back, and the pass never asks about that word again. They aren't in the pass's change set: its Undo leaves
  them.
- The question always goes to a cloud model, also with `knowledge_consolidation_local_llm` on: a local one called nearly
  every word an alias. A server whose chain is Ollama alone asks nothing.

The last step also embeds the vocabulary's labels that have no cached vector, so the MCP label lookup can match by
meaning without embedding them itself.

**How it grows** (R4-1b). The pass's last step counts every label, without an audit row or a change set: its
uses (assignments on active facts and entities), its holders (the distinct entities that carry it or hold a fact
that does) and its projects, a variant's counted with its canonical label. A label is the project's own words when the pass or an agent gave
it there (`own_project_ids`); the operator's labels never are. A counting theme is **adopted** at 10 uses, 3
holders and 2 projects, unless it holds a name the anonymizer would mask in one of the projects it is the own
words of. Two counting themes within 0.05 of each other (by embedding) are counted together and the most used
one is adopted; a counting theme within 0.05 of an adopted one, and nearer to it than to any other by 0.03, is
**folded** into it as a variant: only the label's row changes, and its assignments read as the adopted label from
then on. A theme a cloud-allowed project used folds only into a label safe to list in a cloud prompt; a label the
operator decided on is never folded. The pass's digest names the adoptions and folds ("themes adopted: 2,
folded: 1").

**The Topic vocabulary page** (System › Background jobs › Topic vocabulary, operator only) lists the aspects with
their counts (fixed in code: only an alias can be added), and the themes by status: adopted, counting, variants and
aliases (with the label each reads as) and ignored, each with its uses, holders, projects and other names. Per theme:

- **Rename…** gives the label a new form: every assignment reads it at once, and the old form stays as a variant,
  so an answer, a read or a lookup naming it lands on the renamed label. A change of case changes the label only.
  A form another label (or one of its variants) already has is refused, with an offer to merge into that label
  instead. Renaming back to the old form swaps the two.
- **Merge into…** makes the label a variant of another theme or of an aspect (never of one of its own
  variants); its variants follow it, read as the end of the chain.
- **Add alias…**, on aspects too, gives the label another name. An ignored label with that name becomes the alias; a
  theme with it is refused, with an offer to merge that theme into this label; an aspect's name and another label's
  alias are refused. **Restore** on the alias takes it back: a built-in one is then a counting theme, which the seed
  leaves alone.
- **Ignore** hides a label everywhere: its assignments stay, but read, list and prompt nothing; an answer naming
  it drops the theme. **Restore** brings an ignored label or a variant back as a label of its own, decided by the
  operator, so no count folds it again.

None of them writes a change set or touches an assignment. The **Topic vocabulary** card on Background jobs
counts the labels per group and status, shows when they were last counted and opens the page.

**Inheritance** (R4-1b, `TopicLabels::Effective`). An entity carries its own labels and, computed on read, those
of its `part_of` ancestors (down active `part_of` edges only; a cycle stops the walk), each from the nearest
carrier. A fact carries its own labels and its entity's. Variants read as their canonical label and ignored
labels drop out. Nothing inherited is stored.

**The digest, Undo and Relabel.** Each pass is one `dream.consolidation` change set (actor
`knowledge_consolidation:<report id>`, System › Activity), undoable for 30 days; its counts and digest are in an
internal `knowledge_consolidation_run` report, and the Dream State card shows the newest one ("Last topic labels
pass <time>: …", with Activity for its Undo). An Undo removes the labels and links the pass wrote and restores the labels it
replaced; one removed or given again since is skipped. The pass's state rows stay, so an undone pass isn't
asked again, nor a fix checked again, until a text changes. The digest counts the fixes linked and those still to
check, the summaries written and those still to write, and the words still to ask about. To ask again on purpose:
`bin/rails graph_mem:knowledge_consolidation:relabel ENTITY_ID=<id>` (an entity and its facts; a Project root,
the whole project), or **Relabel** in the entity's panel on Explore. It deletes state rows only, never a label or a link.

**On Explore** (R4-1b) the entity panel lists the entity's labels, own (with who gave them) and inherited (with
the entity they come from), and each fact's own. The operator adds a label to the entity or to a fact (a name of
the vocabulary, found by key through its variants, or a new theme, adopted at once as his) and removes his own;
each is an undoable `explore.topic_label` change set. An add over the pass's or an agent's label replaces that row
in the same set, so its Undo puts it back, and the pass never replaces the operator's labels. The toolbar's
**Topic** select highlights (or, with Filter, keeps only) the entities carrying a label and their ancestors: a solid
ring for their own, dashed when inherited, dotted when only one of their facts carries it.

## Operator controls

The **Dream State / Compactor Run** card on **System › Background jobs** (`/system/jobs`; the Maintenance hub that held it until 1.62.0 is gone) shows:

- Run status badge (`idle`, `running`, `paused`, `completed`, `failed`)
- Phase stepper (`relation_types` → `dependency_edges` → `orphans` → `tree_walk` → `relationship_discovery`)
- Cursor entity, pause flag, timestamps, duration
- Live stat chips (**Relation types fixed** counts the retyped, case-fixed and merged relations; **Dependency rows queued** the `swap` and `add` rows; **Relation reviews queued** the `relation_review` rows, R1c)
- **Pause** / **Start / Resume** buttons
- **Repair relation duplicates** when a failed run may be caused by relation integrity issues
- **Relation links** (R3-3a): "Last links written <time>: …", the summary of the last pass that wrote links, with a link to its Undo on System › Activity
- **Topic labels** (R4-1b): "Last topic labels pass <time>: …", the newest knowledge consolidation pass's digest, with a link to System › Activity

Manual start enqueues `DreamStateCompactionJob` via `CompactionRunner.start_or_resume!`.

The **Relation types** card below it runs the same sweep on demand and lists the types that nothing maps. A run that was created before the `relation_types` phase existed keeps its phase and never visits it.

### Relation vocabulary card

The card (named Relation types before R3-2) counts the verbs waiting for confirmation and the suspended ones. Its link opens the Relation vocabulary page: the **Verbs** first (candidates with **Confirm**, **Change…** and **Ignore**; confirmed verbs with **Suspend** and **Change…**; suspended ones with **Resume** and **Change…**; the verbs still counting, read-only), then the unmapped relation types below. Since 1.100.2 a confirmed or suspended verb that isn't a seed verb also has **Ignore** (`RelationVerbDecision.ignore`): it is still counted, never applied, and its `relation_type` and `direction` are cleared, since only confirmed and suspended rows carry a mapping and `RelationTypeDecision.remove` refuses a learned type while any verb row maps to it. Nothing already written changes: the edges it wrote stay, and so does a learned type created for it. A seed verb keeps **Suspend** only (`:seed_verb`). An ignored verb has **Change…**, which confirms it with the new mapping and sets `resumed_at`, so the edges and removals of its earlier mapping don't count against it. **Change…** labels each direction by role (the fact's entity, the entity it names), with the verb's one type pair or its shape as a hint and an example fact from the newest run (`RelationDiscoveryRun.example_for`). **No verb maps to `part_of` or `relates_to`**, nor to a variant of either: Confirm and Change… refuse them, Change… doesn't offer them, and no suggestion names them. Ownership stays with agents, project scans and the orphan phase: every pair the mention rule counts is outside the holder's `part_of` chain, so such an edge would move an entity, and a `part_of` can't be ended. **Change…** lists the types whose gloss is nearest the verb first, or creates a new type with its gloss; after a new type the page lists the unmapped stored types spelled near it, each with **Map here**. No MCP tool confirms a verb, and nothing on the page writes an edge. A suspended verb says why ("Suspended: 6 of 30 of its edges removed"), and so does Home.

**Last pass that wrote links (<time>)** (R3-3a) lists the edges of the last pass that wrote any (a pass that writes none doesn't replace it) that are still there, each with its verb, its two entities, the fact it came from and **Remove**, which deletes the edge as Explore's Remove does: a revert, so the pair is never written again and the verb's count grows. Undo of the whole pass is on System › Activity.

**Canonicalize relation types** opens a dry run: the sweep's counts, with nothing written (the page lists counts only; the report of the real run lists each change). **Run the sweep now** then queues `RelationTypeSweepJob`, which shows its progress on the card. The button is refused while another sweep is queued or running, and while a dream-state run is in progress (its first phase is the same sweep): pause that run or wait for it. A sweep from the card asks a running dream-state run to pause first, like a graph write does.

The card also shows the last sweep of any source (the card, the rake task or a dream-state run: when, by whom, the counts), **View the changes** (the report, 100 changes a page) and **Relation vocabulary (N unmapped)**. Below the verbs, that page lists each stored type that is neither canonical nor mapped, with its use count, the spellings it is stored under and two example edges. Per type, **Map** to a known type (a learned one too) adds a row to `relation_type_mappings`, and **Accept** keeps it as a known type of its own (a row mapping it to itself). The **Mappings** table lists every row with **Remove**. None of these retypes anything: the next sweep applies a mapping, and removing a row changes no relation. A type mapped to `part_of` is queued for review by the sweep, like any variant of it.

The same sweep runs from the command line:

```bash
bin/rails graph_mem:canonicalize_relations                 # runs the sweep
DRY_RUN=1 bin/rails graph_mem:canonicalize_relations      # counts only, nothing written
VERBOSE=1 bin/rails graph_mem:canonicalize_relations      # also lists the changes
```

### Relation type change sets

The sweep's change sets (`dream.relation_types`, one per batch that writes) can't be undone from System › Activity or `POST /changes/:uuid/undo`: a restored variant would be canonicalized again on save, and a merged row would collide with its twin. Activity shows why in the set's Undo column. To reverse a change by hand, use the sweep's report, which lists each relation's id, old and new type and the id of the twin it was merged into; past the 2,000 changes a report lists, the set's audit rows (Audit log) have the rest.

Two other undos restore a deleted relation with the type it had stored, without canonicalizing it again: the audit undo (for instance of a `relation_retype` apply) and the undo of an entity merge. The next sweep canonicalizes such a relation.

## MCP tools


| Tool                      | Purpose                                                                                              |
| ------------------------- | ---------------------------------------------------------------------------------------------------- |
| `dream_state_status`      | Returns `dream_state`, `run_id`, `phase`, `cursor_entity_id`, `pause_requested`, `stats`, timestamps |
| `get_maintenance_reports` | Read `compaction_review` queue and other maintenance reports                                         |
| `graph_delete`            | Apply a known merge as a `merge_entities` operation (also triggers cooperative pause)                 |
| `suggest_merges`          | On-demand duplicate search (separate from dream-state auto-merge thresholds)                         |


On the maintenance profile, agents should call `dream_state_status` for a cheap health check and `get_maintenance_reports(report_type: "compaction_review")` to drain the review queue.

## Relation integrity recovery

Compaction merges and moves assume relations are well-formed. Duplicate or conflicting relation rows can cause `merge_into` to fail with uniqueness errors.

`RelationIntegrityRepairer` (`app/services/relation_integrity_repairer.rb`) scans for:

- Same-direction duplicates — multiple rows for the same `(from, to, type)` (auto-deleted)
- Reverse pairs — `A→B` and `B→A` with the same type
- Merge collisions — one child linked to multiple parents with a single-parent type such as `part_of`

Default integrity sweeps (`GraphIntegrityService`) auto-repair same-direction duplicates and queue ambiguous reverse pairs / merge collisions into `compaction_review` as `relation_integrity` rows. Each row preserves a reviewed `keep_id` and the selected `delete_id` / `delete_ids`.

Operators and agents can apply those rows from the compaction-review UI or via `apply_maintenance_review` (deletes the reviewed duplicates with `Current.deletion_reason = "duplicate"`; already-absent relations are a safe stale outcome). The dashboard **Repair relation duplicates** button still runs an explicit destructive repair (`review_ambiguous: false`), then operators can **Start / Resume** compaction.

Since 1.93.1 that button is safe for membership. A `part_of` edge decides which project an entity belongs to, so the repair takes the membership lock before one transaction, finds the issues under it, deletes the extra parents and the newer edge of each reverse pair, and syncs each child of a deleted `part_of` edge to the parent it keeps (or to no project). If a child's name is already taken in that parent's project, the whole repair rolls back and the notice says "Relation repair refused, nothing was deleted: …"; rename or re-parent one of the two, then repair again. The unattended callers (the pre-flight and the nightly garbage collection run with `review_ambiguous: true`) delete only same-direction duplicates, which the unique key makes impossible, so they never delete a `part_of` edge: they queue `relation_integrity` rows.

## Safety guarantees

- `Project` **roots are protected** — never auto-merged, never deleted by compaction logic (`NodeOperationsStrategy::PROJECT_ROOT_PROTECTED_ERROR`).
- **Deterministic traversal** — sorted IDs and `id > entity.id` merge ordering make runs reproducible.
- **Review band** — cosine distance between **0.10** and **0.30** requires human or agent confirmation.
- **Type-safe merges** — only entities of the same `entity_type` are considered for auto-merge or merge review. `NodeOperationsStrategy#merge_into` refuses cross-type merges.
- **Low-confidence orphans** — token scores below **10** are never auto-parented.
- **Dependency-like entities are never parented or swapped unattended by default** — an orphan of a dependency-like type gets an `add` row, and a library `part_of` a Project a `swap` row; only the `auto_apply_relation_retype` policy, off by default, applies swaps on its own.
- **Relation links are written only with `relation_links_auto_apply` on** (off by default), only for confirmed verbs, never `part_of` or `relates_to`, within the caps, in one undoable change set per run; a removed or undone edge suppresses its pair for good and counts against its verb (R3-3a).
- **A removal fact never ends a relation unattended, unless the policy is on** — it queues a `relation_review` row, which a person applies, one by one (R1c; its apply since R2-2), or, for a `depends_on` only, the `auto_apply_relation_review` policy, off by default, when its four rules agree (1.97.0). Nothing deletes a relation for it, and nothing ends a `part_of`.
- **Pre-flight integrity sweep** — before each run, `GraphIntegrityService` auto-repairs counter cache drift and dangling relations (a dangling `part_of` whose child survives is deleted with a membership sync, and kept with a logged warning on a name collision), backfills missing embeddings (queuing failures for review), and detects observation lifecycle corruption (active with `obsoleted_at`, superseded without `superseded_by`, cross-entity `superseded_by` references). Lifecycle issues and embedding failures are queued into `compaction_review`. A lifecycle row's **Repair** (1.86.0) re-reads the observation: superseded without `superseded_by` points at its active same-entity `outdated_by`, else becomes obsolete; active with `obsoleted_at` has it cleared; a cross-entity `superseded_by` is Dismiss only. Undoable; a row already consistent is resolved, and the Dangling policy dismisses it.



## Dream-state vs. garbage collector


|                     | Dream-state compactor          | Garbage collector                        |
| ------------------- | ------------------------------ | ---------------------------------------- |
| **Mutates graph?**  | Yes                            | Yes (through `GraphIntegrityService`)    |
| **Orphan handling** | Auto-parent or queue           | Report only (stricter orphan definition) |
| **Duplicates**      | Deletes identical observations | Deletes duplicate observations           |
| **Entity merges**   | Auto-merge when cosine < 0.10  | —                                        |


The garbage collector still creates diagnostic reports, but it now actively deletes duplicate observations and repairs `memory_observations_count` counters. A brand-new compaction run also runs `GraphIntegrityService` before processing to repair relation integrity and stale counters. Per-entity failures inside `tree_walk` are logged and skipped instead of halting the whole run.

See [garbage_collector.md](garbage_collector.md) for details on the self-healing GC job.

## Acceptance and usefulness benchmark

GraphMem includes a deterministic integration benchmark that exercises the real dream-state pipeline end to end:

- **Spec:** `spec/integration/dream_state_usefulness_spec.rb`
- **Helpers:** `spec/support/dream_state_acceptance_helper.rb`
- **Tag:** `:with_test_embeddings` (enables MariaDB `VEC_FromText` test vectors without Ollama)

### What the passing scenarios cover

The benchmark builds a deliberately messy graph (orphans, duplicate observations, auto-merge and review-band entity pairs, protected Project roots, and control entities) and runs compaction through `CompactionRunner` → `DreamStateCompactionJob` until `completed`.

It asserts:

- safe orphan parenting and low-confidence review queueing;
- byte-identical observation deduplication;
- high-confidence auto-merge with provenance preserved;
- review-band pairs queued in `compaction_review`;
- cooperative pause/resume from `cursor_entity_id` without losing progress;
- structural usefulness deltas (fewer entities, observations, orphans, duplicate groups);
- deterministic text-search behavior before and after compaction;
- MCP readability via `dream_state_status` and `get_maintenance_reports`.

### Pending discovery scenarios

The benchmark also covers **relationship discovery** end to end: issue/solution and dependency proposals are limited to the source entity's resolved `part_of` project subtree. Disconnected entities are self-scoped. The sole cross-project exception is an active observation whose content is byte-identical on both entities; that evidence may propose `relates_to`. It also covers duplicate-suppression for existing relations and reachability improvements after manually accepting a proposal.

Run the benchmark:

```bash
bundle exec rspec spec/integration/dream_state_usefulness_spec.rb
```

## Typical agent workflow

1. On the maintenance profile (`/mcp/maintenance`), call `dream_state_status` to see whether compaction is `running` or `paused`. Default-profile agents don't need to: mutating tools pause compaction automatically.
2. During work, mutating tools automatically pause an active run if needed.
3. Periodically call `get_maintenance_reports(report_type: "compaction_review")`.
4. Apply clear merge suggestions with a `graph_delete` `merge_entities` operation; parent orphans manually when scores are ambiguous.
5. Prefer `search` before `graph_write` to avoid creating duplicates the compactor must later merge.

