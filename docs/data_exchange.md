# Data exchange: graph_mem-sql

GraphMem moves graph data between machines as **graph_mem-sql** scripts (1.94.0). This page is the reference: what it is, how to move a project from a source machine to a target machine, the format, the merge rules, the guards and the limits.

- [What it is and when to use it](#what-it-is-and-when-to-use-it)
- [Source machine to target machine](#source-machine-to-target-machine)
- [What happens after an import](#what-happens-after-an-import)
- [Format reference (graph_mem-sql v3)](#format-reference-graph_mem-sql-v3)
- [Merge rules](#merge-rules)
- [Guards](#guards)
- [Hand runs](#hand-runs)
- [Known limits](#known-limits)
- [The sync endpoint, for scripts](#the-sync-endpoint-for-scripts)

Examples use `<project>` and `SynthPrj` for a Project root, and "source machine" and "target machine" for the two installs.

## What it is and when to use it

A graph_mem-sql script (`.sql`) is one self-contained SQL script: the data in staging tables plus a fixed merge section.

- **Import.** It is merged by key in one transaction: what is missing is added, what is older is updated, nothing is deleted (but a topic label or "fixed by" link that a stronger origin replaces), and either everything commits or nothing does.
- **Carries.** Entity `description` and aliases, every observation with its status (`active`, `obsolete`, `superseded`), perspective, validity, tags, confidence, source and supersede / outdated-by links, and relations with weight, confidence and properties and (format v2, 1.97.0) their lifecycle: status (`active`, `ended`), when and why one ended, its validity and the relation that replaced it. Format v3 (1.101.1) adds the [topic labels](dream_state.md#knowledge-consolidation) of the exported facts and entities, each with its origin (`pass`, `operator` or `agent`), and the "fixed by" links between two exported facts.
- **Use it for** keeping a project in step between two machines, repeatedly, and for restoring an older export over a graph that moved on.
- **Where.** Projects › Exports writes it (the only format), Projects › Imports takes it (the only format), the shell runs it with `graph_mem:export_sql` / `graph_mem:import_sql`, and the sync endpoint returns it ([below](#the-sync-endpoint-for-scripts)).

**The GraphMem JSON export and upload were retired in 1.94.0**, with no deprecation period. An old JSON backup can't be imported from the UI any more: Projects › Imports refuses a `.json` file and points to the SQL export. The JSON import engine remains only for `bin/rails graphify:import` (a Graphify `graph.json`) and `bin/rails rails_ast:import`, which run headless.

## Source machine to target machine

The goal: bring the target machine's `<project>` up to date with the source machine's, or create it there.

1. **Export on the source machine.**
   - In the operator UI: Projects › Exports, tick the Project root, **Export selected**, then **Download** (the file is named after the root, `synthprj.sql`; with several roots `synthprj_plus_2.sql`). Files are deleted after an hour.
   - Or from a shell: `bin/rails graph_mem:export_sql[<project>] OUT=path/to/synthprj.sql`. `OUT` defaults to `tmp/exports/<name>.sql`. Several roots go in one call (`graph_mem:export_sql[SynthPrj,UserPrefs]`); `NESTED=0` leaves Projects nested inside the tree out. A name must be a Project root or a global entity: a member of a project is refused ("export its Project instead").
2. **Move the file** to the target machine (any way you like; it contains your graph's text, so treat it like a backup).
3. **Take a backup on the target machine** (System › Backups › **Run backup now**). An SQL import has no one-click undo.
4. **Preview.** Projects › Imports, upload the `.sql` file. It is validated and run as a dry run; nothing is written. Or `bin/rails graph_mem:import_sql FILE=path/to/synthprj.sql DRY_RUN=1`, which prints the same two tables.
5. **Import.** On the preview, **Execute import**. Or `bin/rails graph_mem:import_sql FILE=path/to/synthprj.sql`. Add `FULL=1` (or tick **Run full maintenance now**) to also run every scheduled job once after the follow-up.
6. **Read the report.** It keeps the counts per table (new, claimed, updated, unchanged, kept local; for labels and links also replaced, and skipped with the reason), the entities matched by alias or claimed from global, the links that were skipped or dropped, and every affected row; the history on Projects › Imports lists the import afterwards.

The target machine must run the same graph_mem or newer, with a database schema at least as new as the script's ([format and schema versions](#format-and-schema-versions)). The preview is a dry run of the merge at upload time; **Execute** validates the stored file again and runs the merge against the graph as it is then, so the report is the record of what was written.

Running the same file twice is safe: the second run reports only "unchanged" and "kept local" (and the labels it skips again).

## What happens after an import

The raw SQL skips the model callbacks, so a job does their work once the import has committed and released the membership lock. `SqlImportFollowUpJob` is queued after every import the app or `graph_mem:import_sql` runs (not after a dry run, and not after a [hand run](#hand-runs)). For the rows the import wrote it:

1. embeds every row without an embedding (the embedding backfill), after a connection check; while another backfill holds the embeddings lock it runs again every minute, up to five times, and the last attempt goes on without the backfill;
2. recomputes trust scores (`ObservationTrustRecompute`, the same service the relation hook and the headless JSON import use);
3. requests keyword paths and queues "Outdated by a fact" for each new source fact, and for each fact that gained the `source-fact` tag;
4. seeds review rows (source `sql_import`): an `entity_merge` for a written entity that shares a name or an alias with another entity of its type in its scope, and a `delete_observation` for a new fact within `import_observation_duplicate_max_distance` of an active fact the entity had before the import ([settings](app_settings_reference.md#imports)). New facts are not compared with each other, so a fresh project import does not propose pairs the source may have reviewed;
5. records the entities it touched, so the stale scan's contradiction pass looks at them too (the imported rows keep the source `updated_at`, which the scan's own filter would miss);
6. starts (or resumes) dream-state compaction, only when step 4 seeded a review row, and runs the review policies for those rows. With **Run full maintenance now** set it starts "Run all scheduled jobs now" with the trigger `sql_import` instead (System › Background jobs shows it); when a run is already going nothing new starts and the report says so.

If the follow-up can't be queued once the import has committed (for example the job queue's database is down), the import still counts as done: its record says `follow_up: failed` with the error, the report shows it, and **Run full maintenance now** starts at once. The scheduled jobs embed the rows and fill their keyword paths; trust scores and review rows come only from the follow-up, so queue it again on the server with `bin/rails runner 'SqlImportFollowUpJob.perform_later("<operation id>")'` (the report shows the command with the id). Only a failure before the commit says "nothing was written"; any later failure names the operation that was written.

Nothing in the job takes the membership lock, so nothing embeds under it. The report page shows each step's outcome in its "After the import" card, with a **Run full maintenance now** button until it has been asked for. When the embedding service is down the card warns how many new facts the near-duplicate check could not compare; on an install without vector columns it says so as a hint.

## Format reference (graph_mem-sql v3)

The closest thing to a reference in the code is the comment block at the top of `lib/graph_mem/sql_exchange/v3/01_preamble.sql`; the fixed sections are the files `01` to `09` next to it, and `SqlExport::Template` (`app/services/sql_export/template.rb`) assembles them. v2 (1.97.0 to 1.101.0) is v1 (1.94.0 to 1.96.x) plus the relation lifecycle, and v3 (1.101.1) is v2 plus the topic labels and the "fixed by" links; see [format and schema versions](#format-and-schema-versions) for what each graph_mem reads.

### Header

The first lines of a script are comments, written by `SqlExport::Writer`. The first is the marker, then `-- key: value` lines (at most ten), ending with the digest:

```
-- graph_mem-sql v3
-- app: 1.101.1
-- schema: 20261224190000
-- exported_at: 2026-12-22T10:00:00Z
-- roots: SynthPrj (Project)
-- counts: entities=84 observations=912 relations=140 refs=3 labels=12 label_assignments=310 fact_resolutions=4
-- embedding_model: nomic-embed-text/768 (informational)
-- sha256: <64 hex digits: the SHA-256 of everything after the header>
```

`app` is the exporting graph_mem version and `schema` its newest migration. The header names no host and no path; control characters are replaced by spaces and `/*` by `/ *`, so a header can never hold an executable comment.

### The script

After the header the file is one body, checked against `sha256`:

| Part | What it holds | Varies |
|---|---|---|
| 1 Preamble (`01_preamble.sql`) | The usage comment, `SET NAMES utf8mb4`, `SET time_zone`, the pinned `sql_mode`, the membership lock, `START TRANSACTION`, `DROP TEMPORARY TABLE IF EXISTS gm_...`, and the `CREATE TEMPORARY TABLE` of every `gm_` table | no |
| Staging `INSERT`s | `INSERT INTO gm_stage_<table> (<columns>) VALUES (...),(...);`, at most 200 rows or 512 KB each, every value quoted by `connection.quote` | **yes, the only part** |
| 2 Guards (`02_guards.sql`) | Structure and value checks, each raising `SQLSTATE '45000'` with a readable message | no |
| 3 Entities (`03_entities.sql`) | Matching by scope and name, the alias fallback, claims, new rows, newer-wins updates | no |
| 4 Observations (`04_observations.sql`) | Matching by SHA-256 of the content, lifecycle links, new rows, updates | no |
| 5 Relations (`05_relations.sql`) | Matching by `(from, to, type)`, the `part_of` move, new rows, updates | no |
| 6 Labels (`06_labels.sql`, v3) | Topic labels matched by key, their assignments and the "fixed by" links: new rows, and those a stronger origin replaces | no |
| 7 Checks (`07_checks.sql`) | After the merge: one `part_of` parent, no cycle, the project of every member, lifecycle columns, source-fact rules | no |
| 8 Record (`08_record.sql`) | The affected rows, the `audit_logs` rows and one completed `import` operation row | no |
| 9 Report (`09_report.sql`) | The two result sets, then `COMMIT` | no |

In v1 and v2 there is no labels part: the checks, the record and the report are `06` to `08`.

Only temporary-table DDL is used, so nothing commits implicitly. An error before `COMMIT` leaves the real tables as they were.

### Staging tables

The variable part may insert into exactly these tables, with exactly these columns, in this order (`SqlExport::Template::COLUMNS`):

| Table | Columns |
|---|---|
| `gm_stage_meta` | `k, v`: `format`, `app`, `schema`, `exported_at`, `roots` (a JSON array of names) |
| `gm_stage_entities` | `sk, root_sk, name, entity_type, aliases, description, created_at, updated_at` |
| `gm_stage_aliases` | `sk, pos, alias`: one row per alias, without blanks or repeats |
| `gm_stage_refs` | `sk, project_name, name, entity_type`: the outside end of an edge that crosses the export's boundary |
| `gm_stage_observations` | `sk, entity_sk, content, confidence, source, valid_from, valid_until, tags, status, obsoleted_at, obsolescence_reason, perspective, superseded_by_sk, outdated_by_sk, created_at, updated_at` |
| `gm_stage_relations` | `sk, from_sk, to_sk, relation_type, weight, confidence, properties, status, ended_at, ended_reason, valid_from, valid_until, superseded_by_sk, created_at, updated_at` (v1: without `status` to `superseded_by_sk`) |
| `gm_stage_labels` (v3) | `sk, label_key, label, label_group`: one row per topic label the assignments use; `label_key` is what a label is looked up by (lowercase, `_` and `-` dropped, the last word singular), `label_group` is `aspect` or `theme` |
| `gm_stage_label_assignments` (v3) | `label_sk, entity_sk, observation_sk, source, created_at`: one row per label on a staged entity or on a staged observation (the other key is NULL); `source` is `pass`, `operator` or `agent` |
| `gm_stage_fact_resolutions` (v3) | `issue_observation_sk, fix_observation_sk, source, created_at`: one row per "fixed by" link, from the fact that reports a problem to the fact that fixes it |

`sk` is a staging key: entities are numbered `1..n`, then references in the same key space; observations, relations and labels have their own. `root_sk` is the staged Project root of a member (`0` for a root or a global entity), so a member's scope is its root. `superseded_by_sk` of a relation is the staging key of the relation that replaced it (an ended `SynthApp depends_on SynthLib` names `SynthApp depends_on SynthParser`); a link to a relation outside the export is written as NULL. Ids are never carried as ids, only as these keys. Timestamps are UTC with microseconds.

Never written: `embedding`, `embedded_at`, keywords, `trust_score`, `project_scope`, `cloud_allowed`, `cloud_root`. They are derived on the target machine, and an imported Project starts with cloud access off. Of the topic labels' tables, the labelling pass's state (`consolidation_facts`, `consolidation_entities`: which facts it answered, and their kinds) and the vocabulary's counts, statuses and decisions (Rename, Merge, Ignore) stay behind too: one machine's model and vocabulary shouldn't decide what another's pass asks.

What an export contains:

- a **Project root**: itself, its members (`ProjectMembership.member_ids`, the entities its `part_of` tree reaches) and, unless `NESTED=0`, the Projects nested in that tree with their own members;
- **its libraries, one hop of `depends_on`** (1.96.0): for each exported Project (the roots, and the nested Projects when they are exported), each target of the Project's own outgoing `depends_on` that is global and not a Project travels as rows, with its own `part_of` subtree, in the global scope (`root_sk` 0). That is where a library sits after Dream State's swap ([dream_state.md](dream_state.md#phase-2-dependency_edges)): before 1.96.0 such a script carried the edge with the library as a reference only, so its facts and children didn't travel and a target without the library skipped the edge. The hop stops there: a library's own `depends_on` (on another library), a member's `depends_on` and the Projects nested under a library stay references, and so does a `depends_on` to a Project or to a member of another project. Nothing in the script names another project through the library: an edge from outside the export into it or its children (another project's `depends_on` it) is not carried, nor one from them out to another project's member or to a Project, and the facts another project's scans wrote onto the library (source `project_scan:<scan>:dependency:<project id>`) stay out. Its own facts and the manual ones travel; an export of the library alone, as a root, carries all of its facts. A library two exported Projects use travels once;
- a **global root** (for example "User Preferences", or a library exported on its own): itself and the global entities its `part_of` tree owns. A library exported alone carries its subtree and every edge into it, so the Projects that depend on it travel as references only;
- every observation of those entities, one per entity and content: when a local entity holds the same text twice, the active copy (else the highest id) is kept and the supersede and outdated-by links of the dropped copies point at it;
- every relation with an end in the set (but those into a library from outside, above), ended ones included: an ended `depends_on` carries its library too, so the history travels with the project. The outside end of a crossing edge travels as a reference (its Project's name, its name and type) and is only looked up on the target;
- **every topic label** on those entities and observations (v3), with its origin, as the source machine reads it (`SqlExport::LabelRows`): a variant as its canonical label (the end of its chain), and an ignored label not at all. A label no exported row carries stays behind, and so do a reference's labels. Where the reading, or a dropped copy of a duplicate fact, makes two assignments one, the strongest origin's travels (operator, then agent, then pass), of two equal ones the earliest;
- **every "fixed by" link** whose two facts are in the export (v3), with its origin and by the same rules.

The hop (1.96.0) needed no change to the template: a script with libraries was a v1 script, and an older v1 importer read it (a library is staged like a global root's entities).

**Which entities can be exported** (the export picker and `GET /data_exchange/root_nodes`, `SqlExport::Roots`): the Projects, then every entity with no outgoing `part_of` edge, each group by name, capped at 500 with a filter by name. Only `part_of` makes an entity a child (1.96.0; an outgoing `depends_on` did too before), since scope follows `part_of` alone: a global library is a root of its own after its swap, also when it `depends_on` another library.

Relation types are written as the source machine canonicalizes them (`MemoryRelation.canonical_relation_type`, followed until stable), except that a variant of `part_of` that SQL does not read as `part_of` (for example `child_of`) keeps its spelling. A learned relation type (Dream State R3-2: an accepted type with a gloss, such as `modifies`) travels as its plain type string: the target folds it and lists it as unmapped until it is accepted or mapped there. Mappings, glosses and the counted verbs (`relation_verbs`) aren't graph tables and don't travel; the format doesn't change.

An inert `source-fact` tag is left out (1.96.0): an active fact whose entity is global and not a Project (a library after its swap, a global root's member) is written without that tag. Outside a project the tag does nothing (the fact is no source fact, and nothing is outdated by it), the model refuses it when such a fact is saved, and the import's checks would refuse the whole script for it. The source keeps the tag; every other tag travels as stored.

### Format and schema versions

A format version is a directory under `lib/graph_mem/sql_exchange/`: `v1` (1.94.0 to 1.96.x), `v2` (1.97.0, the relation lifecycle) and `v3` (1.101.1, topic labels and "fixed by" links). graph_mem writes the newest one and keeps the older directories. Each version declares the newest database schema it supports (`SqlExport::Template::MAX_SCHEMA`; v1's is frozen at `20261124120000`; v2's was `20261201120000` in 1.97.0, `20261204120000` in 1.98.0, the observations' FULLTEXT index, `20261208120100` in Dream State R3-2, whose two migrations touch no graph table (`relation_verbs` and the gloss of `relation_type_mappings`), `20261209120000` in R3-3b, whose `activity_marks` table, the idle trigger's stamps, is no graph table either, `20261221120000` in R4-1a, whose five topic label tables (`topic_labels`, `topic_assignments`, `consolidation_facts`, `consolidation_entities`, `fact_resolutions`) are outside the graph tables (v2 carries no label), and is `20261222120000` since R4-3a, whose `topic_summaries` is no graph table and never travels: the target's own pass writes its summaries. v3 started at `20261221120000` and moved with it). The files of a released version never change: a script carries its version's text and is compared with it.

- **A new format version** comes with a migration that adds, removes or changes a column of `memory_entities`, `memory_observations` or `memory_relations`, and when a script starts carrying another table (v3's three label tables, with no migration).
- **`max_schema` moves**, in every version that still imports (v2 and v3), for any other migration, and for an **index-only migration on a graph table** (an index adds no column a script carries, so it needs no new format: a FULLTEXT index on observations in 1.98.0 moves v2's `max_schema`, and a v2 export made on 1.97 still imports on 1.98). A spec fails until one of the two is done.

The script refuses, rolling everything back, a target whose schema is older than the script's (`schema` in the header), and one newer than its version's `max_schema`; each message names both versions. **The ceiling is the importing app's** (v2 on): the app runs its own copy of the template, with its own `MAX_SCHEMA` for that version, and the validator compares the fixed part byte for byte except for that ceiling (one 14-digit schema version, the same wherever the ceiling appears). So moving `max_schema` doesn't invalidate the scripts exported before the move. A [hand run](#hand-runs) runs the file's own text, with the exporting app's ceiling. v1 keeps its byte-for-byte comparison.

What each graph_mem reads:

- **A v1 script on 1.97.0 or later is refused**, before anything is written, by v1's own guard: "graph_mem-sql v1 supports schemas up to 20261124120000, this database is at schema <the target's>; upgrade graph_mem on the source machine and export again". The Imports page shows it at upload (the preview's dry run reaches the guard), and `graph_mem:import_sql` prints it after "import refused, nothing was written". Upgrade the source machine to 1.97.0 or later and export again.
- **A v2 script on 1.96.x or earlier is refused** by the validator: "graph_mem-sql v2 is not known to this graph_mem (it reads v1)". Upgrade the target machine first.
- **A v2 script on 1.101.1 or later imports as before**, with no labels and no links.
- **A v3 script on 1.101.0 or earlier is refused** by the validator: "graph_mem-sql v3 is not known to this graph_mem (it reads v1, v2)". Upgrade the target machine first.
- Otherwise a script imports while this app still has its version's template directory and the target schema is not past its `max_schema`; the validator refuses a version it doesn't know and names the versions it reads.

### sql_mode

The script sets `sql_mode` to a pinned list:

```
STRICT_TRANS_TABLES,STRICT_ALL_TABLES,ERROR_FOR_DIVISION_BY_ZERO,NO_ZERO_DATE,NO_ZERO_IN_DATE,NO_ENGINE_SUBSTITUTION
```

It never contains `NO_BACKSLASH_ESCAPES`: the writer escapes with backslashes, and the validator reads strings by the same rule. The validator compares the line byte for byte, and the app puts the session's `sql_mode`, time zone and character sets back after the run.

### Lock

The script takes the membership lock (`GET_LOCK` on `graph_mem.project_membership:<database>`, 60 seconds), the one every `part_of` writer takes, so a hand run and the app's own writes serialize. Inside the app the executor holds the same lock itself and the script only checks it.

### The two result sets

The last statements print a summary (`table, action, rows`) and the affected rows (`table, action, id, project, entity, detail, changed`). `changed` is a JSON object `{field: {"from": ..., "to": ...}}`. Actions: `new`, `claimed`, `updated`, `unchanged` (counted, not listed), `kept_local`, `skipped_link` (and `dropped_link` in the list, for an observation's `outdated_by` or a relation's `superseded_by`). For the label tables (v3):

| Table | Actions |
|---|---|
| `topic_labels` | `new` (listed): a theme added to the vocabulary here |
| `topic_assignments` | `new`, `unchanged`; `replaced` (listed, with both origins); `skipped_ignored` (the label is ignored here), `skipped_unknown` (an aspect not known here, or a label whose key the other group has here), `skipped_pass` (a label of the source's pass on a fact or an entity the pass here has answered) |
| `fact_resolutions` | `new`, `unchanged`; `replaced` (listed, with both origins); `skipped_self` (its two facts are one fact here) |

The new and skipped ones are counted, not listed one by one: an export can hold thousands.
 The app shows the same data on the preview and report pages, filterable by table and action, and `graph_mem:import_sql` prints both tables.

### The record

Inside the same transaction, so a rolled-back or dry run leaves none of it:

- `audit_logs`: one row per new or updated row, in the shape `Auditable` writes (a snapshot for a create, the relation lifecycle columns included, and the `{from, to}` fields for an update, an end or a reactivation among them), actor `sql_import`, reason `sql_import:<operation id>`. They show in System › Audit log and in each entity's history, and the old value of an overwritten field stays recoverable. `kept_local` and `skipped_link` are not audit events. A label assignment and a "fixed by" link are created or deleted, never updated: a new one has a `create` row, and a replaced one two, a `delete` with the snapshot of the row it replaces and its own `create`. A new `topic_labels` row has none, as in the app; the list names it.
- `operation_progresses`: one completed `import` row (the existing type) with the counters and `details`: the format, the header fields, the roots, whether it ran outside the app, and the affected rows (capped at 5,000 entries with the full count kept).

## Merge rules

Names compare with the tables' collation (`utf8mb4_general_ci`), as their unique keys do. Observation content compares as the SHA-256 of the text on both sides, so `"abc"` and `"abc "` are two facts.

**Keys.**

| Row | Matched by | New | Matched |
|---|---|---|---|
| Entity | `(scope, name)`: global scope first (Project roots, globals), then members inside their mapped root. Fallback: exactly one same-type entity in that scope whose alias is the incoming name, or whose name is an incoming alias, that no other staged row claims | Inserted with the mapped root as `project_id` and the source timestamps | Aliases are always unioned; `entity_type` and `description` are updated when the incoming row is newer. On an alias match the local name stays and the incoming name becomes an alias |
| Observation | `(entity, SHA-256 of content)`; of several local copies, the active one, then the highest id | Inserted with its status and links | `confidence, source, valid_*, tags, perspective, status, obsoleted_at, obsolescence_reason` and the links, when the incoming row is newer |
| Relation | `(from, to, relation_type)`, ended rows included (one row per edge, active or ended) | Inserted with its status, end, validity and link | `weight, confidence, properties`, `status, ended_at, ended_reason, valid_from, valid_until` and the `superseded_by` link, when newer |
| `part_of` | the entity's existing `part_of` row | Inserted | A different parent on a newer incoming edge moves the existing row (an update of `to_entity_id`, not a delete and an insert) |

**Newer wins.** A row that matches by key but differs is updated only when the incoming `updated_at` is later. Otherwise the local row stays and is reported as `kept_local`. A tie (same `updated_at`, different content) is also `kept_local`. `updated_at` is a content timestamp: the derived writers (embeddings, keywords, trust scores, counters, membership backfill) and the Cloud toggle leave it alone, and a spec pins that.

**Nothing is deleted**, but an assignment or a link that a stronger origin replaces (below). Retiring a fact (obsolete or superseded, with its link), ending or reactivating a relation, and moving a `part_of` parent arrive as updates under the newer-wins rule. A superseded row whose replacement is not in the file is stored as `obsolete`.

**The relation lifecycle (v2).** A relation that stopped being true is kept as history, `ended`, with `ended_at` (when graph_mem learned it), `ended_reason`, and optionally `valid_from` / `valid_until` (when it held in the world) and `superseded_by` (the relation that replaced it). An ended edge travels and matches like an active one, and newer wins on its lifecycle as on its other fields: a newer end on the source ends the target's edge, a newer reactivation reactivates it, and an older one is `kept_local`. A `part_of` is never ended: the guards refuse a staged one and the checks refuse one after the merge, so membership never reads a relation's status.

**Claiming the global namesake.** A project member with no match in its project takes over a global entity (`project_id` NULL) of the same name and type, as the JSON import does, when that entity has no owned `part_of` parent. Newer wins on its content, the incoming `part_of` attaches it, `project_id` becomes the mapped root, and its owned `part_of` subtree is stamped into the project in the same run. The report lists these rows as `claimed`. A reference stub's park edge (a `part_of` with `reference_stub` in its properties) does not own: it is re-pointed to the incoming parent, not deleted. A namesake is **not** claimed, and a copy is inserted with the reason in the report, when:

- it is a Project, or of another type;
- it has an owned `part_of` parent, or several `part_of` edges;
- it is a reference stub that another project also declares (it stays shared);
- another staged entity matched or would claim it;
- a name in its `part_of` subtree is already taken in the project, or the subtree is not global.

**Dropped `outdated_by` links.** `outdated_by` names the source fact that retired a row. The model takes it only on an inactive row, and only pointing at a source fact of the same project. A link that would fail that (an active row, the row itself, a fact not in the file, or a fact that is not a source fact of the same project once the run has written both) is **dropped, not refused**: the row keeps its status, `obsoleted_at` and reason, and the report lists a `dropped_link` with the reason (no audit row, not counted in the summary).

**Dropped `superseded_by` links (v2).** A relation's `superseded_by` is mapped once every relation of the file is (a second pass). The model takes it only on an ended relation, pointing at another relation with the same `from` entity and type. A link on an active row, to the relation itself, to a relation that is not in the file or was skipped here, or to one with another `from` entity or type here is **dropped, not refused**, as for `outdated_by`: the relation keeps its status and end, and the report lists a `dropped_link`. Whether the replacement is still active isn't checked: the model checks that only when a link is written, and this one was written on the source machine. A row whose only difference is the link is updated when the incoming row is newer.

**Topic labels (v3).** Before the merge the app writes the vocabulary's seed (`TopicLabelSeed`) when the script stages a label, so a target whose labelling pass never ran knows the 16 aspects, and recomputes each staged `label_key` from its `label`. Then:

1. A staged label maps onto the label here with its key and group, read as its canonical label when it is a variant here (an alias of an aspect as the aspect); so a name renamed or merged here still finds its label. When that label is **ignored here**, its assignments are skipped.
2. A theme with no such key here is added as a `counting` label (`source: learned`), one row per key, when at least one of its assignments is written. The next labelling pass counts it; under the [cloud rule](dream_state.md#knowledge-consolidation) it is no cloud-safe label until a project allowed to the cloud uses it. An aspect not known here is skipped (the aspects are a closed list), and so is a label whose key belongs to the other group here (a key is unique across both).
3. Each assignment lands on its mapped fact or entity. Of several staged ones that are one label on one row here, the strongest origin's counts.
4. Where that fact or entity carries the label already (its own row, or a variant's), **the stronger origin keeps it**: operator, then agent, then pass. A stronger incoming one replaces the row here; an equal or weaker one leaves it as it is (`unchanged`).
5. A `pass` assignment is skipped on a fact or an entity the pass here has already answered (its state row has `classified_at`; failed attempts alone are no answer). The operator's and the agents' always come in. Until the pass here asks for it, a new fact keeps the source's pass labels; then that pass replaces them.

**"Fixed by" links (v3)** merge by the same rule on their two mapped facts: a new pair is inserted, a pair here already is replaced only by a stronger origin. A link whose two facts are one fact here is skipped.

**Relation types.** In the app, the staged relation types are canonicalized with the target machine's mappings between the staging `INSERT`s and the merge (`SqlExport::Template.relation_type`, which includes the operator's mapping rows). A variant whose canonical twin is staged on the same ends keeps its spelling, and the next relation-type sweep merges it. A [hand run](#hand-runs) skips this step and leaves it to the nightly sweep.

**Cross-boundary links** are made only when the other end already exists on the target machine. An unresolved reference skips that edge and the report lists it (`skipped_link`, with the reason); no stub entity is created. A second `part_of` parent for one entity, an edge into another project and an edge between one entity and itself are skipped the same way.

**Membership.** The script stamps `project_id` itself (new members get their root's id, claimed subtrees are stamped) and checks it before `COMMIT`: a touched entity with two `part_of` parents, a `part_of` cycle, or a member whose project does not match its parent's refuses the import. A `part_of` edge that crosses the export's boundary and would move an entity into another project is skipped (`skipped_link`). Raw SQL skips the model callback that clears cloud access when a Project stops being a root, so the merge never sets `cloud_allowed` or `cloud_root` to anything but off.

**Embeddings.** New and changed rows keep `embedded_at` NULL. A changed `entity_type`, `description` or alias, or a changed observation `source` or `tags`, clears it. The follow-up (or the scheduled backfill) embeds them; nothing embeds inside the import.

**Counters.** `memory_observations_count` is recounted for entities that got new observations.

## Guards

Each guard raises a readable message, rolls everything back and names the field and the row where it can. In the app a refusal shows on the page ("The import was refused and nothing was written: ..."); `graph_mem:import_sql` prints "import refused, nothing was written: ...". See [troubleshooting](troubleshooting.md#problem-an-sql-import-was-refused).

**Before the script runs, the validator** (`SqlImport::Validator`) checks the file, so an uploaded file cannot run SQL of its own:

- a size cap of 50 MB, checked before the file is read (a constant in the validator, not a setting);
- the marker, a known format version, valid UTF-8, no carriage returns (the writer escapes every CR in a string, so a raw one means the line endings were changed), and a header of at most ten lines ending with `sha256`;
- the body's SHA-256 against the header (a changed or cut file fails);
- the fixed part byte for byte against this app's template of that version, the pinned `sql_mode` line included;
- the part between: only `INSERT INTO gm_stage_<known table> (<the template's columns>) VALUES` statements in the writer's exact layout, made of `NULL`, numbers and quoted strings. Executable comments (`/*!`, `/*M!`), comments of any kind outside the fixed sections, a raw quote or line break inside a string and a backslash escape that `connection.quote` doesn't write are refused. This is a whitelist: anything else is "expected ..., found ...", with the line of the data part.

**Structure** (first statements of `02_guards.sql`): the membership lock was obtained; the schema versions (older than the script's, or newer than `max_schema`); every staged member has a staged Project root, and no Project is staged as a member; no key is both an entity and a reference; every observation and relation end is staged; an incoming Project root whose name matches a non-Project entity (a Project on one side, not on the other) is refused with "rename one of them first".

**Values**, since the SQL path skips the models' validations (each message names the field and the staged row):

- a blank name, entity type, content or relation type (blank as Rails reads it, Unicode whitespace included);
- a Project root typed `Project` only under the collation (`project`), because its members' `project_id` must point at a Project;
- an observation status outside `active`, `obsolete`, `superseded` or a perspective outside `world`, `experience`;
- a confidence outside 0..1, a negative weight, a `valid_until` before `valid_from` (an observation's or a relation's);
- a relation status outside `active`, `ended`; an `ended_at` missing on an ended relation or set on an active one, or more than a day ahead of the clock here; an ended relation whose type reads as `part_of` (a `part_of` is never ended);
- tags that are not an array of strings, properties that are not an object, and tags or properties that are not JSON at all;
- a label group outside `aspect`, `theme`; a label that is not 1-40 characters with a letter and no `|`, `,` or `;` (trimmed and squeezed first); a label key that isn't its label's (every word but the last is compared, since SQL can't compute the singular; a one-word key goes unchecked, and the app recomputes them all);
- an assignment whose label, entity or observation isn't staged (a reference's key included), or with both or neither of the two keys; a "fixed by" link with a fact missing, not staged, or twice the same; an origin outside `pass`, `operator`, `agent` on either;
- after the merge, on a new row or a changed field as the model applies it: an observation whose lifecycle columns disagree (status, `obsoleted_at`, supersede links), or an active source fact outside a project.

**Timestamps:** a staged `created_at` or `updated_at` (the `created_at` of an assignment or a link too) more than a day ahead of the target machine's UTC clock is refused, because it would win every newer-wins comparison until that date. The day allows for clock skew.

**After the merge**, `07_checks.sql` (membership, above, the lifecycle rules, and no ended `part_of`).

A value that passes the validator's grammar but that MariaDB rejects (a number like `1e999`) fails its statement and rolls the run back as well.

## Hand runs

You can run a script with the `mariadb` client:

```bash
mariadb --table <database> < synthprj.sql > import.log
```

The data result is the same, and `import.log` keeps both result tables. The preamble's comment says the same. Rules:

- **Only on a file you exported yourself.** A hand run skips the validator, so it would run whatever the file holds.
- **Never with `--force`.** The client would keep going past a failed statement and commit a partial merge.
- Take a backup first, as for any import.

What a hand run skips, compared with the app:

- the validator (above) and the dry-run preview;
- the relation-type canonicalization: staged types go in as the source machine wrote them, and the next relation-type sweep normalizes them (dream state runs it nightly; `bin/rails graph_mem:canonicalize_relations`);
- the two label steps (v3): the vocabulary's seed, so on a target whose labelling pass never ran the aspects are unknown and their assignments are skipped (the report counts them as `skipped_unknown`); and the key recompute, so the file's keys are taken as the source machine derived them;
- the follow-up job: trust scores, keyword paths, "Outdated by a fact", the review rows, the contradiction hook and the compaction start. Embeddings, counters and keywords come later from the garbage collector, the embedding backfill and the keywords job of the scheduled run. To get them done at once, press **Run all scheduled jobs now** on System › Background jobs.

The script still stamps and checks membership, runs every guard, and writes the audit rows and an `import` operation row; that row is labelled "graph_mem-sql script run outside the app" in the history. It uses the lock name the app uses, so a hand run and the app's writes serialize.

## Known limits

- **Deletions and merges done on the source machine are not replayed.** A merged-away entity stays on the target machine and is caught as an alias collision (a review row) or by compaction.
- **An entity moved to a different project on the source machine** is inserted in the new project; the old copy stays and is left to compaction and review.
- **A target that hasn't swapped a library yet** (1.96.0). A Project's script carries its swapped library as a global entity. On a target where the library is still `part_of` the Project, the merge doesn't match the member (it matches a global row in the global scope only), so it adds a global copy of the library and of its children next to the member, with `Project depends_on` the copy. Nothing is refused, and membership stays consistent. The target's dream state then queues the member's swap, which is refused (the copy holds the name) and queues the merges: the copy into the member, and each of the copy's children into the member's child of the same name and type. Apply the child merges, then the library merge, then the swap: one global library remains, with one set of children, and identical facts sit twice on it until dream state's dedupe removes them. The clean path is to swap on the target first (run dream state there and apply the swaps), then import. A name of the copy's subtree that an unrelated entity of the project holds still refuses the library merge, naming it: rename one of the two.
- **A label or link removed on the target comes back** with the next import of a file that carries it, as a deleted fact does; Ignore the label on the Topic vocabulary page to keep it out. One removed on the source machine stays on the target.
- **Observations match on exact content.** When the source machine edits a fact's text, the target machine gets a new row and the old one stays active. The follow-up's near-duplicate check or compaction review catches it.
- **No one-click undo.** An SQL import writes no `ChangeSet`, so System › Activity has nothing to undo; take a backup first. The audit rows hold the old and new value of every updated field, so single fields can be put back by hand, and the snapshot of every assignment or link a stronger origin replaced.
- **The near-duplicate check needs embeddings.** It reads stored vectors, so it is skipped for facts that could not be embedded (the report says how many) and on an install without vector columns.
- **Format changes.** A migration that adds or changes a column of the three graph tables adds a format version (an index-only one doesn't), and so does carrying another table; an older script keeps importing while its version is still in the app and the target schema is within its `max_schema`. v1 scripts are refused from 1.97.0 on: export again from an upgraded source machine ([format and schema versions](#format-and-schema-versions)).
- **No MCP tool.** Export and import are operator and shell features; the three MCP profiles and their tool counts are unchanged.

## The sync endpoint, for scripts

`GET /data_exchange/export?ids[]=<id>[&format=sql]` returns the roots as one graph_mem-sql script, directly (no background job):

| `format` | Response |
|---|---|
| omitted, or `sql` | a graph_mem-sql script (`application/sql`, an attachment named `graph_mem_export_<time>.sql`) |
| `json` | 400: "The JSON export was retired in 1.94.0 …" |
| anything else | 400 |

`ids[]` are entity ids. A request with none answers 422, and so does an unknown id or a member of a project, with the reason (export its Project instead). Authentication is unchanged (the operator sign-in, like the other Data Exchange endpoints).

Before 1.94.0 this endpoint returned the GraphMem JSON tree by default. A script that calls it without `format` now gets the SQL script, so point its reader at the SQL format (or at `graph_mem:import_sql`).
