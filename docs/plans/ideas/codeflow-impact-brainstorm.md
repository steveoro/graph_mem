# Brainstorm: structural impact after an edit (CodeFlow-style)

> Status: parked, low priority, unscheduled. Written for review on `main` at `d73d9175` (after R4,
> 1.102.0). This file proposes nothing to build yet. It records two things worth debating: what a
> structural "blast radius" would mean on top of the graph we already store, and which counters a
> small follow-up PR should collect for a few months before anyone commits to a slice.
>
> Comment on the open questions. A measurement PR, if we want one, stays a separate change.

## Core bet

R4 (topic labels, summaries, `search` with `topics`) answers a topical question: "what do we know
about billing?" It does not answer a structural one: "if I edit `Order`, or if this PR touches
these files, which controllers, jobs, views, and prior `experience` notes are downstream?"

The code map already stores a deterministic skeleton of a Rails app. Walking that skeleton the way
an agent walks it today (`traverse_graph`, default depth 2, direction `both`) is a different
question from an impact query. This note is about whether that second question is worth a feature,
and which slice would be the smallest honest one.

Synthetic stand-in throughout: SynthApp, with `Order`, `Invoice`, `LineItem`, and
`Billing::ChargeService`. Public shape reference where a real tree matters: `goggles_db`.

## What `main` already does

Verified on `main` at `d73d9175`. Re-check file:line before any implementation PR; this note will
not be kept in sync.

### Roles and the code map

`RailsAstExtractor::Roles` (`app/services/rails_ast_extractor/roles.rb`) types a constant from Rails
conventions. First match wins:

1. A module under `app/<dir>/concerns/`, or one that `extend`s `ActiveSupport::Concern`, is a
   `Concern`.
2. The main constant of a file under a Zeitwerk root `app/<dir>/` takes `DIR_ROLES[dir]` (`models`
   → `Model`, `controllers` → `Controller`, `helpers`, `jobs`, `mailers`, `decorators`,
   `validators`, `services` → `Service`, `strategies`, `commands`, `components`, `api` →
   `APIEndpoint`). A module in those directories stays a `Module`, except under `helpers`.
3. A class whose superclass chain reaches a `SUPERCLASS_ROLES` name (`ActiveRecord::Base`,
   `ApplicationRecord`, `ActionController::Base`, `ActiveJob::Base`, `ApplicationJob`, …) takes
   that role, followed at most `Roles::MAX_CHAIN` (10) steps through the project's own classes.
4. Otherwise the declared kind, `Class` or `Module`.

`RailsCodeMap` (`app/services/rails_code_map.rb`) is the scan's pure view of that extractor. Caps:
`MAX_FILES` 3,000 and `MAX_ENTRIES` 2,000. Past either, `Map#complete?` is false and
`SkeletonWriter` retires nothing. `SOURCE = "rails_code_map"`.

`RailsCodeMap::Edges` (`app/services/rails_code_map/edges.rb`) writes edges only between entries
already in the map:

| Edge | Direction stored | From |
|---|---|---|
| `inherits`, `belongs_to`, `has_many`, `has_one`, `mixes_in` | extractor source → target | `CODE_RELATIONS`. `AMBIGUOUS` edges are skipped. |
| `routes_to` | `config/routes.rb` → controller | `ROUTES_RELATION` |
| `relates_to` | controller or mailer → view or layout | `VIEW_RELATION` |

`has_and_belongs_to_many` is canonicalized to `has_many` by `RailsAstExtractor::ASSOCIATION_RELATIONS`
before the map sees it. There is no `calls` edge. A controller, job, or service is not linked to
the models it uses unless an association, a route, a view, or a later mention-rule edge happens to
connect them.

`RailsCodeMap::ZeitwerkPaths` puts one fact on each code entry: `Defined at <file>:L<line>` (the
`L` prefix comes from `RailsAstExtractor#line`, `"L#{node.location.start_line}"`). Aliases are the
short constant name and the path under the Zeitwerk root (`app/models/order.rb` → alias `order`,
fact `Defined at app/models/order.rb:L2`). Views and layouts are named by path. The routes entry
is named `config/routes.rb`.

### What the skeleton persists

`ProjectScanner::SkeletonWriter` (`app/services/project_scanner/skeleton_writer.rb`) writes the map
inside the scan transaction. It looks entities up with `MemoryEntity.find_by(name:, project_id:)`.
Facts are observations with `source: "rails_code_map"`, confidence 1.0, perspective `world`. A
`Defined at` whose line moved in the same file is superseded. Relations are created with
`properties: { source: "rails_code_map", scan_id: }`. The diff that queues `delete_relation` review
rows selects `JSON_EXTRACT(properties, '$.source') = "rails_code_map"` and skips `part_of`.

The extractor's own edge properties (`provenance: "RAILS_DSL"`, association `source:` / `through:`
/ `foreign_key:`, confidence `EXTRACTED` / `INFERRED` / `AMBIGUOUS`) are not copied onto the stored
relation. `optional:` on `belongs_to` is not read at all (`emit_association` never looks at it).

Other `properties.source` values already in use on relations include `relation_discovery`
(`RelationLinkWriter::SOURCE`, the mention rule), `project_scan:<scan id>:<phase>`
(`ProjectScanner#scan_source`), `graphify` (`GraphifyImporter::SOURCE_NAME`), `sql_import`,
`project_id_backfill`, `fact_supersede`, and `relation_retype`. There is no `llm` source tag.

### Traversal

`traverse_graph` (`TraverseGraphTool`) is on the default, readonly, and maintenance profiles, and
declares `mcp_ui_view` `GraphMem::McpApps::Views::GRAPH_URI` (`ui://graph-mem/graph`). It delegates
BFS to `GraphTraversalService#expand`:

- Active relations only, unless `include_ended: true`.
- `max_depth` clamped to 1..`MAX_DEPTH` (5). `0` or a negative value becomes `DEFAULT_MAX_DEPTH` (2).
- `direction` is `both` (default), `outgoing`, or `incoming`.
- Optional `relation_types` filter, canonicalized. No type is excluded by default, `part_of` included.
- Result cap `DEFAULT_MAX_ENTITIES` 100, hard `MAX_ENTITIES` 1,000.
- Unweighted. Order is relation id. No decay, no risk tier, no project filter.

`part_of` points from the child to the parent (`from_entity` is the part, `to_entity` is the
container). A default walk from `Order` therefore steps up to `SynthApp` on the outgoing `part_of`,
and at depth 2 reaches every other direct child of that root.

The MCP Apps graph view draws a `traverse_graph` result with Explore's Cytoscape styles. It has no
risk-tier encoding. Context-project mode (`lib/graph_mem/mcp_apps/view/loader.js`, `loadProject`)
calls `traverse_graph` with `direction: "incoming"`, `relation_types: ["part_of"]`, `max_depth: 5`,
and `max_entities` `LOAD.projectCap` (1,000, which is also `GraphTraversalService::MAX_ENTITIES`).
Hosts without the extension, Claude Code included, see the tool's text and `structuredContent` only.

### Topics, experience, review

R4 labels are `TopicLabels`, seeded by `TopicLabelSeed`: 16 aspects including `"data model"`, 32
themes including `"schema"` and `"migration"`. `TopicLabels::Effective` computes inheritance on
read: an entity's own labels plus those of every active `part_of` ancestor, up to the Project
root. Nothing is copied down.

`search` and `get_entities` filter with `topics`, `kinds`, and (on `search`) `entity_types` and
`subtree_entity_id`. `SearchFilter` resolves a subtree through `ProjectSubtree.resolve` (active
`part_of` only, `DEFAULT_MAX_ENTITIES` 1,000) and reports `subtree_truncated` on
`retrieval.filters`.

An `experience` note is an observation with `perspective: "experience"` (`MemoryObservation::PERSPECTIVES`
is `world` and `experience`). `KnowledgeConsolidation::Kinds` reads that perspective as kind
`work_log`. Kinds are `rule`, `how_it_works`, `decision`, `location`, `fix`, `issue`, `work_log`.
There is no separate gotcha type. Active means `status: "active"`.

`MaintenanceReport::REPORT_TYPES` includes `scan_review`. Rows live in `maintenance_report_rows`.
`MaintenanceReportSuppression` stores one row per `(report_type, signature)`, sources
`dismissed`, `snoozed`, `expired`, `policy`, `reverted`, with `expires_at` null for a permanent
dismissal. `SkeletonWriter` already queues `scan_review` items of kind `delete_relation`; it does
not invent new finding kinds.

## A walk through SynthApp, as the graph stands

Last scan of SynthApp wrote, among other entries:

- `Order` (`Model`), fact `Defined at app/models/order.rb:L2`, alias `order`.
- `LineItem` `belongs_to` `Order`. `Order` `has_many` `LineItem`.
- `Invoice` `belongs_to` `Order`.
- `Billing::ChargeService` (`Service`) from `app/services/billing/charge_service.rb`. No dependency
  edge to `Order`. The service calls `Order` in Ruby; the extractor does not record calls.
- `config/routes.rb` `routes_to` `OrdersController`, and the controller `relates_to` its views.
  No dependency edge from either to `Order`.
- An active observation on `Order`, perspective `experience`: "Charging an order with a voided
  invoice double-posts." Kind on read: `work_log`.
- `Order` `part_of` `SynthApp`, as are the controller, the service, and the views.

`traverse_graph` from `Order` at the defaults returns the association neighbors and, because
`part_of` is just another active edge, the Project root and then every other direct child of that
root (depth 2 stops there; a deeper tree needs a higher `max_depth`). `OrdersController`,
`Billing::ChargeService`, and the views come back in that sibling pile when they are direct
children of `SynthApp`. They come back because of `part_of`, alongside every unrelated child. An
impact walk that drops `part_of` loses them, because no dependency edge connects them to `Order`.

The payload does include observations. `GraphTraversalSerializer.entities_for` loads each visited
entity's active observations with no `perspective` argument and no topic filter, so the
double-post sentence is in the `Order` entity's `observations` array, mixed with every other active
fact. `get_entities` can ask for `perspective: "experience"` or `kinds: ["issue"]`. `traverse_graph`
cannot. Experience notes on entities the walk never reached stay absent.

That gap is the bet. Closing it is three different sizes of work, and they do not all close the
same gap.

## Slice A — impact traversal and provenance tags

A direction-aware walk whose start is one entity (an edited class) and whose result is a short,
ranked neighborhood: dependency edges only, depth at most 3, score `1/depth`, `part_of` left out,
a coarse risk tier, and the active `experience` observations on the entities the walk reached.

Two shapes, pick one if we ever build it:

1. A mode on `traverse_graph` (a flag such as `impact: true` that changes defaults: incoming-or-typed
   directions, `part_of` excluded, depth cap 3 inside the existing hard max of 5). Same tool, all
   three profiles, and the existing graph view opens because the tool already sets `mcp_ui_view`.
   Every current caller keeps today's defaults when the flag is absent.
2. One narrow tool, `get_impact`, read-only, on the default and readonly profiles. `traverse_graph`
   stays the general BFS. The new tool opens the graph view only if it also sets `mcp_ui_view` to
   `GRAPH_URI` and returns `entities` plus `relations`. A tool that does not declare the view is
   text-only, which is fine for Claude Code and useless for "styling".

What the walk can honestly return today, with no new edges:

- Association, inheritance, and mixin neighbors of `Order` (`LineItem`, `Invoice`, concerns).
- The active observations already on those entities. `traverse_graph` returns every active
  observation on a visited entity and has no `perspective` filter, so a dedicated experience list
  is a filter (`perspective: "experience"`, `status: "active"`), not a new store.
- A tier that is a function of hop count and relation type. The service has no such field; the
  view has no such color. Both would be new.

What it cannot return until the extractor grows edges the map does not store:

- `OrdersController`, `Billing::ChargeService`, and the views as dependencies of `Order`. The
  default walk already lists them when they share a `part_of` parent, mixed with every other
  sibling. Dropping `part_of` removes the noise and removes them too.
- "Downstream" as a single direction. `belongs_to` and `has_many` are both stored declarer →
  target, so the models that depend on `Order` are the incoming `belongs_to` edges and the
  outgoing `has_many` edges. A useful impact mode is a per-type direction table, not `incoming`.

Provenance tags. Finer tags such as `rails_ast`, `routes_rb`, `zeitwerk_path`, and `llm` collide
with the key the skeleton already owns. `properties.source` is how `SkeletonWriter` recognizes its
own relations, and the extractor uses `properties.source` for a different meaning (the association's
`source:` option) on the in-memory graph only. A finer tag belongs on a new key (the extractor
already uses `provenance` for `"RAILS_DSL"`) or as a small closed set the writer still treats as
"owned by the code map". An `llm` value would be a new convention: mention-rule edges are
`relation_discovery`, and agent-written edges often have no source at all.

Risk coloring in MCP Apps is a change to `graph_view.js` on top of a field in the tool payload.
It is not a reason to pick the feature. Hosts without Apps would ignore it.

## Slice B — a PR-diff impact loop

Entry point: a project id plus the list of paths a change touched. Resolve each path to the
entities the last scan stored, then return one combined neighborhood: the Slice A neighborhood of
those entities, the R4 `themes` and `aspects` on them (`TopicLabels::Effective`), and the active
`experience` observations.

Resolution has to be project-scoped. `MemoryEntity` uniqueness is per project: the model validates
`name` unique on `project_id` (case-insensitive), and the database enforces
`UNIQUE(project_scope, name)` where `project_scope` is `COALESCE(project_id, 0)`. The same relative
path can exist in two scanned projects. A bare path is ambiguous.

How a path hits an entity today:

- Code entries: the `Defined at <file>:L<line>` fact (`source: "rails_code_map"`), matched on the
  file prefix. The alias is the Zeitwerk-relative path (`order`), not `app/models/order.rb`.
- Views, layouts, and `config/routes.rb`: the entity name is the path.
- A file with no main constant (an initializer, a patch under `lib/`, a second class in a file the
  map skipped) has no entity. Nested constants are not entries; the map keeps the file's main
  constant only (`ZeitwerkPaths`).

Staleness. The skeleton is the last scan of a folder on disk (`OperationProgress` details hold
`project_root`). It is not the uncommitted worktree, and it is not the PR diff GitHub is showing.
A path the scan has never seen resolves to nothing, and a line that moved since the scan still
points at the old entity, which is usually what you want, until the file was renamed. The response
needs a stated snapshot time (the scan's `created_at`) so an agent can tell a miss from an empty
blast radius.

`project_id` on the call should be the Project root. Passing a member id would not match
`SkeletonWriter`'s lookup, which stores `project_id` as the root.

This slice is Slice A plus a path index. It is not useful while Slice A's edges still stop at
associations.

## Slice C — Rails layer-direction checks

A deterministic check, folded into the scan, that flags an edge the layer rules dislike (for
example a `View` that `depends_on` a `Model`, or a `Model` that `depends_on` a `Controller`).
Findings become `scan_review` rows. Dismissal goes through `MaintenanceReportSuppression` the same
way other review rows do: a permanent `dismissed` suppression, keyed by a stable signature, so the
next scan does not re-file it. `replace!` already refuses to turn a permanent suppression into an
expiring one.

False positives are the product risk. Rails engines, concerns included into several layers, a
`Service` that calls a controller-free mailer, and `Billing::ChargeService` sitting in
`app/services` (role `Service`) while also being "above" `Order` are all normal. The code map's
role set (`GraphVocabulary::RAILS_ROLE_TYPES`) is a directory convention, not an architecture
document. A rule "nothing in `app/models` may reference `app/controllers`" is checkable only once
reference edges exist, which is the same missing `calls` edge as Slice A.

Whether this belongs in graph_mem at all is the real question. RuboCop and a Rails architecture
gem already lint layers against source. graph_mem would be repeating that lint on a snapshot, then
asking a person to dismiss it in Review & Fix. The memory server earns its keep when the finding
is joined to an `experience` note or a topic ("this upward call is the one that double-posts").
A bare layer violation with no graph context is a linter result stored in the wrong product.

`MaintenanceReport::REPORT_TYPES` is the enum `get_maintenance_reports` publishes. A new report
type changes that schema. Reusing `scan_review` with a new `kind` keeps the tool schema still.

## Measure first

A follow-up PR should gather usage for a few months and stop there. No impact tool, no new edge
type. The decision to build Slice A, B, or C waits on those numbers.

### What already records usage

| Store | What it holds | What it does not hold |
|---|---|---|
| `tool_invocations` via `ToolTelemetry` | One row per validated MCP call: `tool_name`, `client_id`, `outcome`, `error_class`, `error_category`, `duration_ms`, `result_size`, `scope` (only if the tool's args include `scope`), `argument_keys` (sorted top-level names), `created_at`. Indexed on `(tool_name, created_at)`. | Argument values, entity ids, directions, depths, query text. `traverse_graph` has no `scope` argument, so that column stays null. |
| System › Telemetry, `rake graph_mem:tool_usage` | Counts, error rate, p50/p95 over that table. | The same gap. |
| `audit_logs`, `change_sets` | Mutations. Both have `tool_name` and `request_id`. | Read-tool calls. |
| `agent_contexts` | `last_tool_name`, `current_project_id`, one row per client. | History. |
| `operation_progresses` | Scans and other jobs. | Agent questions. |
| `topic_labels` | `uses`, `holders`, `projects` per label. | Whether anyone searched for the label. |

`docs/operator/telemetry.md` is explicit: argument values are never stored. The measurement stays
inside that rule. Retention is `tool_invocation_retention_days`, default 90, pruned by garbage
collection (`ToolInvocation.expired` / `prune!`). A few months of history means raising that
window, or writing a small weekly aggregate so the raw rows can keep expiring. A few months of
"we forgot to snapshot" is an empty table.

`argument_keys` is enough for several of the questions without a migration:

- Call volume of `traverse_graph`, `search`, `get_entities`, `find_shortest_path`, grouped by week.
- How often `traverse_graph` is a BFS (`start_entity_id` present and `from_entity_id` /
  `to_entity_id` absent) versus a direct edge query (the other branch in `TraverseGraphTool`).
- How often callers pass `max_depth`, `direction`, `relation_types`, `include_ended`. Absence of
  `direction` means the default `both`. Absence of `max_depth` means 2. The values themselves,
  when someone does pass them, are invisible until the follow-up below.
- How often `search` passes `topics`, `entity_types`, `subtree_entity_id`, `kinds`, `perspective`.
- Pairs of calls: sort one `client_id` by `created_at` and count `search` followed by
  `traverse_graph` inside a short window (a minute is enough to start). That count is "often
  together". It is not yet "on the same entities".

### Counters worth adding in the tiny PR

One JSON column on `tool_invocations`, or a side table of daily rolls, with closed enums only.
No query text, no paths, no entity names.

For `traverse_graph` BFS calls:

- `direction`: `both`, `outgoing`, `incoming` (the value after `normalize_direction`).
- `depth`: the clamped integer, which is already in 1..5.
- `relation_types_present`: boolean. Optionally the canonical type names, which are a closed
  vocabulary (`GraphVocabulary::RELATION_TYPES` plus literals already stored), not free text.
- `part_of_share`: bucket of how many walked edges were `part_of` (`0`, `some`, `most`). This is
  the number that says whether today's default walk is mostly containment.
- `source_mix`: counts of walked edges by `properties.source` bucket: `rails_code_map`,
  `relation_discovery`, `graphify`, `project_scan`, `blank`, `other`. This is the deterministic
  versus mention-rule ratio. It is not an LLM ratio; nothing tags relations `llm` today.
- `same_ids_as_previous`: boolean. At record time, keep a short-lived digest (Rails cache, keyed
  by `client_id`, TTL minutes) of the entity ids `search` or `get_entities` just returned, and of
  the ids `traverse_graph` just walked. Store the boolean, then drop the ids. That answers "same
  entities" without putting ids in `tool_invocations`.

For `search` and `get_entities`:

- Booleans computed from validated args: `topics_present` is already in `argument_keys`; add
  `asked_schema_topic` / `asked_data_model_topic` only as booleans against the seed labels, and
  `entity_types_include_model` the same way.
- `query_looks_like_path`: true when the query string matches a path-shaped token (`app/`, `lib/`,
  `config/`, `db/`, a `.rb` suffix). `query_looks_like_impact`: true when it contains a small
  word list (`impact`, `blast`, `downstream`, `pr diff`, `changed files`). Store the booleans.
  Leave the query in the request and nowhere else. Expect false positives; the rate over months
  is the signal, not a single day's matches.

Go / no-go, to agree before the measurement PR so the numbers have a job:

- Slice A is interesting if `traverse_graph` is a steady share of calls and a large share of those
  walks are `part_of`, or if `search` → `traverse_graph` on the same ids is common. It is not
  interesting if agents almost never traverse.
- Slice B is interesting if `query_looks_like_path` or `query_looks_like_impact` is a steady
  fraction of `search`, or if agents pass path-like strings often enough to see in that boolean.
- Slice C is interesting only if Slice A's edge mix shows real cross-layer references once those
  edges exist. Until then a layer linter has nothing to lint. The measurement PR should not add
  call edges; that would be the feature.

## Open questions

1. Is the missing product the walk, or the edges? An impact BFS over today's
   `RailsCodeMap::Edges` with `part_of` excluded still does not reach `OrdersController` or
   `Billing::ChargeService` from `Order`. The default walk reaches them only as siblings of the
   Project root. Do we want call and constant-reference edges (a much bigger extractor change,
   with `AMBIGUOUS` noise), or only a cleaner walk over associations?
2. Mode on `traverse_graph`, or a new `get_impact`? A mode keeps one tool and the graph view.
   A new tool keeps the general BFS stable and costs an MCP surface change plus a profile choice.
3. Where do provenance tags live? `properties.source` is taken by `rails_code_map` and by the
   skeleton's diff. A second key (`provenance`) matches the extractor's in-memory graph and leaves
   the diff alone. Is `llm` even a bucket we have, or is the real split `rails_code_map` /
   `relation_discovery` / blank?
4. What is "downstream" per relation type? Stored directions are declarer → target:
   `belongs_to` / `has_many` / `has_one`, `inherits` (subclass → superclass), `mixes_in`
   (class → concern), `routes_to` (routes file → controller), `relates_to` (controller or mailer →
   view). Blast radius is a different table: incoming `belongs_to` and incoming `inherits`
   (subclasses), outgoing `has_many` / `has_one`, incoming `mixes_in` when the start is a concern.
   `part_of` stays out. Confirm that table before anyone codes a decay score. `routes_to` and
   `relates_to` only matter once a call edge reaches the controller.
5. Which observations count as gotchas? Every active `experience` row (kind `work_log`), or only
   kind `issue` / `fix` on the visited entities? `experience` is a perspective, not a type.
6. Depth 3 and `1/depth`: presentation on top of an unweighted BFS, or a real rank that changes
   which entities are returned under `max_entities`? The current cap is 100 by default.
7. Slice B against a stale scan: do we return "not in the last scan" as a first-class miss list,
   and is the scan timestamp enough, or do agents need the scanned git SHA (we do not store one
   today)?
8. Slice C in graph_mem, or in a linter? If it stays here, is `scan_review` plus a new `kind`
   acceptable, and who writes the layer matrix so it is not one person's taste about
   `app/services`?
9. What bar does the measurement have to clear? Pick the thresholds in question form now (share
   of `traverse_graph`, rate of path-like searches, `part_of` share) so a later PR cannot move
   the bar after seeing the numbers.
