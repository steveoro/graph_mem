# Brainstorm: structural impact after an edit (CodeFlow-style)

> Status: parked, low priority, unscheduled. Written for review on `main` at `d73d9175` (after R4,
> 1.102.0). This file proposes nothing to build yet. It records two things worth debating: what a
> structural "blast radius" would mean on top of the graph we already store, and which counters a
> small follow-up PR should collect for a few months before anyone commits to a slice.
>
> Comment on the open questions. A measurement PR, if we want one, stays a separate change.
> Reviews of 2026-12-23 (Claude) and 2026-12-24 (Devin, then Claude) are recorded below.
> They are positions, not decisions.

## Review, 2026-12-23 (Claude)

Steve asked Claude to comment. The numbers below are that review's, from throwaway Prism scripts on
`goggles_db` at `a7b51db` and on this repository. References are between files under `app/` only,
matched by constant name. They are not a run of `RailsCodeMap`, and they did not read graph_mem's
stored graph or `tool_invocations`. Read them as orders of magnitude.

| Files reached from a model (median) | `goggles_db`, 162 files | this repo, 473 files |
|---|---|---|
| Today's edges, depth 1 / 2 / 3 | 2 / 11 / 34 | 0 / 0 / 0 |
| Plus constant references, depth 1 / 2 / 3 | 2 / 12 / 45 | 14 / 63 / 169 |
| Models with a direct dependent that is not a model, today | 0 of 93 | 0 of 28 |
| The same, plus references | 27 of 93 | 26 of 28 |

Depth 3 from a typical model in this repo reached 169 files, about a third of `app/`. The review's
conclusion: the missing product is the edges, and adding them at the depth this note suggested
stops being an answer. If a walk is ever built, depth 1 by default and 2 at most, with a count per
role ("14 files: 9 services, 3 jobs, 2 controllers") before any list.

| Slice | The review's view |
|---|---|
| A, the walk | Not as described. Over today's edges it stays inside the models. With reference edges, depth 3 is too wide. |
| B, changed paths | The one worth building, and smaller than written: paths in, the notes on those entities out. It does not need the walk or new edges. |
| C, layer checks | Drop it. A model referencing a controller had 0 hits in both repositories. Model → service (13 in this repo) is ordinary Rails, so the check is silent or wrong. A linter reads the live source and needs no review queue. |

The review's preferred Slice B: a project and a list of changed paths in; the active facts on
exactly those entities out, limited to perspective `experience` plus kinds `rule`, `issue`, and
`fix`; the scan date; and the paths that matched nothing, as their own list. Include `rule`,
because "never do X in this class" is what an edit needs. An agent can already find the callers of
`Order` with a text search on the live worktree. It cannot find "charging an order with a voided
invoice double-posts" that way.

On measurement, the review would not wait months. Telemetry shows what agents ask of the tools
they already have. An offline replay of the last 50 to 100 merged PRs can run in days: how many
changed paths resolve to an entity; how many of those entities held a `rule`, `issue`, `fix`, or
`experience` fact at the moment the PR opened; and, on a hand-read sample of 20, how often that
fact would have helped. The third number is the go / no-go. A proposed bar is at least 5 of the
20. The 2026-12-24 review tightens both the filter and the control; see that section. Steve has
not agreed the bar. The share of `traverse_graph` calls is already in
`tool_invocations` (90 days of `argument_keys` by default) and needs no new PR.

Two corrections to the counters further down are adopted in the text, because they are facts about
this codebase: novel relation types are free text, and `client_id` is not one agent.

## Review, 2026-12-24 (Devin, then Claude)

Devin commented. Claude answered on the same threads, at Steve's request. Positions, not
decisions.

**The direction bullet was a leftover.** Slice A still said a useful impact mode is a per-type
direction table, not `incoming`. That contradicted question 4. The bullet now matches question 4.
Code dependency is incoming for every type. The per-type table is data dependency only.

**The hand-read bar needs a control.** Devin: register the rubric before reading, split
feature and fix PRs from docs and dependency PRs, and count irrelevant notes per useful note.
Claude agrees, with two additions. The control is today's flow, `get_context` plus one `search`
on the PR title, not notes drawn from random entities. Only notes Slice B shows beyond that
control count toward 5 of 20. Read the facts as they stood when the PR opened: `created_at`
before the PR, and `obsoleted_at` null or after it. "Active now, and written before the PR"
drops a fact that PR retired, which is often the one that mattered. Paths whose entity was
deleted or merged are counted apart, because those rows are gone.

**A template is not a `Defined at` fact.** Checked here: `RailsCodeMap::Views` stores one View
entity per folder under `app/views`, named by the folder, and one Layout per file under
`app/views/layouts`. The folder's fact is `Templates:` plus basenames, capped at 20
(`MAX_TEMPLATES`). A layout gets `Defined at <path>`. So `app/views/orders/index.html.haml`
matches neither an entity name nor a `Defined at` fact. The folder fallback belongs in a first
version. Files sitting directly in `app/views` are skipped by the map.

**Parse the text we already parse.** `GraphifyRescan::PROVENANCE_PATTERN` is
`/\ADefined at (.+?)(?::L?(\d+))?\z/`, and `SkeletonWriter` reuses it to tell a moved line from
a new file. Claude would use that pattern for a first version, and add a structured file-to-entity
table only if the replay shows paths missed because of the text. A complete scan obsoletes the
`Defined at` fact when the file is gone. Deleted and renamed paths have to match obsolete facts
too, or the lookup misses the notes on the old file.

**Specs stay out of the miss list.** Devin's path-shape replay (no graph data) found spec files
were the largest unmatched bucket. Claude counted only subjects the PR did not already touch:
19 extra subjects in 8 of graph_mem's last 50 merges, and 15 in 4 of goggles_db's 34 merges.
Those counts are Claude's; they were not re-run here. A first version reports test files as
their own count and does not call them misses. Projecting `spec/models/order_spec.rb` onto
`app/models/order.rb` is a later step, and those hits are marked inferred.

**Reference edges, if they are ever built.** Devin: `RailsAstExtractor` does not walk method
bodies (`DefNode` emits the method and moves on), so this is a new pass. Prism can prove
`references_constant`, not a runtime call. Store that narrower relation, with provenance, and do
not name it `calls` or `depends_on`. Use `part_of` as a grouping after the walk, not as a
traversal edge. Rank before the entity cap (depth, then confidence or type, then role): traversal
visits edges in relation-id order, so otherwise the oldest edges fill the budget.

**Not adopted.** Devin would record `git rev-parse HEAD`, dirty state, and branch on a worktree
scan, or null, and return scan status, whether the map completed, the unreadable-file count, and
the scan operation id. Renames would arrive with `previous_filename`. On stdio, where
`Mcp-Session-Id` is nil, he would keep a per-boot id in memory so pairing is not HTTP-only.
Both stay open.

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
- "Downstream" as a single direction. Code dependency is incoming for every type: the declarer
  is the file that names `Order`, including `Customer has_many :orders`. Data dependency is the
  per-type table, incoming `belongs_to` plus outgoing `has_many` and `has_one`. Question 4
  splits the two. A code edit wants the first.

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

- Code entries: the `Defined at <file>:L<line>` fact (`source: "rails_code_map"`), matched with
  `GraphifyRescan::PROVENANCE_PATTERN`, the same pattern `SkeletonWriter` already uses. The alias
  is the Zeitwerk-relative path (`order`), not `app/models/order.rb`. A deleted or renamed file
  has to match obsolete facts too: a complete scan obsoletes `Defined at` when the file is gone.
- Layouts and `config/routes.rb`: the entity name is the path, and a layout also has `Defined at`.
- A template under `app/views/<folder>/` is not its own entity. `RailsCodeMap::Views` stores the
  folder, and the `Templates:` fact lists basenames (capped at 20). The first version maps the
  template onto that folder. Files directly in `app/views` are not entries.
- A `*_spec.rb` or test file is counted on its own and is not a miss. Projecting it onto the
  implementation file is a later step, and those hits would be marked inferred. See the
  2026-12-24 review.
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

The full neighborhood, Slice A's walk over every changed file, needs edges the map does not store.
A smaller cut does not. The `Defined at` facts already resolve a path to an entity, and that
entity's active observations are already stored. The 2026-12-23 review treats that cut as the
useful Slice B: the notes, the scan date, and the paths that resolved to nothing. The combined
blast radius stays the larger idea, and it waits on the edges.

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

Whether this belongs in graph_mem at all is the real question. The 2026-12-23 review would drop
the slice: a model referencing a controller had 0 hits in `goggles_db` and in this repo, and the
pairs that do occur (model → service, 13 in this repo) are ordinary Rails. RuboCop and a Rails
architecture gem already lint layers against the live source, in CI, with no review queue.
graph_mem would be repeating that lint on a snapshot. The slice stays written here until Steve
drops it.

`MaintenanceReport::REPORT_TYPES` is the enum `get_maintenance_reports` publishes. A new report
type changes that schema. Reusing `scan_review` with a new `kind` keeps the tool schema still.

## Measure first

The 2026-12-23 review would answer Slice B with an offline replay of merged PRs, not with months
of new counters. That replay is described in the review section. What follows is the telemetry
this note originally proposed, kept because it is cheap and because one part of it can be read
today: the share of `traverse_graph` among `tool_invocations`, from `argument_keys`, inside the
default 90-day window. A low count there does not prove the feature is unwanted. It proves agents
rarely call a walk that, as the review measured, does not reach the files they would care about.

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
- Pairs of calls: `search` followed by `traverse_graph` inside a short window. `client_id` is the
  wrong key. Parallel sessions share it; `ApplicationTool#shared_client_id_warning` exists because
  of that (`concurrent_session?`, and a context overwritten moments ago). Key the pair by MCP
  session (`ApplicationTool#current_session_id`, the `Mcp-Session-Id` on HTTP; absent over stdio),
  or skip a client id the warning would flag. The count is "often together". It is not yet "on
  the same entities".

### Counters worth adding in the tiny PR

One JSON column on `tool_invocations`, or a side table of daily rolls, with closed enums only.
No query text, no paths, no entity names.

For `traverse_graph` BFS calls:

- `direction`: `both`, `outgoing`, `incoming` (the value after `normalize_direction`).
- `depth`: the clamped integer, which is already in 1..5.
- `relation_types_present`: boolean. If a type name is stored, only names in
  `GraphVocabulary::RELATION_TYPES`. Anything else is the bucket `other`. A novel relation type
  is kept as the agent wrote it, so the literal can be a client or project name.
- `part_of_share`: bucket of how many walked edges were `part_of` (`0`, `some`, `most`). This is
  the number that says whether today's default walk is mostly containment.
- `source_mix`: counts of walked edges by `properties.source` bucket: `rails_code_map`,
  `relation_discovery`, `graphify`, `project_scan`, `blank`, `other`. This is the deterministic
  versus mention-rule ratio. It is not an LLM ratio; nothing tags relations `llm` today.
- `same_ids_as_previous`: boolean. At record time, keep a short-lived digest (Rails cache, TTL
  minutes) of the entity ids `search` or `get_entities` just returned, and of the ids
  `traverse_graph` just walked. Key the cache by MCP session, the same key as the pair count
  above, and skip a client id known to be shared. Store the boolean, then drop the ids. That
  answers "same entities" without putting ids in `tool_invocations`. A digest keyed only by
  `client_id` would compare one session's `search` with another's `traverse_graph`.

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
   Project root. The 2026-12-23 review measured the other half: adding constant references and
   walking depth 3 reached a median of 169 files in this repo. Its proposal, not adopted, is
   depth 1 by default and 2 at most, with a count per role before the list. Do we want those
   edges at all?
2. Mode on `traverse_graph`, or a new `get_impact`? A mode keeps one tool and the graph view.
   A new tool keeps the general BFS stable and costs an MCP surface change plus a profile choice.
3. Where do provenance tags live? `properties.source` is taken by `rails_code_map` and by the
   skeleton's diff. A second key (`provenance`) matches the extractor's in-memory graph and leaves
   the diff alone. Is `llm` even a bucket we have, or is the real split `rails_code_map` /
   `relation_discovery` / blank?
4. What is "downstream" per relation type? Stored directions are declarer → target for
   `belongs_to`, `has_many`, `has_one`, `inherits` (subclass → superclass), and `mixes_in`.
   The first draft of this question took incoming `belongs_to` and outgoing `has_many` /
   `has_one` as the blast radius. That misses `Customer has_many :orders`: the edge points at
   `Order`, and a walk from `Order` that only follows outgoing `has_many` never sees `Customer`.
   The review splits two meanings. Code dependency ("whose source names me") is incoming for every
   type, because the declarer is the dependent, so no per-type table is required. Data dependency
   ("whose rows point at mine") is incoming `belongs_to` plus outgoing `has_many` / `has_one`.
   A code edit wants the first. A migration or a delete wants the second. `part_of` stays out of
   both. Which one is the walk, if there is a walk?
5. Which observations count as gotchas? Every active `experience` row (kind `work_log` on read),
   or only kind `issue` / `fix`? `experience` is a perspective, not a type. The review would also
   include kind `rule` on the smaller Slice B, because "never do X in this class" is the note an
   edit needs. Steve has not picked the set.
6. Depth 3 and `1/depth`: presentation on top of an unweighted BFS, or a real rank that changes
   which entities are returned under `max_entities`? The current cap is 100 by default. The
   2026-12-24 review adds that traversal visits edges in relation-id order, so a rank has to run
   before that cap or the oldest edges fill it.
7. Slice B against a stale scan: return paths that matched nothing as their own list. The
   2026-12-24 review would also match obsolete `Defined at` facts for deleted and renamed paths.
   Is the scan timestamp enough, or do agents need `HEAD`, dirty state, and branch (none of
   which we store today)?
8. Slice C in graph_mem, or in a linter? The review would drop it (see the review section). If it
   stays, who writes the layer matrix?
9. What bar does the measurement have to clear? The proposed hand-read bar is at least 5 of 20,
   and the 2026-12-24 review says only notes beyond `get_context` plus one title `search` count,
   on facts that were current when the PR opened. That bar is not agreed. The telemetry
   thresholds further up are the weaker signal, and they should not be moved after the numbers
   are in.
