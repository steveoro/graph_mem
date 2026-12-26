# Plan: changed-paths notes and a Rails schema summary

> **Status (2026-12-26):** G1 has been run. "Held" is 0 of 20. "Named" is 6 of 20 against a search's first 5
> results and 2 of 20 against its first page. The 4-irrelevant ceiling was not paired before the notes were read,
> so it is not applied after the fact. P1 and P2 stay in the train until that is decided. Decisions 1, 3, and 6
> stand. Decision 2 is `paths` on `search`. Track 2 (P3–P5) is parked. Grounded on `main` at
> `1.104.0` (`b221134e`), after [`ranking-undo-and-ui-plan.md`](done/ranking-undo-and-ui-plan.md) shipped
> `EntityRead` (#271), newest-first ranking (#270), undoable entity deletes (#269), dark mode (#273), and saved
> searches / command palette (#274). This file replaces the two parked brainstorms this pull request opened with.
>
> P1 and P2 are not scheduled. Closing them is a separate decision, below.

## Context

Two low-priority ideas were debated on PR #268 (2026-12-23 and 2026-12-24):

1. **Structural impact after an edit:** given an edited class or a PR's changed file list, surface downstream code and
   prior `experience` / `rule` / `issue` / `fix` notes.
2. **A Rails schema view beside the code map:** parse committed `structure.sql` / `schema.rb` files offline and compare
   what the database enforces against what the Rails models declare.

Two review rounds narrowed both tracks:

- **What survived:** a small **changed-paths → notes** lookup (formerly Slice B) that needs neither a graph walk nor
  new edges.
- **What was dropped or parked:** Rails layer-direction checks (Slice C) are dropped. Reference-edge impact walks
  (Slice A), full schema trees (Options A and B), and the schema summary (Option C, slices P3–P5) stay parked.
  Months-of-telemetry PRs are replaced by the P1 offline check.
- **Why this train:** the surviving cut is P1 plus P2. P2 waits on G1.

## Baseline on `main` (`1.104.0`, verified)

Production counts already measured on 2026-12-23
([`ranking-undo-and-ui-plan.md`](done/ranking-undo-and-ui-plan.md)):

| What | Count |
|---|---|
| Active facts / entities / active relations | 3,771 / 497 / 837 |
| Calls in 60 days: `search`, `get_entities`, `traverse_graph` | 476, 152, 2 |

Code facts verified on `main` (`b221134e`):

- **`EntityRead` is live (`1.103.0`, `app/models/entity_read.rb`).** Daily per-entity `returned` and `opened` counts,
  kept 400 days (`EntityRead::MAX_AGE_DAYS`), with a look at those counts about the end of March 2027
  (`ranking-undo-and-ui-plan.md`, item 3). A read tool reports ids by overriding `ApplicationTool#entity_reads`.
  `ApplicationTool#record_entity_reads` calls `EntityRead.record` after the tool has answered and rescues every error,
  the same way `ToolTelemetry.record` cannot fail a call. `GetEntitiesTool#entity_reads` returns
  `{ opened: arguments[:entity_ids] }`.
- **`ProjectScanJob#complete!` drops the code-map counters (`app/jobs/project_scan_job.rb`, the `details:` merge at
  lines 165–171).** `RailsCodeMap` already computes `complete` (boolean) and `unreadable_files` (a count) inside
  `result.code_map` (`app/services/rails_code_map.rb`, the `counters:` hash). `ProjectScanJob` copies selected scan
  counters plus `fallback` / `partial` into `OperationProgress` and leaves the code-map pair out. A later path lookup
  cannot tell whether an unmatched path was absent or missed by an incomplete map.
- **`Defined at` provenance is already parsed by code.** `GraphifyRescan::PROVENANCE_PATTERN`
  (`/\ADefined at (.+?)(?::L?(\d+))?\z/`) is reused by `ProjectScanner::SkeletonWriter` (`DEFINED_AT`). A complete scan
  obsoletes `Defined at` when a file disappears (`ProjectScanner::SkeletonWriter#retire_gone_entities`).
- **View templates have folder entities, not per-file entities (`app/services/rails_code_map/views.rb`).** One `View`
  entity per folder under `app/views/` (fact `Templates: ...`, capped at `RailsCodeMap::Views::MAX_TEMPLATES`, 20), and
  one `Layout` entity per file under `app/views/layouts/` with `Defined at`. Files directly in `app/views/` are skipped.
- **`RailsAstExtractor` does not yet read ActiveRecord schema metadata (`app/services/rails_ast_extractor.rb`,
  `dsl_emitters.rb`, `roles.rb`).** A `Prism::DefNode` emits the method and does not walk its body. `emit_association`
  returns when `polymorphic` is true and does not read `optional:` or `self.table_name`. `Roles` assigns `Model` from
  `app/models/` (`DIR_ROLES`) before the superclass chain, so a PORO in that directory is typed `Model`.
  `Roles::MAX_CHAIN` is 10.
- **Public-repo probes from the PR #268 reviews (orders of magnitude):**
  - `goggles_db` (`a7b51db`, 162 files, `spec/dummy/db/structure.sql`, 115 tables, 12 views, 39 foreign keys):
    - `*_id` without a foreign key, on tables with a model: 144 / 178.
    - Required `belongs_to` on a nullable column: 105 / 117 (the normal state, not a signal).
    - Optional `belongs_to` on a `NOT NULL` column: 3 (`parent_import_key` on `DataImportLap`,
      `DataImportMeetingRelaySwimmer`, `DataImportRelayLap`).
    - `belongs_to` whose column is missing: 0.
    - `*_id` with no `belongs_to`: 34, of which 9 are inherited from `AbstractMeeting`.
    - Tables with no model: 44 (Rails and gem tables included).
  - Cross-repo dumps: `goggles_db` (`a7b51db`) and `goggles_main` (`main`) share the same 502 `schema_migrations`
    versions. `goggles_api` (`master`) lists 500 (missing `20261027120000` and `20261027120100`, which is why
    `goggle_cups` differs). Zero body drift at equal versions. `goggles_main` and `goggles_api` each commit the
    115-table dump and hold only `application_record.rb` under `app/models/`. `goggles_main` also has its own
    `db/migrate/`.
  - Merged-PR path-shape replay: in this repository (last 50 merges), 163 / 327 `_spec.rb` paths had a conventional
    subject and 144 of those subjects were already in the diff (19 extra, in 8 PRs). In `goggles_db` (34 merges),
    49 / 50 had a subject and 34 were already in the diff (15 extra, in 4 PRs).

---

## Track 1 — Changed-paths gotcha lookup (Small Slice B)

### Goal

Given a `project_id` (Project root) and a list of changed relative file paths (such as a PR diff), return the active
non-structural notes attached to the entities those files define. No graph walk and no new relation edges.

An agent can already find callers of `Order` with a text search on the live worktree. It cannot find "charging an
order with a voided invoice double-posts" that way. That note is what graph_mem adds.

### Design (P2, gated by G1)

- **Input:** `project_id` (must resolve to a `Project` root) and `paths` — either relative path strings or objects
  `{ path, status?, previous_filename? }` so a deleted or renamed file carries its prior path.
- **Path normalization.** `Defined at` is relative to the scan root. A diff is relative to the git root. Those match
  only when the scan root is the git root. `ScanRootPolicy` can accept a parent folder or a subfolder, and
  `ProjectScanJob.enqueue` already stores `project_root` on the operation. P2 strips that prefix from `Defined at`
  and from the input paths, and puts a path that does not fall under the scan root in `out_of_scope`, not in
  `unmatched_paths`.
- **Path → entity resolution (v1, no new table):**
  1. **Code entries:** match `Defined at <file>[:L<line>]` facts (`source: "rails_code_map"`) with
     `GraphifyRescan::PROVENANCE_PATTERN`. For a deleted or renamed path, and for `previous_filename`, also read
     **obsolete** `Defined at` facts, so notes on a removed or moved file survive a complete rescan. The time filter
     in G1 applies to the notes, not to these rows: a `Defined at` fact is dated when the scan wrote it.
  2. **Layouts and routes:** match `app/views/layouts/...` and `config/routes.rb` by entity name and `Defined at`.
  3. **View templates:** map `app/views/<folder>/<template>` onto the folder `View` entity `app/views/<folder>`
     (`RailsCodeMap::Views`). Files directly under `app/views/` are skipped by the map and reported as such.
  4. **Test and spec files:** `*_spec.rb` and `*_test.rb` are counted in `test_files_skipped` and kept out of
     `unmatched_paths`. Projecting `spec/models/order_spec.rb` onto `app/models/order.rb` waits. If it is added later,
     those hits are marked `inferred: true`.
  - A structured file-to-entity table is not built in v1. Add one only if the P1 replay shows paths missed because
    `Defined at` was parsed as text.
- **Notes returned:** active observations on the matched entities. The set is perspective `experience`, or a fact
  whose kind is `rule`, `issue`, or `fix`. `KnowledgeConsolidation::Kinds` reads an `experience` fact as `work_log`.
  `knowledge_consolidation_enabled` defaults off, and without a stored label a world-perspective rule or issue has
  no kind, so a default install returns experience facts and stated fix links. G1 says which of those it measured.
  Newest first, per `1.103.0`. P2 caps notes per path and notes in one response, and returns how many were left out.
  The two caps are chosen in the P2 pull request, before that code merges.
- **Scan provenance in the response:** the latest completed scan's `finished_at` (when the snapshot completed;
  `created_at` is when the row was queued), `operation_id`, `code_map_complete`, `code_map_unreadable_files`, and
  `git_head`. `git_head` is freshness metadata. It does not reclassify a miss as "scanned a different commit": the
  input carries no revision, and a dirty worktree is not recorded (decision 3).
  - When `code_map_complete` is true, unmatched paths are returned in `unmatched_paths`.
  - When `code_map_complete` is false, or unknown on a scan from before P1, unmatched paths are
    `coverage: "incomplete"` rather than hard misses.
- **Read tracking:** `SearchTool#entity_reads` already returns `{ returned: ... }` from the result
  (`app/tools/search_tool.rb`). The paths payload puts the matched ids in that result, so they count as `returned`.
  `opened` stays "asked for by id" (`app/models/entity_read.rb`, `GetEntitiesTool#entity_reads`). Do not call
  `EntityRead.record` from the tool body. `ApplicationTool#record_entity_reads` already does, and a second call
  would count the ids twice. `get_entities` is not changed.
- **MCP surface (decision 2, revised):** `paths` is an optional argument on `search`. There is no `get_path_notes`
  tool, and `get_entities` stays as it is (`entity_ids` required, no `project_id`).
  - `paths` absent: `search` behaves as it does today. `project_id` stays optional.
  - `paths` present: `project_id` is required. `query` stays optional and does not replace the path resolution.
    `list_topics: true` together with `paths` is `GraphMem::InvalidArgumentsError`.
  - `project_id` is the Project root to resolve. It does not change the caller's `AgentContext`.
  Profile counts stay 12 / 9 / 22 (`docs/mcp_tools.md`). The `tools/list` snapshot changes because `search` gains
  `paths`.

---

## Track 2 — Rails schema summary (parked 2026-12-25)

P3, P4, P5, approval items A3 and A4, decision 4, and the schema-audit script are not in this train. The audit is
accepted as G2 failing: 0 rare mismatches in this repository, 3 optional-on-`NOT NULL` associations in `goggles_db`
(the `parent_import_key` cases, possibly deliberate), 0 missing columns, and one missing-foreign-key change across
24 dump commits. `goggles_api` was still two migrations behind at `8ad76cf`; that check belongs in that repository's
CI. Nothing here is built.

If the track is reopened, the dump winner is the configured format, not a timestamp race. Read
`config.active_record.schema_format` (`:sql` in this repository's `config/application.rb`). When `database.yml` sets
`schema_format` per database, follow the primary database. Use `structure.sql` when the format is `:sql` and that
file exists, otherwise `schema.rb`. There is no `Data` Project. `DatabaseSchema` is already a vocabulary alias
(`app/lib/graph_vocabulary.rb`). Column, index, and foreign-key lists stay out.

---

## PR train and gates

| Slice | Content | Gate / dependency |
|---|---|---|
| **P1** | On scan completion, persist `code_map_complete`, `code_map_unreadable_files`, and `git_head` (`git rev-parse HEAD`) on `OperationProgress`. Read-only PR-replay script. | None. No MCP change and no migration. Runs **G1**. |
| **P2** | Changed-paths lookup on `search` (`paths`): `Defined at`, obsolete facts, view-folder fallback, test-file bucket, scan provenance, `entity_reads`. `get_entities` is unchanged. | **G1:** offline replay of 50–100 merged PRs. Each column, "held" and "named", clears **at least 5 of 20** at **at most 4** irrelevant notes per useful one (decision 1). |

### G1 replay protocol (run in P1)

A production scan has to earn its place. None has been run: `MemoryObservation.active.where(source: "rails_code_map").count`
was **0** on 2026-12-25. The reason is noise. A scan that adds file-location entities works against the goal, which is
more meaningful knowledge, from traversal, from scans, or from both. The relation-discovery plan recorded "Project scans
ever run: 0" on 2026-12-02, and 509 entities on 2026-12-04; the ranking plan recorded 497 on 2026-12-23. The "held"
column runs on a scanned copy, the way the relation-discovery kickoff did, and remeasures `tree_walk` on that copy
before anyone treats the scan as cheap. The "named" column does not need a scan.

1. Take the last 50–100 merged PRs on a public repository (this repository and/or `goggles_db`).
2. Split **feature/fix** PRs from **docs/dependency** PRs.
3. Resolve changed paths with P2's rules, twice. **Held:** the entity the path defines, via `Defined at`, the
   view-folder fallback, obsolete `Defined at` for deletes and renames, test files counted apart, and entities
   deleted or merged since counted apart. **Named:** an active note whose text names that file's constant or path.
   A one-word constant is not a match (`Order` matches prose). A namespaced or multi-word constant is
   (`SearchFilter`, `GraphSearch`). Score the two columns apart. Do not add a named hit to the held count.
4. Keep the **notes** as they stood at the branch's base commit: `created_at` before that time, and `obsoleted_at`
   null or after it. Do not use `pr_opened_at`. Do not apply that cutoff to `Defined at` rows. The held resolution
   uses the copy's scan.
5. The control is `get_context` plus one `search` on the PR title. The same control serves both columns.
6. Hand-read a stratified sample of 20 PRs. A hit is a `rule`, `issue`, `fix`, or `experience` note that the column
   showed, the control did not, and that would have helped the PR. Record irrelevant notes shown per useful note,
   per column.
7. **Go bar (decision 1):** each column, on its own, has at least 5 of the 20 PRs with one extra useful note, and
   shows at most 4 irrelevant notes per useful one over the whole sample. The ceiling is fixed before anyone reads
   a note. It is not raised or lowered after the sample is read. The sample of 20 is drawn from PRs that touch at
   least one existing code file or view folder. The write-up reports the share of merged PRs that don't. One column
   passing does not pass the other.

`git_head` on the scan (decision 3) is the hex id of `HEAD` at scan time. The replay prints it next to each PR's
base commit. It does not, by itself, turn a miss into "different commit": the worktree may have been dirty, and
decision 3 does not store that. A null `git_head` does not fail the replay.

### G1 result (2026-12-26)

Run on a scratch copy of production at `1.104.0`. Two judges, each in a fresh session, scored notes without being
told which lookup had found them. They disagreed on 28 of 115 notes. One project, 20 PRs. The 7 notes that a title
search did not already show have not been read by Steve.

| | held | named | bar |
|---|---|---|---|
| PRs with a useful note the title search's first 5 results did not hold | 0 of 20 | 6 of 20 | 5 of 20 |
| The same, against that search's first 20 results | 0 of 20 | 2 of 20 | not in the bar |
| Notes shown | 0 | 115 | |
| Useful to both judges / irrelevant | 0 / 0 | 22 / 93 | |

"Held" fails the count bar. No note sat on a changed file's own entity in any of the 20 PRs. A scan adds entities
and does not move notes, so it would not have changed that column.

"Named" meets 5 of 20 against the first 5 results and misses it against the first page. Of its 22 useful notes, the
title search already held 15 in its first 5 results and 20 on its first page. The plan's control is one title
search. It does not say whether the first 5 or the first page is the comparison, so the count bar is not settled
for this column.

The noise ceiling is not settled either. The plan says at most 4 irrelevant notes per useful one and does not say
which notes are in the ratio. Three readings of the same 115 notes:

| Reading | Ratio | At most 4 |
|---|---|---|
| Every note shown: 93 irrelevant / 22 useful | 4.2 | fails, by one note |
| Only notes the title search did not find: 26 / 7 | 3.7 | passes |
| All irrelevant notes over only the extra useful ones: 93 / 7 | 13.3 | fails |

A reading is not chosen after the notes have been read.

Of 537 Ruby files, 90 (17%) are named by at least one active note. That count is not a gate.

---

## Approval items

| Item | What | Slice |
|---|---|---|
| A1 | `OperationProgress` details store `code_map_complete`, `code_map_unreadable_files`, and `git_head` (40 hex characters, or null) | P1 |
| A2 | Optional `paths` on `search`. `project_id` is required when `paths` is present and stays optional otherwise. `get_entities` is unchanged. Tool counts stay 12 / 9 / 22. The `tools/list` snapshot changes the `search` schema | P2 |

No new gem. `prism` is already in the bundle. SQL parsing reads the committed file and does not connect to a database.
Nothing touches the MCP lockdown, the anonymizer, or the cloud gate.

---

## Agreed decisions (2026-12-25)

1. **Scope and the G1 bar.** Slice C (layer checks) is dropped. Slice A (the impact walk) and Schema Options A and B
   stay parked. Track 2 (P3–P5) is parked with them. G1 scores "held" and "named" apart. Each passes when at least 5
   of 20 hand-read PRs show a useful note beyond `get_context` plus one `search` on the PR title, and that column
   shows at most 4 irrelevant notes per useful one. Notes are taken as of the branch's base commit. A one-word
   constant is not a named match.
2. **Track 1 MCP surface (P2).** `paths` is an optional argument of `search`. `project_id` is required when `paths`
   is present. There is no `get_path_notes` tool, and `get_entities` is unchanged. Profile counts stay 12 / 9 / 22.
3. **Git provenance on scans (P1).** A completed scan stores `git rev-parse HEAD` (the hex id only) beside
   `code_map_complete` and `code_map_unreadable_files`. Dirty state and branch name are not stored. When the scan
   root is not a git checkout, or the command fails, `git_head` is null.
4. **Schema ownership.** Parked with Track 2. There is no `Data` Project and no `schema_owner` setting in this train.
5. **Dual-dump conflict.** Parked with Track 2. If that work is reopened, the winner is
   `config.active_record.schema_format` (the primary database when `database.yml` sets it per database), not the
   newer migration timestamp.
6. **Publishing.** This plan lives on PR #268, rebased onto `main` at `1.104.0` (`b221134e`). The two brainstorm
   files are removed. [`further_development_ideas.md`](ideas/further_development_ideas.md) points here.

## Not decided (2026-12-26)

The G1 numbers are recorded above. These would change the train, and they are not adopted:

- Close Track 1, so P2 is not built.
- Drop P1's scan fields (`code_map_complete`, `code_map_unreadable_files`, `git_head`). They exist to serve P2.
- Record that a full scan did not earn its place for this use. The test says nothing about scans for other uses, or
  about notes an agent might save on a class entity if that entity existed.

---

## Checks

- Every slice: `bundle update` at PR start (per [`further_development_ideas.md`](ideas/further_development_ideas.md)),
  synthetic-data specs that fail on the old code, the full RSpec suite, RuboCop, Brakeman, and MCP `tools/list`
  snapshots where a tool schema changes.
- **P1:** `OperationProgress` stores `code_map_complete`, `code_map_unreadable_files`, and `git_head` on a complete
  scan and on a capped scan; `git_head` is null when the root is not a git checkout. The replay script is read-only
  and is not part of CI.
- **P2:** exact `Defined at`, a line that only moved, obsolete `Defined at` for a delete and a rename with
  `previous_filename`, a view template resolving to its folder, a layout match, test files absent from
  `unmatched_paths`, a path outside the scan root in `out_of_scope`, an incomplete map reported as
  `coverage: "incomplete"`, `paths` without `project_id` rejected, `get_entities` unchanged, and
  `SearchTool#entity_reads` returning the matched ids as `returned` with no second `EntityRead.record` call. The
  response names `finished_at`.

---

## Explicitly dropped or parked

| Idea | Disposition | Why |
|---|---|---|
| **Slice C — Rails layer-direction checks** | **Dropped** | A model referencing a controller had 0 hits in `goggles_db` and in this repository. Model → service (13 hits here) is ordinary Rails. A layer rule belongs in a linter on the live source, not in a review queue. |
| **Slice A — impact walk and `references_constant` edges** | **Parked** | Today's edges reach 0 non-model dependents across 93 models in `goggles_db` and 28 here. Constant references at depth 3 reached 169 of 473 files here. Production `traverse_graph` was 2 calls in 60 days. If it is ever built: depth 1 by default and 2 at most, a count per role before the list, the relation named `references_constant` (not `calls` or `depends_on`), `part_of` as grouping after the walk, a rank before the entity cap, and code dependency (incoming, every type) kept separate from data dependency (incoming `belongs_to` plus outgoing `has_many` / `has_one`). |
| **Schema Option A — a `DatabaseTable` tree under the code Project** | **Parked** | A hundred table entities per project land in the 1,000-entity subtree and in the Apps drawing, and they grow dream-state `tree_walk`. A table named like a model collides on the case-insensitive unique name. Option C can grow into A later. The reverse is a migration. |
| **Schema Option B — a sibling `Data` Project** | **Parked** | `set_context` holds one project, so search and summarize would split, and `TopicLabels::Effective` does not cross `maps_to`. |
| **Schema Option C — summary, rare mismatches, deltas (P3–P5)** | **Parked** | G2 failed. The accepted audit: 0 rare mismatches here, 3 optional-on-`NOT NULL` associations in `goggles_db` (`parent_import_key`, possibly deliberate), 0 missing columns, one missing-foreign-key change across 24 dump commits. Host lag on `goggles_api` (`8ad76cf`, two migrations) belongs in that repository's CI. A3, A4, decision 4 (`schema_owner`), and the schema-audit script go with this row. If it is reopened, decision 5 is the configured `schema_format`. |
| **Column, index, and foreign-key lists on models** | **Dropped** | They copy a file the agent can open, go stale between scans, and add long repeated text to search and to embeddings. |
| **A months-long telemetry PR, including a stdio session id** | **Dropped** | Telemetry shows what agents ask of tools that exist. The baseline is already known (2 `traverse_graph` calls in 60 days). `EntityRead` is live as of `1.103.0`. P1 answers go or no-go from merged PRs. |
| **Spec-to-subject projection in v1** | **Deferred** | The subject file was already in the diff for 144 of 163 specs here and 34 of 49 in `goggles_db`. Test files stay in their own count. |
| **A structured file-to-entity table in v1** | **Deferred** | `GraphifyRescan::PROVENANCE_PATTERN` is already written and read by code. Add a table only if the P1 replay loses real paths to the text. |
| **An Apache Ossie YAML import, a connection to a development database, per-column entities** | **Non-goals** | Schema sources are committed Rails files only. A per-column entity named `id` collides inside one project. |
