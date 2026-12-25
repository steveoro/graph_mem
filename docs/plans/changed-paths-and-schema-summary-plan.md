# Plan: changed-paths notes and a Rails schema summary

> **Status (2026-12-25):** agreed. Steve signed off decisions 1–6 below. Grounded on `main` at `1.104.0`
> (`b221134e`), after [`ranking-undo-and-ui-plan.md`](done/ranking-undo-and-ui-plan.md) shipped `EntityRead`
> (#271), newest-first ranking (#270), undoable entity deletes (#269), dark mode (#273), and saved searches /
> command palette (#274). This file replaces the two parked brainstorms this pull request opened with.
>
> Nothing is scheduled until the P1 offline checks pass. Each track has its own gate. A track that fails its
> gate stops, and the other continues.

## Context

Two low-priority ideas were debated on PR #268 (2026-12-23 and 2026-12-24):

1. **Structural impact after an edit:** given an edited class or a PR's changed file list, surface downstream code and
   prior `experience` / `rule` / `issue` / `fix` notes.
2. **A Rails schema view beside the code map:** parse committed `structure.sql` / `schema.rb` files offline and compare
   what the database enforces against what the Rails models declare.

Two review rounds narrowed both tracks:

- **What survived:** (1) a small **changed-paths → notes** lookup (formerly Slice B) that needs neither a graph walk
  nor new edges, and (2) a small **schema summary + rare mismatches + delta** writer (formerly Option C) on a declared
  schema-owner project, with no `DatabaseTable` entities and no column lists on models.
- **What was dropped or parked:** Rails layer-direction checks (Slice C) are dropped; reference-edge impact walks
  (Slice A) and full schema trees (Options A and B) stay parked; months-of-telemetry PRs are replaced by fast offline
  checks.
- **Why one PR train:** both surviving cuts are small (5 slices, P1–P5), share the Rails scan subsystem
  (`ProjectScanner`, `ProjectScanJob`, `RailsAstExtractor`, `OperationProgress`), and have independent go/no-go gates
  in P1.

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
- **Read tracking:** extend `GetEntitiesTool#entity_reads` so a `paths` call reports the matched ids as `returned`,
  not `opened`. `opened` is an entity the caller asked for by id (`app/models/entity_read.rb`). A path list did not.
  Do not call `EntityRead.record` from the tool body. `ApplicationTool#record_entity_reads` already does, and a
  second call would count the ids twice.
- **MCP surface (decision 2):** `paths` stays on `get_entities`. No new tool, and no move onto `search`. Today
  `get_entities` requires `entity_ids` and has no `project_id` (`app/tools/get_entities_tool.rb`). The combinations:
  - `paths` absent: `entity_ids` required, as today. `project_id` is rejected.
  - `paths` present: `project_id` required, `entity_ids` absent. Both together, or neither id nor path, is
    `GraphMem::InvalidArgumentsError`.
  - `project_id` is the Project root to resolve. It does not change the caller's `AgentContext`.
  Profile counts stay 12 / 9 / 22 (`docs/mcp_tools.md`). The `tools/list` snapshot changes the schema: `entity_ids`
  is no longer unconditionally required, and `paths` and `project_id` are added.

---

## Track 2 — Rails schema summary, rare mismatches, and deltas (Small Option C)

### Goal

Parse committed Rails schema dumps offline and store only what the dump file does not already say: a compact schema
summary on the owning project, tables with no model, migration-version lag across projects that share a schema, rare
model/schema contradictions, and rescan deltas on the noisy legacy checks.

### Design (P3–P5, gated by G2)

- **No `DatabaseTable` entities, no `DatabaseView` vocabulary change, no `maps_to` or `references` edges, and no
  column, index, or foreign-key lists on models.** Those lists copy a file the agent can open, go stale between scans,
  and add long similar text to search and to embeddings. `DatabaseSchema` is already a vocabulary alias
  (`app/lib/graph_vocabulary.rb`).
- **Dump discovery (P4):**
  - Search order: `schema_path` on the project when it is set, otherwise `db/`, then `spec/dummy/db/`, then
    `test/dummy/db/`.
  - Inside the chosen directory, read both `structure.sql` and `schema.rb` when both exist. The winner is the file
    with the newer schema timestamp (decision 5). The other file is not merged in.
  - Canonicalize before any body comparison: strip dump noise (`AUTO_INCREMENT`, charset and collation defaults, dump
    header versions) and keep columns, nullability, defaults, indexes, and foreign keys.
  - **Compare `schema_migrations` version sets first**, across projects that share an owner, and only when both
    winning dumps are `structure.sql`. `schema.rb` stores the latest version, not the set. If either side is
    `schema.rb`, compare latest timestamps only, and do not skip a body diff on the claim that the sets differ.
    When both sets are known and they differ, report one fact ("this dump is N migrations behind the schema owner")
    and do not diff table bodies. Diff table bodies only when both sets are known and equal.
- **Schema timestamp, when both dumps exist in one directory (decision 5):**
  1. **Migration timestamp.** From `structure.sql`, the greatest 14-digit version in the `schema_migrations` insert
     (`YYYYMMDDHHMMSS`). From `schema.rb`, the `version:` argument of `ActiveRecord::Schema.define` or
     `ActiveRecord::Schema[<rails>].define`, with underscores removed, as the same 14-digit integer.
  2. **The greater migration timestamp wins.** The summary records one discrepancy fact: both paths, both timestamps,
     which file won, and that the bodies were not merged.
  3. **A migration timestamp is never compared with a git time.** If only one file has a parseable version, that file
     wins, and the fact says the other file had no version.
  4. **Git fallback, only when neither file has a version.** Each side's time is `git log -1 --format=%ct -- <path>`
     in the scan root (committer time, seconds). The newer file wins. If git cannot name a file, that side has no
     time.
  5. **Equal migration timestamps and different canonical bodies.** That is drift at one version, not a race. Keep
     `structure.sql`, because it retains constructs `schema.rb` drops (views, generated columns), and say so in the
     discrepancy fact.
  6. **Equal timestamps and equal canonical bodies.** No discrepancy fact.
- **ActiveRecord-faithful model ↔ table matching (P3):**
  - In `RailsAstExtractor`, Rails projects only: read `self.table_name`, `self.abstract_class = true`,
    `primary_abstract_class` (this repository's `ApplicationRecord` uses it), `optional:` on `belongs_to`, and an
    explicit `foreign_key:`.
  - `table_name_prefix` is usually `def self.table_name_prefix` on the engine module. `Prism::DefNode` does not walk
    method bodies, so a class-body DSL read misses it. P3 reads that one method, and no other method body.
  - A file under `app/models/` is a model for this match only when its superclass chain reaches `ApplicationRecord`
    or `ActiveRecord::Base`, within `Roles::MAX_CHAIN`. A PORO is not given a table. This does not retype the stored
    entity. `ProjectScanner::SkeletonWriter#retype?` replaces a stored `Class` or `Module` only, so a PORO already
    stored as `Model` stays `Model`.
  - An STI subclass uses its parent's table.
  - Walk `belongs_to` on abstract superclasses and on modules brought in by `include` before calling an `*_id` column
    unmatched. The column is `foreign_key:` when that option is set, otherwise the Rails default. Polymorphic
    `belongs_to` stays excluded.
- **Schema owner (P5, decision 4).** A setting `schema_owner` on the Project root, stored as a nullable
  `schema_owner_project_id` (another Project root's id). No `Data` Project.
  - **Null (the default):** this project owns the dump the search finds. The `DatabaseSchema` summary is written here.
    An engine that owns the schema leaves the setting null.
  - **Another Project root's id:** this project is a host. The id must be a Project root, not this project, and not a
    project that points on. A cycle, a self-id, or a missing owner is a validation error and the scan writes nothing
    for schema. Write one fact that points at the owner's `DatabaseSchema` summary, plus a migration-lag fact when
    this project's dump is behind. Do not write a second summary. If the owner has no summary yet, the host scan
    writes the pointer with `owner_summary: "absent"` and does not invent the lag. The next scan of either side
    recomputes the lag from the two stored version sets.
  - Never infer the owner from `db/migrate/`. `goggles_main` has that directory and does not own the models.
  - Optional `schema_path` is a file or a directory, relative to the scan root. A file is that dump. A directory
    replaces the search directory for that project. An absolute path is rejected.
  - The summary, written only on the owner, holds: the file that won, table count, view count, migration version
    count and latest timestamp, tables without a model, and the baseline counts for the noisy checks (`*_id` without
    a foreign key; required `belongs_to` on a nullable column). A view that has a model gets a `kind: view` fact.
    A view with no model stays in the summary.
- **Rare mismatches and noisy-check deltas (P5):**
  - **Per-model fact, rare:** optional `belongs_to` on a `NOT NULL` column, or `belongs_to` whose column is absent.
  - **Noisy checks are a delta.** Each finding has a signature `(table, column, association, check_kind)`. The full
    signature set is stored on the `DatabaseSchema` entity (`source: "rails_schema"`), not only in `OperationProgress`,
    which is pruned. The first scan writes that set and the baseline counts, and it does not emit `first_seen`. A
    later scan classifies each signature `still_present` or, if it disappeared, `newly_fixed`, and a signature that
    was not in the stored set is `first_seen`. Agent-facing `first_seen` and `newly_fixed` facts are obsoleted on the
    following scan. The summary keeps the baseline counts.
- **Writer isolation:** tag schema facts `source: "rails_schema"`, distinct from `"rails_code_map"` and from the
  `project_scan:` prefix, so `ProjectScanner::SkeletonWriter` does not diff or retire them. A SQL parse error does
  not mark the Ruby code map incomplete.

---

## PR train and gates

| Slice | Content | Gate / dependency |
|---|---|---|
| **P1** | On scan completion, persist `code_map_complete`, `code_map_unreadable_files`, and `git_head` (`git rev-parse HEAD`) on `OperationProgress`. Read-only PR-replay script (Track 1) and read-only schema-audit script (Track 2). | None. No MCP change and no migration. Runs **G1** and **G2**. |
| **P2** | Changed-paths lookup on `get_entities` (`paths`): `Defined at`, obsolete facts, view-folder fallback, test-file bucket, scan provenance, `entity_reads`. | **G1:** offline replay of 50–100 merged PRs. A stratified hand-read of 20 clears **at least 5 of 20** (decision 1). |
| **P3** | `RailsAstExtractor` ActiveRecord metadata: `table_name`, `abstract_class`, `table_name_prefix`, PORO filter, `belongs_to` `optional:`, superclass and concern propagation. | **G2:** the read-only schema audit on this repository and on `goggles_db` (plus the host-lag check) shows a signal worth keeping. |
| **P4** | Offline `structure.sql` / `schema.rb` parser, canonicalizer, dump search order, schema-timestamp winner, and `schema_migrations` version-first comparator. | **G2.** Independent of P3. |
| **P5** | `schema_owner` setting, `rails_schema` writer, `DatabaseSchema` summary, rare per-model facts, delta signatures, host pointer. | **G2**, and P3, and P4. |

### G1 replay protocol (run in P1)

Production is not a place to run this. The relation-discovery plan recorded "Project scans ever run: 0" on
2026-12-02, and 509 entities on 2026-12-04; the ranking plan recorded 497 on 2026-12-23. A code map of this
repository is hundreds of entities. G1 runs on a scanned copy, the way the relation-discovery kickoff did, and
remeasures `tree_walk` on that copy before anyone treats the scan as cheap. Confirm with
`MemoryObservation.active.where(source: "rails_code_map").count` before using a graph that might already have one.

1. Take the last 50–100 merged PRs on a public repository (this repository and/or `goggles_db`) whose copy has been scanned.
2. Split **feature/fix** PRs from **docs/dependency** PRs.
3. Resolve changed paths with P2's rules: view-folder fallback, obsolete `Defined at` for deletes and renames, test
   files counted apart, and entities deleted or merged since counted apart.
4. Keep the **notes** as they stood when the PR opened: `created_at` before `pr_opened_at`, and `obsoleted_at` null
   or after `pr_opened_at`. Do not apply that cutoff to `Defined at` rows. The resolution uses the copy's scan.
5. The control is `get_context` plus one `search` on the PR title.
6. Hand-read a stratified sample of 20 PRs. A hit is a `rule`, `issue`, `fix`, or `experience` note that the path
   lookup showed, the control did not, and that would have helped the PR. Also record irrelevant notes shown per
   useful note.
7. **Go bar (decision 1):** at least 5 of the 20 PRs have one extra useful note, at an acceptable noise ratio. The
   ratio is recorded in the P1 write-up before P2 starts. It is not raised or lowered after the sample is read.

`git_head` on the scan (decision 3) is the hex id of `HEAD` at scan time. The replay prints it next to each PR's
base commit. It does not, by itself, turn a miss into "different commit": the worktree may have been dirty, and
decision 3 does not store that. A null `git_head` does not fail the replay.

---

## Approval items

| Item | What | Slice |
|---|---|---|
| A1 | `OperationProgress` details store `code_map_complete`, `code_map_unreadable_files`, and `git_head` (40 hex characters, or null) | P1 |
| A2 | Optional `paths` on `get_entities`, mutually exclusive with `entity_ids`, and `project_id` required with `paths`. Tool counts stay 12 / 9 / 22. The `tools/list` snapshot changes that schema | P2 |
| A3 | Nullable `schema_owner_project_id` and optional `schema_path` on Project roots. Null means this project owns its dump | P5 |
| A4 | Observations with `source: "rails_schema"`, and one `DatabaseSchema` entity on each owning Project, written during the scan | P5 |

No new gem. `prism` is already in the bundle. SQL parsing reads the committed file and does not connect to a database.
Nothing touches the MCP lockdown, the anonymizer, or the cloud gate.

---

## Agreed decisions (2026-12-25)

1. **Scope and the G1 bar.** Slice C (layer checks) is dropped. Slice A (the impact walk) and Schema Options A and B
   stay parked. G1 passes when at least 5 of 20 hand-read PRs show a useful note beyond `get_context` plus one
   `search` on the PR title, using the point-in-time fact filter above.
2. **Track 1 MCP surface (P2).** `paths` is an optional mode of `get_entities`. There is no `get_path_notes` tool.
   Profile counts stay 12 / 9 / 22.
3. **Git provenance on scans (P1).** A completed scan stores `git rev-parse HEAD` (the hex id only) beside
   `code_map_complete` and `code_map_unreadable_files`. Dirty state and branch name are not stored. When the scan
   root is not a git checkout, or the command fails, `git_head` is null.
4. **Schema ownership (P5).** `schema_owner` is a setting on the Project root (`schema_owner_project_id`, null or
   another Project root's id). There is no `Data` Project.
5. **Dual-dump conflict (P4).** When `structure.sql` and `schema.rb` both exist and disagree, the newer schema
   timestamp wins, by the rules in Track 2. The discrepancy is one fact on the summary (both files, both timestamps,
   which won). Bodies are not merged.
6. **Publishing.** This plan lives on PR #268, rebased onto `main` at `1.104.0` (`b221134e`). The two brainstorm
   files are removed. [`further_development_ideas.md`](ideas/further_development_ideas.md) points here.

## Proposed on 2026-12-25, not adopted

These reopen signed decisions. They are not in the slices above.

- **`paths` on `search` instead of `get_entities`.** `search` already has optional `query`, `project_id`, `kinds`,
  and `perspective`, and it records `returned`. Decision 2 stays: `paths` is on `get_entities`, with the combinations
  in Track 1.
- **Configured `schema_format` instead of the timestamp winner.** This repository sets
  `config.active_record.schema_format = :sql` in `config/application.rb`. Where that is `:sql` and `structure.sql` is
  also the newer file, decision 5 picks the same file. Decision 5 stays the timestamp rule. Rails 8.1 can set
  `schema_format` per database in `database.yml`; a later change would have to follow the primary database.
- **Stop P3–P5.** A review audit reported 0 rare mismatches in this repository and 3 optional-on-`NOT NULL`
  associations in `goggles_db` (the `parent_import_key` cases, possibly deliberate), 0 missing columns, and one
  missing-foreign-key change across 24 dump commits. It also reported `goggles_api` still two migrations behind at
  `8ad76cf`. Those counts were not re-run here. P3–P5 stay in the train until that audit is accepted as G2 failing.
- **Notes that name a class, scored apart from notes held on the entity.** The relation-discovery plan's top types
  on 2026-12-02 were Task 95, Issue 82, PossibleSolution 72, and 13 File plus 12 CodeItem. A fact that mentions
  `SearchFilter` may sit on an Issue. That lookup is not P2. If it is tried, it is a separate column in the G1
  sample, and a one-word constant is not a match.
- **G1 cutoff at the branch's base commit, not at PR open.** Decision 1 stays `pr_opened_at`. Of the last 50 merged
  PRs, the review counted 13 that touch no existing code file or view folder. The sample of 20 is drawn from PRs
  that touch at least one, and the write-up reports the share that don't. That sampling rule does not change the bar.
- **A noise ceiling of 4 irrelevant notes per useful note, and a G2 bar of 5 mismatches the owner would fix.** The
  ceiling has to be chosen before anyone reads a note. The number 4 is not agreed. Decision 1 stays at least 5 of 20.
  G2 stays "a signal worth keeping" until a number is signed.

---

## Checks

- Every slice: `bundle update` at PR start (per [`further_development_ideas.md`](ideas/further_development_ideas.md)),
  synthetic-data specs that fail on the old code, the full RSpec suite, RuboCop, Brakeman, and MCP `tools/list`
  snapshots where a tool schema changes.
- **P1:** `OperationProgress` stores `code_map_complete`, `code_map_unreadable_files`, and `git_head` on a complete
  scan and on a capped scan; `git_head` is null when the root is not a git checkout. The replay and audit scripts are
  read-only and are not part of CI.
- **P2:** exact `Defined at`, a line that only moved, obsolete `Defined at` for a delete and a rename with
  `previous_filename`, a view template resolving to its folder, a layout match, test files absent from
  `unmatched_paths`, a path outside the scan root in `out_of_scope`, an incomplete map reported as
  `coverage: "incomplete"`, `entity_ids` together with `paths` rejected, and `GetEntitiesTool#entity_reads`
  returning the matched ids as `returned` with no second `EntityRead.record` call. The response names `finished_at`.
- **P3:** synthetic Rails fixtures for `self.table_name`, `primary_abstract_class`, `def self.table_name_prefix`,
  an explicit `foreign_key:`, STI, `belongs_to` on an abstract superclass, `belongs_to` brought in by `include`,
  `optional: true` and `optional: false`, a polymorphic association skipped, and a PORO under `app/models/` that is
  not matched to a table and is not retyped when it was already stored as `Model`.
- **P4:** fixtures for MariaDB/MySQL and PostgreSQL `structure.sql`, and for `schema.rb`. Canonicalization strips
  `AUTO_INCREMENT` and charset and keeps a real column difference. A version-set lag skips the body diff only when
  both dumps are SQL. A `schema.rb` side compares latest timestamps only. Search order is `schema_path`, then `db/`,
  `spec/dummy/db/`, `test/dummy/db/`. Dual-dump cases: a newer migration timestamp wins; a file with no version loses
  to a file that has one; with no versions, the newer git committer time wins; equal timestamps and different bodies
  keep `structure.sql`; equal bodies write no discrepancy fact.
- **P5:** `ProjectScanner::SkeletonWriter` does not touch `source: "rails_schema"`. A SQL parse failure does not
  retire code-map facts. A host writes a pointer and, once both version sets exist, a lag fact, not a second summary.
  A self-id, a cycle, and an absolute `schema_path` are rejected. The first scan writes the signature set and no
  `first_seen`. The next scan covers `still_present`, `newly_fixed`, and `first_seen`, and obsoletes the previous
  agent-facing delta facts.

---

## Explicitly dropped or parked

| Idea | Disposition | Why |
|---|---|---|
| **Slice C — Rails layer-direction checks** | **Dropped** | A model referencing a controller had 0 hits in `goggles_db` and in this repository. Model → service (13 hits here) is ordinary Rails. A layer rule belongs in a linter on the live source, not in a review queue. |
| **Slice A — impact walk and `references_constant` edges** | **Parked** | Today's edges reach 0 non-model dependents across 93 models in `goggles_db` and 28 here. Constant references at depth 3 reached 169 of 473 files here. Production `traverse_graph` was 2 calls in 60 days. If it is ever built: depth 1 by default and 2 at most, a count per role before the list, the relation named `references_constant` (not `calls` or `depends_on`), `part_of` as grouping after the walk, a rank before the entity cap, and code dependency (incoming, every type) kept separate from data dependency (incoming `belongs_to` plus outgoing `has_many` / `has_one`). |
| **Schema Option A — a `DatabaseTable` tree under the code Project** | **Parked** | A hundred table entities per project land in the 1,000-entity subtree and in the Apps drawing, and they grow dream-state `tree_walk`. A table named like a model collides on the case-insensitive unique name. Option C can grow into A later. The reverse is a migration. |
| **Schema Option B — a sibling `Data` Project** | **Parked** | Decision 4. `set_context` holds one project, so search and summarize would split, and `TopicLabels::Effective` does not cross `maps_to`. A `schema_owner` setting covers `goggles_db`, `goggles_main`, and `goggles_api` without a second root. |
| **Column, index, and foreign-key lists on models** | **Dropped** | They copy a file the agent can open, go stale between scans, and add long repeated text to search and to embeddings. |
| **A months-long telemetry PR, including a stdio session id** | **Dropped** | Telemetry shows what agents ask of tools that exist. The baseline is already known (2 `traverse_graph` calls in 60 days). `EntityRead` is live as of `1.103.0`. P1 answers go or no-go from merged PRs. |
| **Spec-to-subject projection in v1** | **Deferred** | The subject file was already in the diff for 144 of 163 specs here and 34 of 49 in `goggles_db`. Test files stay in their own count. |
| **A structured file-to-entity table in v1** | **Deferred** | `GraphifyRescan::PROVENANCE_PATTERN` is already written and read by code. Add a table only if the P1 replay loses real paths to the text. |
| **An Apache Ossie YAML import, a connection to a development database, per-column entities** | **Non-goals** | Schema sources are committed Rails files only. A per-column entity named `id` collides inside one project. |
