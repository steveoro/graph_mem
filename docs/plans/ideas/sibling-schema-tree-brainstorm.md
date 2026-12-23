# Brainstorm: a schema tree beside the code map

> Status: parked, low priority, unscheduled. Written for review on `main` at `d73d9175` (after R4,
> 1.102.0). This file proposes nothing to ingest yet. It records how a database schema could sit
> next to the Rails code map, which of three shapes fits the caps we already have, and which
> counters a small follow-up PR should collect before any of them is built.
>
> An Apache Ossie YAML import is out of this track. So is any probe that connects to a development
> database. The only schema sources in scope are the files a Rails app already commits
> (`db/structure.sql`, `db/schema.rb`). A prototype, if we want one, reads a public repository's
> schema file and prints counts.

## Core bet

`RailsCodeMap` records what the Ruby source proves: associations (`belongs_to`, `has_many`,
`has_one`, and `has_and_belongs_to_many` stored as `has_many`), inheritance, mixins, routes, and
which controller or mailer renders a view. It does not record validations, `optional:` on
`belongs_to`, `self.table_name`, or what the database enforces. Those diverge in ordinary Rails
apps:

- An `*_id` column with no foreign key.
- A `belongs_to` that is required in Ruby on a column that is nullable, or the reverse.
- A legacy join table, or a `has_and_belongs_to_many` table, with no model.
- A SQL view with no model.
- A column the database still has and the model no longer mentions.

R4 added the aspect `"data model"` and the themes `"schema"` and `"migration"` (`TopicLabelSeed`).
Those are labels a pass or an agent can stick on a fact. They are not a schema ingest. Nothing on
`main` parses `db/structure.sql` or `db/schema.rb`.

Synthetic stand-in: SynthApp. `LineItem belongs_to :order` (required; Rails' default), while
`db/structure.sql` has `line_items.order_id` nullable and with no `FOREIGN KEY`. `Order has_many
:line_items`. `Invoice` is the same shape. `orders_coupons` is a HABTM join table with no model.
`invoice_totals` is a SQL view. `Billing::ChargeService` is application code and is not part of
the schema. Public stand-in for a shared database behind several engines: `goggles_db`.

## What `main` already does

Verified on `main` at `d73d9175`. Re-check before any implementation PR.

### Types and names

`GraphVocabulary::ENTITY_TYPE_MAPPINGS` includes `DatabaseSchema` (variants `databaseschema`,
`database_schema`, `schema`, `db_schema`) and `DatabaseTable` (`databasetable`, `database_table`,
`table`, `db_table`). It has no `DatabaseView`. A type the vocabulary does not know is stored as
given: `EntityTypeMapping.canonicalize` returns nil, and `MemoryEntity` only replaces the type
when the canonical form is present. Adding `DatabaseView` the way the Rails roles were added
(appended at the end of `ENTITY_TYPE_MAPPINGS`, so published type lists grow at the end) is a
vocabulary change. Using the novel string without that change also works; it just never
canonicalizes from `view` or `database_view`.

There is no `maps_to` or `references` relation type. `GraphVocabulary::RELATION_TYPE_MAPPINGS`
and `EXTRA_RELATION_TYPES` stop at `belongs_to`, `has_many`, `has_one`, `migrated_by`, and the
other code and knowledge edges. A novel relation type is kept as a literal (the same pattern as
entity types). `references` would not become `belongs_to` unless we mapped it, and mapping it
would be wrong: a foreign key and an association are the two sides this whole bet is about.

Names are unique per project. `MemoryEntity` validates `name` uniqueness scoped to `project_id`,
case-insensitive. The table enforces `UNIQUE(project_scope, name)` on
`project_scope GENERATED ALWAYS AS (coalesce(project_id, 0))`. Two projects may each have an
`orders` entity. One project may not have two, and `orders` collides with `Orders` inside that
project. An entity with `project_id` NULL shares the global scope (`project_scope` 0) with every
other global name. Schema entities need a project id or they fight the global namespace.
`project_id` itself must point at a `Project` root (`MemoryEntity#project_is_project_type`).

A column named `id`, stored as its own entity under one project, collides across every table.
That is the practical reason to keep columns as facts on a table entity.

### Topics, search, caps

`TopicLabelSeed::ASPECTS` includes `"data model"`. `THEMES` includes `"schema"` and `"migration"`,
with aliases `db schema`, `database schema`, `db migration`, `database migration`.
`TopicLabels::Effective` inherits labels down active `part_of` at read time: a label on a parent
applies to descendants, nearest carrier wins, and a variant is read as its canonical label. A
`DatabaseSchema` placed `part_of` a Project inherits that Project's labels. It does not inherit a
`"schema"` label unless someone assigns one. Search does not infer the label from the entity type.

`SearchFilter` accepts `subtree_entity_id`, `topics`, and `entity_types` (1 to
`MAX_ENTITY_TYPES` 20). A subtree is `ProjectSubtree.resolve(id, active_only: true)` with
`DEFAULT_MAX_ENTITIES` 1,000, root included. Past that, `retrieval.filters.subtree_truncated` is
true and the id list is partial. The walk is active `part_of` children only
(`from_entity` `part_of` `to_entity` = parent).

That 1,000 cap is not the context cap. `GraphMemContext#scoped_entity_scope` loads every entity
with `project_id` equal to the active project, plus the root, and returns `truncated: false`.
`scope_truncated` on `get_context` and on search diagnostics is always false; `scope_max_entities`
is always null (`docs/mcp_tools.md` says the same). The MCP Apps "Context project" drawing is a
third walk: `loadProject` in `lib/graph_mem/mcp_apps/view/loader.js` calls `traverse_graph` with
`direction: "incoming"`, `relation_types: ["part_of"]`, `max_depth: 5`, and `max_entities`
`LOAD.projectCap` (1,000, also `GraphTraversalService::MAX_ENTITIES`). Dream-state walks are
uncapped and get slower as the member count grows (`docs/plans/ideas/further_development_ideas.md`
already notes `tree_walk` cost).

`RailsCodeMap::MAX_ENTRIES` is 2,000 and `MAX_FILES` is 3,000, for Ruby entries only. Schema
entities are not code-map entries unless we force them through `SkeletonWriter`. An incomplete
code map (`complete?` false) retires nothing; mixing schema rows into that cap would couple a SQL
parse failure to code-map retirement. Keep them apart.

`set_context` stores one `agent_contexts.current_project_id`. The tool does not check that the id
is a `Project`, but the scope lookup treats it as a root: members are `WHERE project_id = ?`.
`search` boosts that set and still returns other projects, ranked lower. `summarize` with
`scope: context` hard-filters to it. `traverse_graph` has no project filter; it walks active
relations wherever they point, including across projects (`MemoryRelation` has no project check).

### What the code map will not tell a schema diff

`RailsAstExtractor::ASSOCIATION_RELATIONS` maps `has_and_belongs_to_many` to `has_many`.
`emit_association` records `foreign_key`, `through`, and `source` on the in-memory edge when the
Ruby writes those options, skips polymorphic associations, and does not read `optional:` or
`self.table_name`. `SkeletonWriter` persists `properties: { source: "rails_code_map", scan_id: }`
only. Stored association edges therefore have no foreign key name, no required/optional bit, and
no table name. A mismatch check has to re-read the models (or the extractor output), not the
stored relation. The Rails default table name (`Order` → `orders`, `Billing::Invoice` →
`billing_invoices`) is an inference the map does not store; an engine `table_name_prefix` (the
usual `goggles_db` shape) is invisible until the parser reads `self.table_name` or the prefix.

## Option A — a `DatabaseSchema` branch under the existing Project

One offline parse of `db/structure.sql` when that file exists, otherwise `db/schema.rb`, into the
scanned `Project`:

```text
DatabaseSchema "synth_app"      -part_of->  SynthApp (Project)
DatabaseTable  "line_items"     -part_of->  DatabaseSchema "synth_app"
DatabaseTable  "orders"         -part_of->  DatabaseSchema "synth_app"
DatabaseTable  "orders_coupons" -part_of->  DatabaseSchema "synth_app"
DatabaseView   "invoice_totals" -part_of->  DatabaseSchema "synth_app"
LineItem                         -maps_to->  DatabaseTable "line_items"
Order                            -maps_to->  DatabaseTable "orders"
DatabaseTable "line_items"       -references-> DatabaseTable "orders"
```

`part_of` stays child → parent, matching every other containment edge. Table entities are named
after the table (`orders`), so they do not collide with the model `Order`.

Facts, compact, on the table entity, not on a column entity:

- One observation listing columns with type, nullability, and default, bounded the way
  `RailsCodeMap::Edges::MAX_ROUTES` bounds a routes fact (a stated cap, plus "and N more").
- One observation for indexes.
- One observation for foreign keys the dump actually contains.
- A high-signal mismatch observation on the model, the table, or both: required `belongs_to`
  versus nullable column, `*_id` with no FK, model with no table, table with no model. Ordinary
  missing FKs on a polymorphic-shaped column stay out; the extractor already drops polymorphic
  `belongs_to`.

`Model -maps_to-> DatabaseTable` and `DatabaseTable -references-> DatabaseTable` are novel
relation types unless we add them to `GraphVocabulary`. They should stay novel or be added
explicitly. They must not canonicalize to `belongs_to` or `part_of`.

Ownership. Give the facts and relations a source the schema writer alone diffs, parallel to
`rails_code_map`, so a rescan can obsolete a dropped column fact and queue a dropped FK for
review. Do not use the `project_scan:` prefix; that prefix means scan-sourced observations the
validator may move. Do not reuse `properties.source = "rails_code_map"`, or `SkeletonWriter` will
treat the FK edge as its own and queue it for deletion (`retire_gone_edges` filters on that JSON
key). Manual observations on `Order` stay untouched, same rule as the skeleton.

Cap tradeoff. These entities are members of the code `Project`, so they count toward:

- `search` with `subtree_entity_id` on the Project root, capped at `ProjectSubtree::DEFAULT_MAX_ENTITIES`
  (1,000).
- The MCP Apps context drawing, capped at 1,000 by `loadProject`'s `traverse_graph` call (incoming
  `part_of`, depth 5). A SynthApp with 700 code entities and 400 tables is truncated in both of
  those views. Context `scope_truncated` stays false either way.
- Dream-state walks over the project, which are not capped and already dominate at tens of
  thousands of entities.
- The name scope of that project. A table named `Order` collides with the model `Order`
  (case-insensitive). Name the table entity after the table (`orders`) and let `maps_to` carry
  the link. A view needs a name that is not already a table.

`structure.sql` versus `schema.rb`. This repo's schema format is SQL because a dump keeps
constructs `schema.rb` drops (views, generated columns, `vector(768)`). A Rails app often has only
`schema.rb`. Parser order: prefer `db/structure.sql` when it is present, else `db/schema.rb`, and
record which file the `Defined at`-style fact names. When both exist and disagree, the SQL dump
wins and the disagreement is one mismatch fact, not two trees.

## Option B — a sibling `Data` Project

A second `Project` root, for example `SynthApp data`, holding the same `DatabaseSchema` /
`DatabaseTable` / `DatabaseView` tree. Code entities stay in `SynthApp`. Cross-tree links are
ordinary relations: `LineItem -maps_to-> line_items`, `line_items -references-> orders`.

What this buys:

- The 1,000-entity subtree cap and the Apps context drawing apply per root. A large schema does
  not eat the code project's drawing budget.
- Member counts, dream-state cost, and `search` with `project_id` split cleanly.
- A shared database behind several engines is the case `goggles_db` stands in for: one Data
  project for the database, each engine's `Project` linking `maps_to` the same table entities.
  Uniqueness is per `project_id`, so one `orders` table entity serves every engine. Two code
  projects linking to it do not collide. This note does not claim a measured layout of that
  repository; the prototype below is what would measure it.

What it costs:

- `set_context` holds one project. An agent working in `SynthApp` still finds schema entities on
  an unfiltered `search`, ranked below the code project, and a context-scoped `summarize` omits
  them. `traverse_graph` from `LineItem` follows `maps_to` anyway, because traversal ignores
  project. The failure mode is search and summarize, not the walk.
- Operators see two roots in Projects. Scans, cloud-allow flags, and exports are per Project root
  today; a schema refresh has to know which root to write.
- Labels inherited along `part_of` stop at the Data root. `SynthApp`'s labels do not appear on
  its tables. Cross-tree `maps_to` does not carry labels; `TopicLabels::Effective` walks `part_of`
  ancestors only. A `"schema"` label has to be assigned on the Data side or it will not show up
  on a code-project topic filter.

## Option C — schema facts on the models, plus one summary entity

No `DatabaseTable` entities. Parse the same files, then:

- Attach the compact column, index, and FK facts to the existing `Model`. Matching needs a table
  name the map does not store today: read `self.table_name` in the extractor, and otherwise use
  the Rails default (`Order` → `orders`), including an engine `table_name_prefix`. Tag the facts
  with a source the writer can obsolete on rescan.
- Attach mismatch facts to that model: nullable required `belongs_to`, missing FK on a real
  `*_id`, column the model does not reference.
- One `DatabaseSchema` entity `part_of` the Project lists orphan tables, HABTM join tables, and
  views in a single capped observation. That is the only new entity.

Smallest change: one writer, no new relation type, no second root, a handful of entities instead
of one per table. `ProjectSubtree` and the name scope barely move.

What it gives up: there is no table node to traverse. `line_items -references-> orders` does not
exist, so "tables that point at `orders`" is a text search over facts. Orphan tables are a
paragraph on the summary entity, not entities of their own. Option C can later grow into A or B
by promoting those facts into entities; the reverse (having created hundreds of table entities)
is a migration.

For SynthApp, Option C puts the nullable-`order_id` mismatch on `LineItem`, where an agent
editing the model will read it, and mentions `orders_coupons` and `invoice_totals` only on the
summary. That matches the question agents actually ask more often than a table-to-table walk.

## Measure first

A follow-up PR collects numbers. It does not parse schemas into the graph.

### Counters we can read now, with a rake task

No new table. One report, safe to re-run:

- Per `project_id`, `COUNT(*)` of `memory_entities`, and the same grouped by `entity_type`.
  Compare each project to `ProjectSubtree::DEFAULT_MAX_ENTITIES` (1,000) and to
  `RailsCodeMap::MAX_ENTRIES` (2,000). This is the Option A budget. `scope_truncated` is the wrong
  flag to watch: `GraphMemContext` hard-codes it false.
- How many entities already use `DatabaseSchema` or `DatabaseTable` (expect none from ingest; a
  non-zero count means an agent or import invented them, which the design should absorb).
- `topic_labels` rows for `"data model"`, `"schema"`, and `"migration"`: `uses`, `holders`,
  `projects`. That is "did R4's labels land on anything?", not "did anyone search for them".
- Active observations whose content mentions a schema-shaped token (`t.references`, `FOREIGN KEY`,
  `schema.rb`) versus model entities (`entity_type` `Model`). A coarse demand hint already in
  the graph.

### Counters the tiny PR adds

Same privacy rule as tool telemetry (`docs/operator/telemetry.md`): no argument values, no query
text. `tool_invocations.argument_keys` already shows whether `search` or `get_entities` passed
`topics` or `entity_types`. Extend the row (or a daily rollup) with booleans computed inside the
tool from the validated args:

- `topics_include_schema`, `topics_include_data_model`, `topics_include_migration`.
- `entity_types_include_model`, `entity_types_include_database_table`.
- `subtree_truncated_fired`: true when `SearchFilter`'s diagnostic has `subtree_truncated`.
  Today that boolean is returned to the caller and then discarded. It is the only way to learn
  whether the 1,000 cap ever trips. Also store `subtree_size_bucket` (`under_100`, `under_1000`,
  `capped`) so a project that is merely large is visible before the cap flips.

Retention is the same constraint as the other brainstorm: `tool_invocation_retention_days`
defaults to 90. Snapshot the weekly totals or raise the window, or a "few months" study expires
out from under itself.

### A read-only prototype against `goggles_db`

Optional, and still not ingest. A script (rake or `script/`) clones or reads a checkout of the
public `goggles_db` repository, parses the committed schema file only, and prints:

- tables, views, and `*_id` columns that have no foreign key in the dump;
- tables that no `app/models` file's table name matches;
- `belongs_to` associations (Prism, the same extractor) whose column is nullable or absent.

No network connection to a database, no writes to `memory_*`, no YAML import. The output is a
count sheet for this debate: if a real open schema shows almost no mismatches, Option C's facts
are noise; if it shows a pile of missing FKs and model-less tables, the summary entity in Option
C (or the table entities in A/B) has something to hold. The script should not be required for CI.

## Open questions

1. Which option is the one worth measuring toward? Option C is the only shape that fits in a
   single small PR and still answers "this `belongs_to` does not match the column". Option B is
   the one that fits a shared database. Option A is the one that makes table-to-table traversal
   local to the code project. We should not build A and C.
2. Do `maps_to` and `references` become vocabulary, or stay literal types? Literal is enough for
   a prototype and invisible to canonicalization. Vocabulary is what `search` filters and the
   relation-type tools suggest.
3. Is `DatabaseView` worth a vocabulary entry on day one, or is a view just a `DatabaseTable`
   with a fact `kind: view` until we care?
4. How high-signal is "missing FK"? Many Rails apps omit FKs on purpose. A first cut that flags
   every `*_id` without a FK will train everyone to dismiss the rows. Prefer the mismatches that
   contradict the model (required association, nullable column; association, no column; column,
   no association) and leave bare missing FKs as a count on the schema summary.
5. `structure.sql` and `schema.rb` both present and different: is "SQL wins, plus one conflict
   fact" acceptable, or do we refuse to parse until the operator picks a file?
6. Where does the `"schema"` label go? On the `DatabaseSchema` entity only (descendants inherit
   it via `TopicLabels::Effective`), or also on each mapped `Model`? Inheritance does not cross
   `maps_to`, so Option B must label the Data tree itself or `topics: ["schema"]` inside the code
   project will miss the tables.
7. Name collisions under Option A: is "table entity is named after the table, model keeps the
   class name" enough, including a table that really is named `Order`? The unique index will
   reject the second insert.
8. Should a measurement of `subtree_truncated` and per-project counts be allowed to kill Option A
   on its own? A project already over 1,000 code entities makes A expensive for the Apps drawing
   even before tables arrive. Agree that bar now.
9. Shared-database engines (`goggles_db`): one Data project for the whole database, with several
   code projects linking in, or one schema branch per engine and duplicate table entities? Option
   B is what makes the first of those natural. Option A duplicates the tables into each engine's
   project and then cannot keep a single FK graph.
10. Confirm the non-goals in review: no Apache Ossie YAML import, no connection to a development
    database, no per-column entities. If any of those is actually wanted, this note is the wrong
    design and should be rewritten before a measurement PR.
