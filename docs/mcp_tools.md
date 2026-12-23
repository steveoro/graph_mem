# MCP Tools Documentation

Detailed reference for GraphMem's 22 Model Context Protocol (MCP) tools.

## Overview

MCP tools in GraphMem are Ruby classes that implement operations on the knowledge graph. Each tool is accessed via JSON-RPC calls from an MCP client. The protocol is served by the official MCP Ruby SDK (`mcp` gem); tools auto-register via `ApplicationTool` inheritance, and each profile's server wraps them (see [architecture.md](architecture.md#1-mcp-interface-layer-22-advertised-tools)).

## Connection Profiles

GraphMem registers 22 tool classes and filters the catalog by connection URL:

- `/mcp` — 12 canonical context, read, and mutation tools
- `/mcp/readonly` — 9 canonical context and read tools
- `/mcp/maintenance` — all 22 canonical tools

Profiles govern call eligibility; calling a tool outside the selected profile returns the JSON-RPC
error `-32602` (`data`: `Tool not found: <name>`). The 18 hidden compatibility aliases were removed in 1.55.0 (use the canonical tools).
Profiles are selected when connecting and are not authorization boundaries.
Every tool also publishes the standard MCP `readOnlyHint`, `destructiveHint`,
`idempotentHint`, and `openWorldHint` annotations.

## MCP Apps (interactive view)

Since 1.87.0 graph_mem serves the MCP Apps extension (`io.modelcontextprotocol/ui`): a host that supports
it (Cursor today; see the host table in [protocol_compat.md](protocol_compat.md#mcp-apps)) renders the
`ui://graph-mem/graph` view when `traverse_graph` or `find_shortest_path` is called, the agent's own
calls included. Those two tools carry
`_meta.ui.resourceUri` in `tools/list`; no other tool is linked, so `search`, `get_context` and the rest
never open a view. Every client still gets the same `tools/call` result (text plus `structuredContent`),
and clients without the extension, Claude Code included, see plain tools. The view is listed in
`resources/list` on all three profiles. Settings › Feature flags › **MCP Apps views** (`mcp_apps_enabled`,
default on) turns it all off. Wire details: [protocol_compat.md](protocol_compat.md#mcp-apps). For users: the
[MCP Apps views guide](guides/mcp-apps-views.md).

**Graph mode (1.88.0).** The view draws the result that opened it with Explore's Cytoscape styles:

- `traverse_graph`: an expansion as is (the start entity has the focus border); a relation query (no
  `start_entity_id`) by loading the relations' endpoints; `include` without `relations` as nodes alone;
  `include: ["traversal"]` has nothing to draw.
- `find_shortest_path`: the path highlighted, or "no path" for `found: false`.
- At most 2,000 entities and 5,000 relations, with a "Showing N of M" note.
- **Context project** and **Root entities** load a subset without a tool result: the active project's
  `part_of` subtree (up to 1,000 entities), or the Projects and untyped entities from the paged `search`
  catalog (up to 20 pages of 100, with a "Scanned N of M" note).
- Clicking a node opens its observations and relations; **Expand 1/2**, **Path between selected** (the
  last two clicked nodes) and **Show this project** extend or replace the drawing. Fullscreen when the
  host offers it; the host's theme and colors.

**Search mode (1.89.0).** A **Graph** / **Search** switch in the view's header, which works with no tool
result:

- `search` in summary mode with a required query (catalog mode takes no filters).
- Filters: `project_id` (the projects the view already knows: drawn or found Projects and the context
  project), `entity_types`, `search_in_name` / `_type` / `_aliases` / `_observations`, and `perspective`.
- Previous / next paging, 20 hits per page, with next off on a short page (summary pages carry no total).
- A hit opens the details panel with one `get_entities` call.
- **Show as graph** draws the page's hits and the relations between them in Graph mode.
- A `search` error shows in the status line.

Everything the view does is its own read-tool call (`search`, `get_entities`, `traverse_graph`,
`find_shortest_path`, `get_context`) through the host, recorded like an agent's call (telemetry, agent
activity). It never writes and never sets the agent's active project: what it shows reaches the agent
only as a short `ui/update-model-context` summary: scope, counts and selected ids, or the query, filters
and hit ids. A host may not pass it to the model; Cursor doesn't.

**A view is not guaranteed per call.** Cursor mounts the view once per chat: a later
`traverse_graph` or `find_shortest_path` in the same chat opens no new view, and the open one doesn't
get that result. Use the view's own buttons and Search mode there, or start a new chat.

## Skills over MCP

Since 1.91.0 graph_mem can also serve its skills (`graph-mem-mcp-toolset`, and `project-scan` except on the
readonly profile) through the Skills extension (`io.modelcontextprotocol/skills`): `skills/list`, `skills/get`
and `skill://` resources with SHA-256 digests. It is off by default (Settings › Feature flags › **Skills over
MCP**, `mcp_skills_enabled`): no host we use consumes it yet, so install the skill as files
(`bin/agent-install`, `docs/quick_setup.md` §5). Off, MCP answers exactly as in 1.90.0. Wire details:
[protocol_compat.md](protocol_compat.md#skills-over-mcp).

## Standard Compatibility

All tools accept both graph_mem's native snake_case/ID-based parameters and the `@modelcontextprotocol/server-memory` camelCase/name-based conventions. A `ParameterNormalizer` layer automatically converts incoming parameters before validation:

- **camelCase keys** are converted to snake_case (e.g. `entityType` becomes `entity_type`)
- **Entity names** (strings) are resolved to integer entity IDs where an ID is expected
- **Field aliases** are normalized (`content` to `text_content`, `from`/`to` to `from_entity_id`/`to_entity_id`)
- **`operations` arrays** drive `graph_write`, `graph_edit`, and `graph_delete`

### Name resolution order

When a tool takes an entity **name** instead of an ID, resolution runs in this order:

1. The **context project** scope (`set_context` project)
2. The **global** namespace (`project_id IS NULL`)
3. A **single foreign-scope candidate** — if exactly one entity anywhere carries the name, it resolves (documented convenience; ambiguity is never guessed)
4. Several candidates → `AmbiguousReference` error listing them; retry with an `entity_id`

**Destructive-name note:** name-based arguments can reach outside your context project — `graph_delete` with `delete_entity "Foo"` under context project A can delete project B's `Foo` when B's is the only `Foo` in the graph. Prefer `entity_id` for deletes/moves/edits when precision matters.

## Recommended Session Workflow

Tools are designed to be used in four phases per session:

1. **Orient** -- `get_context` / `search` / `set_context`
2. **Recall** -- `search` / `get_entities` / `traverse_graph`
3. **Work** -- Execute the task, consulting the graph as needed
4. **Persist** -- `graph_write` / `graph_edit` / `graph_delete`

The server's `instructions` (sent in the `initialize` result, `GraphMem::McpInstructions`)
state this workflow for the agent: use graph_mem in every coding task in any repository; first
call `get_context` (then `search` and `set_context` when no project is active, and `get_entities`
for the project's Conventions and "User Preferences"); `search` before choosing a convention or
first editing a file; save corrections and verified fixes with `graph_write` before the final
reply. The readonly profile's text drops the save step.

The same workflow is available through MCP prompts: `orient`, `recall` (with a
required `topic`), and `persist`. `persist` is not served on the readonly
profile (`/mcp/readonly`, or stdio with `GRAPH_MEM_MCP_PROFILE=readonly`); it
is omitted from `prompts/list` and `prompts/get` answers "Prompt not found".

**Where facts go (1.96.1).** The `persist` prompt's step 4 and the skill's "Persist" section give the
same placement rules:
- user preferences on the global "User Preferences" entity, project conventions on
  "<Project> Conventions", and every other fact on the most specific existing entity it is about, not
  on the Project entity;
- a **source fact** (tag `source-fact`, one per statement changed in a README or doc, with a
  `docs:<path>` source; the skill also allows `official:<url>` and a `replaces:<old term>` tag) on the
  entity the changed statement is about: search for
  it, and create it `part_of` the Project if it doesn't exist. The Project entity only takes a
  statement about the whole project;
- a shallow tree: Project → Component or Feature → Task or Issue, three levels at most. An Issue goes
  `part_of` its component, and its fix is a PossibleSolution that `solves` it.

Why: a fact held by the Project root reads, by its keyword path, as about the whole project, so
"Outdated by a fact" can't tell a root-held source fact from the root's other facts. Before 1.96.1 the
skill put every source fact on the root. The prompt's description, the only part `prompts/list`
returns, is unchanged.

## Successful Tool Metadata

Every successful tool result includes `version` and, where useful,
`next_move`. Calls made without an active project also include a compact
`context: { status: "none", next_move: ... }` banner. FastMCP `_meta` mirrors
`graphMemVersion` and `contextStatus`.

All 12 default-profile tools advertise a post-envelope `outputSchema` and
return the same JSON object in both `structuredContent` and
`content[0].text`. Maintenance-only and hidden compatibility tools remain
text-only during the staged rollout. Tool errors remain `isError: true` JSON
text and do not claim conformance to success output schemas.

## Context Scoping (2 advertised tools)

Context scoping allows search tools to **boost** entities related to the active project. Since project-scoped names landed, the scope is an indexed `project_id` lookup (the project member set) — it is **not** capped, and `scope_truncated` is always `false` (`scope_max_entities` is always `null`; both fields remain for response compatibility). When a context is set via `set_context`, `search` prioritizes in-context query matches (cross-project results still appear, but ranked lower).

Context is stored per MCP client in the `agent_contexts` table, keyed by the `X-MCP-Client` request header. Agents without the header share the `"default"` bucket.

#### `set_context`
- **Description:** Set this MCP client's active project so `search` boosts in-context matches without hard-filtering results. Pass required `entity_id` as an integer/name, or null to clear context.
- **Parameters:**
  - `entity_id` (integer, string, or null; required): Project ID/name, or null for global scope.
- **Response:** `{ status, entity_id, entity_name, entity_type }`, plus `warning` and `next_move` when this client id appears to be shared by more than one agent (see [Shared client ids](#shared-client-ids))

#### `get_context`
- **Description:** Read this MCP client's active project context (entity and scope fields, or status no_context); auto-clears if the project entity is gone. Use `set_context` with null to clear it.
- **Parameters:** None
- **Response:** `{ status, entity_id, entity_name, entity_type, description, context_set_at, scope_entity_count, scope_truncated, scope_max_entities }` or `{ status: "no_context" }`, plus `topics` when the project has [topic labels](#topic-labels-on-read) (`{ aspects, themes }`, the ten of each on the most active facts, as `{ label, facts, entities }`), and `warning` and `next_move` when this client id appears to be shared (see [Shared client ids](#shared-client-ids))

#### Shared client ids

Context is stored per `X-MCP-Client` value, so two agents sending the same value share one
`agent_contexts` row and silently rescope each other whenever either calls `set_context`.

GraphMem detects this two ways and adds `warning` plus `next_move` to the `set_context` and
`get_context` responses:

- **Context change conflict** — `set_context` overwrites a *different* project that was set under
  the same client id within the last 5 minutes. Works on every transport.
- **Concurrent session** — a different `Mcp-Session-Id` called a tool under the same client id
  within the same window. Only available over Streamable HTTP (stdio has no session id).

The fix is always the same: give each agent its own `X-MCP-Client` header value.

## Graph Mutation (3 tools)

#### `graph_write`
- **Description:** Atomically create up to 50 entities, observations, and relations through type-discriminated `operations`; the former three-array bulk format is also accepted.
- **Operation types:** `create_entity`, `create_observation`, `create_relation`.
- **Source convention:** `source` in the form `"<client>/<model>: <task>"` (e.g. `"claude-code/opus: release task"`). The audit log shows the prefix as part of the "claimed" identity and the task as the row's Reason (1.65.0); the actor is always `mcp:graph_write`.
- **Duplicate policy:** Any possible entity or relation duplicate prevents the
  entire batch and returns `{ status: "possible_duplicate", kind,
  operation_index, submitted, candidates, next_move }`.
- **Soft vocabularies:** `entity_type` and `relation_type` schemas publish
  canonical `examples`. Novel values remain valid; likely misspellings add a
  non-blocking `type_hint` to the created result.
- **Relation types are normalized on write** (see
  [Relation Type Canonicalization](#relation-type-canonicalization)): the
  created relation holds, and the result returns, the canonical or folded type,
  not the spelling you sent. `"Has Many"` is stored as `has_many`; a synonym
  such as `calls_method` comes back as `calls`. No parameter or schema changes.
- **Relation dates and reactivation (R2-2):** `create_relation` takes `valid_from` and `valid_until`. A
  relation date is a date alone (`2026-06-15`, read as midnight UTC) or an ISO 8601 date-time; any other
  value (`"soon"`, an impossible day such as `2026-02-30`, `15/06/2026`, a number) fails the batch as
  invalid arguments, never stored as no date or as another day (1.97.0, the same rule on
  `graph_delete`'s `end_relation` and the REST API). A `valid_until` before `valid_from` fails the batch.
  Observation dates are read as before. Re-adding an ended relation
  reactivates its row instead of answering `possible_duplicate`: the result adds
  `reactivated: { ended_at, ended_reason, valid_until }` (the end it undid) and the summary counts
  `relations_reactivated`. See [Relation lifecycle](#relation-lifecycle).
- **Labels and fixes:** `create_observation` takes `topics` (label names) and `fixes` (the ids of the facts it
  resolves). See [Labels and fixes on write](#labels-and-fixes-on-write).

#### `graph_edit`
- **Description:** Atomically update entities and observations, including observation supersession.
- **Operation types:** `update_entity`, `update_observation`.
- **Concurrent writers:** if a merge, an undo or another edit changes a row this edit is waiting on, the edit is retried (up to 3 times) and lands after that writer. If it still can't, it fails with a retriable `concurrency` error (`code: "concurrent_write"`) and nothing is edited: retry shortly.

#### `graph_delete`
- **Description:** Atomically delete entities/relations, obsolete observations, or merge entities. Per-operation audit reasons remain enforced.
- **Project roots:** `delete_entity` on a `Project` is refused on `/mcp` (`code: "project_delete_needs_maintenance"`) and allowed on `/mcp/maintenance` (or stdio with `GRAPH_MEM_MCP_PROFILE=maintenance`) once no entity is scoped to it; with members it is refused everywhere (`code: "project_has_members"`, re-parent or delete them first). If an observation or relation is added to the Project while it is being deleted, the delete fails with the retriable `code: "project_changed_during_delete"` (category `concurrency`): retry once. The delete clears every `X-MCP-Client` context that pointed at the project. Merging a Project away stays refused.
- **Operation types:** `delete_entity`, `delete_observation`, `delete_relation`, `end_relation`, `merge_entities`.
- **`end_relation` (R2-2):** `relation_id` and `reason` (required), `valid_until` (optional, when it stopped holding: a date alone such as `2026-03-31`, read as midnight UTC, or an ISO 8601 date-time; any other value is invalid arguments). Ends a relation that was true and no longer is; `delete_relation` stays the operation for a wrong edge. A `part_of` is refused (a validation error whose `next_move` says how to move the entity); an ended relation answers "already ended" with nothing written. The summary counts `relations_ended`. See [Relation lifecycle](#relation-lifecycle).
- **Busy membership lock:** answered as a `concurrency` error with `retriable: true` (since R2-2): retry shortly.
- **`delete_entity` and the hierarchy (1.93.1):** the entity's `part_of` children move one level up, under the deleted entity's own parent, with their subtrees, and stay in the same project. When it had no parent they become global. The batch is refused with nothing changed (a validation error) when a name is already taken in the scope the children move to, which can only happen at global scope. A child parked under it by a `reference_stub` edge is not moved. The result keeps its keys; where the children went is not reported. The operator can undo it for 30 days (1.103.0).
- **`merge_entities` and the hierarchy (1.93.1):** the target keeps its own relationships and its parent, and every `part_of` child of the source moves to the target. The source's own parent edge is dropped when the target already has a parent (or re-pointing it would make a cycle); when the target has none it takes the source's, and the target and its subtree move into that project. Undo restores both edges. A name already taken in a scope something moves to refuses the merge as a validation error, with nothing merged. The same rule applies to the dream-state auto-merge, REST `merge_into` and Explore.
- **`summary.relations_deleted`:** rows actually removed, net of the edges the batch created. Deleting an entity that has `part_of` children removes its own edges and adds one edge per child under its parent, so the count is what the graph lost, not the number of edges the entity had.

All three tools accept at most 50 logical operations and return `{ mode: "batch", status,
results, summary }`. Any failed operation rolls back the full batch.

Every batch (and every merge) is recorded as a change set, so the operator can undo it from the web
UI or the console for 30 days (merges: 7). That includes an entity delete since 1.103.0. Batches that mix a
merge with other writes are recorded but can't be undone. Agents can't undo: there is no MCP tool for it.

### Relation lifecycle

Since R2-2 a relation can end (`docs/plans/done/relation-lifecycle-plan.md`). An ended relation is history:
the row stays, with `status: "ended"`, `ended_at` (when graph_mem learned it), `ended_reason` and, when
a review apply found what replaced it, `superseded_by_id`. `valid_from` / `valid_until` say when it held
in the world, on any relation; temporal recall (`occurred_after`, `occurred_before`, `as_of`) still reads
observations only.

- **Ending:** `graph_delete` `end_relation`, or applying a `relation_review` row. A `part_of` is never ended.
- **Reactivating:** `graph_write` `create_relation` of the same triple (one row per edge; the audit log keeps the earlier end).
- **Reading:** `traverse_graph` and `get_entities` hide ended relations unless `include_ended: true`;
  `find_shortest_path`, `search` (subgraph relations and ranking), `summarize`, `detect_contradictions` and
  the `memory_relations`, `memory_entities` and `memory_graph` resources always do. `get_graph_stats`
  counts every relation and reports `totals.ended_relations`.
- **Payload keys:** a relation carries `status`, `ended_at`, `ended_reason` only when ended,
  `superseded_by_id` only when known, and `valid_from` / `valid_until` only when set. An active relation
  with no dates reads as before.

## Observation Management (2 tools)

#### `rank_observations`
- **Description:** Return one known entity's observations sorted by trust_score (most reliable first). Pass required `entity_id` (integer; also accepts entity name); optional `include_obsolete` (bool, default false), `limit` (integer, default all), `query` (string; relevance then trust). Do not use when you also need relations or entity metadata; use `get_entities` instead. Do not use for opposing observation pairs; use `detect_contradictions` instead. Do not use to find observations across entities by keyword; use `search` instead. Do not use for a topic answer; use `summarize` instead.
- **Parameters:**
  - `entity_id` (integer, required): The ID of the entity. Also accepts entity name (string).
  - `include_obsolete` (boolean, optional, default: false): Include obsolete and superseded observations in the ranking.
  - `limit` (integer, optional): Maximum number of observations to return.
  - `query` (string, optional): Rank by query relevance before trust.

#### `detect_contradictions`
- **Description:** Scan an entity's active observations and 1-hop related observations for semantically similar pairs with opposite polarity; returns candidates and stores a contradictions MaintenanceReport. Pass required `entity_id` (integer; also accepts entity name); optional `max_distance` (float, default 0.35), `max_results` (integer, default 20). Does not merge or delete. Do not use for trust ranking; use `rank_observations` instead. Do not use for duplicate entities; use `suggest_merges` instead. Do not use to read stored reports; use `get_maintenance_reports` instead. Do not use to resolve a conflicting fact; use `update_observation` or `delete_observation` instead.
- **Parameters:**
  - `entity_id` (integer, required): The ID of the entity. Also accepts entity name (string).
  - `max_distance` (number, optional, default: 0.35): Maximum cosine distance threshold (smaller = stricter).
  - `max_results` (integer, optional, default: 20): Maximum candidate pairs to return.
  - `mode` (string, optional, 1.64.0): `contradictions` (default; the answer is unchanged) or `outdated_by_fact`.
  - `fact_observation_id` (integer, `outdated_by_fact` only, required there): an active source fact (tag `source-fact`) of `entity_id`.
  - `terms` (array of strings, `outdated_by_fact` only): up to 5 search terms, 2-100 characters each, besides the fact's `replaces:` tags.
  - `seed_review` (boolean, `outdated_by_fact` only, default: true): seed the proposals as `fact_supersede` review rows. With `false` nothing is written, and pairs that already have a row aren't sent to the judge.
  - In `outdated_by_fact` mode `max_results` is at most 50 and `max_distance` is ignored. Pairs that already have a pending row or a dismissal are skipped (`already_known` counts them). A pair the keyword paths call unrelated is neither judged nor proposed unless one of the terms matched it, and since 1.96.1 neither is a pair of facts on one entity that mention no entity and share no LLM word (no parameter or schema change). With the LLM judge on, one call waits for at most 2 judge batches (16 candidates); the rest are counted in `unjudged_over_cap` (so they can be told from LLM-off ones) and judged later by a background `FactSupersedeJob`; since 1.82.0 only a same fact with a different detail also comes back now as an `unjudged` proposal. The job re-judges pending `unjudged` rows whenever the LLM is usable (a `superseded` verdict refreshes the row; `still_valid` or `unrelated` dismisses it without suppression). Any of the three fact arguments without the mode, or a fact that isn't an active source fact of the entity, is an argument error with a `next_move`.
- **Review rows:** the default mode only reports. Contradiction review rows come from the scheduled stale scan alone; apply one with `apply_maintenance_review` and `action_params.keep_observation_id`.
- **`outdated_by_fact` response:** `mode`, `entity_id`, `name`, `fact_observation_id`, `searched` (false: no vectors and no terms), `judged`, `unjudged_over_cap`, `candidate_count`, `kept_by_guard`, `already_known`, `proposal_count`, `seeded_count` and `proposals` (`observation_id`, `entity_id`, `entity_name`, `project_id` (null when the entity has no project), `content`, `verdict` (`superseded` or `unjudged`), `confidence`, `reason`, `replacement`, `guard`, `guard_reason`, `signals`, `review_row_id`). It searches the fact's project only and never writes observations; apply a row with `apply_maintenance_review`.

## Search & Query Tools (3 tools)

#### `search`
- **Description:** Select the mode from the presence of `query`, `include`, the topic filters and `list_topics`, always returning a hash with `mode`.
- **Parameters:**
  - `query` (string, optional): Provide for summary or subgraph mode. Omit for catalog mode, or for topics mode with `topics`, `kinds` or `subtree_entity_id`.
  - `include` (array, optional): `observations` and/or `relations`; either selects subgraph mode.
  - `page` (integer, optional, default: 1): Page number.
  - `per_page` (integer, optional, default: 20, max: 100): Results per page.
  - `limit` (integer, optional): Legacy alias for `per_page`; ignored when `per_page` is present.
  - `search_in_name`, `search_in_type`, `search_in_aliases`, `search_in_observations` (boolean, optional, default: true): Which fields the query is matched against, in both summary and subgraph modes (summary mode used to ignore them). At least one must stay on. In summary mode, turning off name, type and aliases also skips the entity-vector channel (the entity embedding is built from those fields); turning off observations skips the observation-vector channel.
  - `project_id` (integer, optional): Only entities in this Project: the Project entity itself and its members. Must be the id of a Project root.
  - `entity_types` (array of strings, optional): Only entities of these types: 1-20, exact and case-insensitive; an unknown type matches nothing; `[]` is the same as omitting it.
  - `topics` (array of strings, optional): Only what carries one of these [topic labels](#topic-labels-on-read), itself or through its entity (1-10 labels of up to 40 characters); `[]` is the same as omitting it.
  - `kinds` (array of strings, optional): Only facts of these kinds (`rule`, `how_it_works`, `decision`, `location`, `fix`, `issue`, `work_log`), and only entities that hold one.
  - `subtree_entity_id` (integer, optional; also accepts a name): Only this entity and its active `part_of` descendants, at most 1,000 (`retrieval.filters.subtree_truncated` past that).
  - `list_topics` (boolean, optional, default: false): Return the labels in use instead of entities ([the label lookup](#the-label-lookup)). Takes only `query`, `project_id`, `page` and `per_page`.
  - `occurred_after` / `occurred_before` (string, optional): ISO 8601 bounds enabling the temporal recall channel (see [Temporal recall](#temporal-recall)).
  - `as_of` (string, optional): ISO 8601 point-in-time window; cannot be combined with `occurred_after`/`occurred_before`.
  - `perspective` (string, optional): Observation perspective hard filter — `world` surfaces only factual observations, `experience` only work-log entries; omitted returns both.
  - `max_tokens` (integer, optional): Pack ranked results under an estimated token budget (~4 chars/token); adds `retrieval.token_budget` diagnostics.
- **Responses:**
  - Summary: `{ mode: "summary", results, pagination, retrieval }`
  - Subgraph: `{ mode: "subgraph", entities, pagination, retrieval, relations? }`; observations are included on entities only when requested.
  - Catalog: `{ mode: "catalog", entities, pagination }`
  - Topics: `{ mode: "topics", results, pagination, retrieval, topics_unknown?, relations? }` (no `query`, with `topics`, `kinds` or `subtree_entity_id`): the entities that pass, those with the most matching facts first. Each row has `entity_id`, `name`, `entity_type`, `project_id`, `topics`, `topic_facts` (its matching active facts; every active one with a subtree only) and, once written, the `summary` of the first label asked for. `include` adds the matching `observations` to each row, and the active `relations` between the page's entities. `project_id`, `entity_types`, `perspective` and `max_tokens` apply; temporal bounds still need a `query`.
  - Topic list: `{ mode: "topic_list", results, pagination, retrieval }` ([the label lookup](#the-label-lookup)).
- **Filters:** `project_id`, `entity_types` and `search_in_*` apply inside every channel before ranking (text, entity vectors, observation vectors, the temporal channel and its fallback, and subgraph candidates), so `page`/`per_page` page through the filtered ranking, `perspective` stays an independent observation filter, a temporal window ranks within the filtered entities and `max_tokens` packs the filtered page. They are hard filters, unlike the active context, which only boosts. When any of them narrows something, `retrieval.filters` echoes `{ project_id, entity_types, search_in }`, with `topics`, `kinds` and `subtree_entity_id` when given; with all of them omitted the response is exactly as before. Errors (`category: "validation"`): `project_id must be the id of a Project entity.`, `entity_types must be a list of 1 to 20 non-blank entity types.`, `At least one search field (name, type, aliases, observations) must be enabled.`, and, in catalog mode (no `query`), `project_id and entity_types require a query.`
- **Temporal diagnostics:** when a temporal window applies (explicit params or parsed from `query`), `retrieval.temporal` reports the resolved `occurred_after`/`occurred_before`/`as_of`; `retrieval.token_budget` reports `{ max_tokens, estimated_tokens, truncated }` when `max_tokens` is passed.

#### `get_entities`
- **Description:** Retrieve one or more known entities with observations and an explicit relation projection. One unique ID defaults `relations` to `all`; multiple IDs default to `internal`.
- **Parameters:**
  - `entity_ids` (array, required): Entity IDs or resolvable names, returned in input order.
  - `relations` (string, optional): `all` incident edges or only `internal` edges.
  - `include_ended` (boolean, optional, default: false): Also return ended relations (R2-2).
  - `include_obsolete` (boolean, optional, default: false): Include obsolete and superseded observations.
  - `include_ranked` (boolean, optional, default: false): Sort observations by trust score descending.
  - `query` (string, optional): Rank observations by query relevance before trust.
  - `observation_limit` (integer, optional): Return at most this many observations per entity.
  - `occurred_after` / `occurred_before` (string, optional): ISO 8601 bounds restricting returned observations to a temporal window (see [Temporal recall](#temporal-recall)).
  - `as_of` (string, optional): ISO 8601 instant observations must cover; cannot be combined with `occurred_after`/`occurred_before`.
  - `perspective` (string, optional): Observation perspective hard filter — `world` surfaces only factual observations, `experience` only work-log entries; omitted returns both.
  - `topics` (array of strings, optional): Only facts with one of these [topic labels](#topic-labels-on-read), their own or their entity's (1-10). Applies before `query`, `observation_limit` and `max_tokens`.
  - `kinds` (array of strings, optional): Only facts of these kinds, as in `search`.
  - `max_tokens` (integer, optional): Pack entities then relations under an estimated token budget (~4 chars/token); adds `token_budget` diagnostics to the response.
- **Response:** `{ entities, relations, missing_entity_ids, relation_scope, topics_unknown?, token_budget? }`. An entity with labels also has `topics`, and one with more than 20 active facts `topic_outline` ([topic labels](#topic-labels-on-read)).
- **Relation cap (R2-2):** at most 100 relations per requested entity, with or without `include_ended`
  (active ones first, then by id). An entity past the cap carries `relations_truncated: true` and
  `relations_total`, and the response's `next_move` points to `traverse_graph` with `from_entity_id` /
  `to_entity_id` and `relation_types`, which lists edges without a cap. An edge between two entities
  both past the cap can be missing.

#### `summarize`
- **Description:** Summarize what the knowledge graph knows about a topic with deterministic source-backed evidence (optional LLM synthesis). Pass required `query` (string); optional `entity_id` (integer), `max_results` (integer, default 10), `max_observations` (integer, default 20), `observations_per_entity` (integer; 0 disables cap), `max_depth` (integer, default 0), `include_sources` (bool, default true), `scope` (string: context or global), `style` (string: concise or detailed). Do not use for match listings; use `search` instead. Do not use to inspect one known entity; use `get_entities` instead. Do not use for a structural neighborhood; use `traverse_graph` instead. Do not use for numeric health metrics; use `get_graph_stats` instead.
- **Parameters:**
  - `query` (string, required): The topic or question to summarize.
  - `entity_id` (integer, optional): Scope summarization to a single entity.
  - `max_results` (integer, optional, default: 10): Maximum entities to retrieve before ranking observations.
  - `max_observations` (integer, optional, default: 20): Maximum observations to include.
  - `max_depth` (integer, optional, default: 0): Optional graph traversal depth from matched entities.
  - `include_sources` (boolean, optional, default: true): Include source entity and observation IDs.
  - `scope` (string, optional, default: `context` when a project context is active, otherwise `global`): `context` hard-filters retrieval to the active project's recursive `part_of` subtree; `global` searches the full graph.
  - `style` (string, optional, default: `concise`): `concise` or `detailed`.
  - `occurred_after` / `occurred_before` (string, optional): ISO 8601 bounds restricting evidence to a temporal window (see [Temporal recall](#temporal-recall)).
  - `as_of` (string, optional): ISO 8601 instant evidence must cover; cannot be combined with `occurred_after`/`occurred_before`.
  - `max_tokens` (integer, optional): Cap the serialized evidence payload under an estimated token budget (~4 chars/token); adds `retrieval.token_budget` diagnostics.
- **Response fields:** `query`, `summary`, `generation_mode`, `generated_by`, `fallback_reason`, `scope`, `entity_count`, `observation_count`, `observations`, `sources`, `retrieval`
- **Retrieval diagnostics:** `scope_truncated`/`scope_max_entities` are vestigial (always `false`/`null` — project scope is an uncapped `project_id` lookup); `temporal` echoes the resolved window; `token_budget` reports packing when `max_tokens` is passed.

## Temporal recall

Read tools accept an optional temporal window that operates on *occurred time*,
using the existing observation columns — no new fields required:

- **Dated observations** (with `valid_from` and/or `valid_until`) match when
  their validity span intersects the window; open bounds count as infinite.
- **Undated observations** fall back to their retention time (`created_at`) —
  when the fact was learned. This mirrors the occurred-vs-mentioned split used
  by memory systems like Hindsight: `valid_*` = occurred, `created_at` =
  mentioned.
- `as_of` is a point window: dated observations must contain the instant;
  undated ones must have been retained by it. Note `as_of` only sees
  **currently active** observations — it is not a historical snapshot of the
  graph (obsoleted/superseded observations stay excluded).
- All temporal bounds are strict ISO 8601: `YYYY`, `YYYY-MM`, `YYYY-MM-DD`, or
  `YYYY-MM-DDTHH:MM[:SS][Z|±HH:MM]` — anything else is a validation error
  (`"invalid temporal bound (expected ISO 8601)"`). Bare year/month fragments
  widen to their covered period (`occurred_before: "2026-02"` means the end of
  February; `as_of: "2026"` means the end of 2026).
- A date-only bound (`"2026-01-31"`) is read as the start of that day for
  `occurred_after` and the end of that day for `occurred_before`/`as_of`, so a
  month boundary pair covers the whole month like the equivalent phrase.
  Date-only bounds are interpreted in the server's time zone (UTC) — pass a
  full ISO datetime with an offset for zone-exact bounds.

Two ways to apply a window:

1. **Explicit params** — `occurred_after`, `occurred_before`, `as_of` (ISO 8601)
   on `search`, `get_entities`, `summarize`, and the REST
   `GET /api/v1/memory_entities/search` and `POST /api/v1/summarize` endpoints.
2. **Query phrases** — `TemporalQueryParser` understands temporal expressions
   inside `query` itself: `"in October 2026"`, `"during 2024"`, `"2026-08"`,
   `"Q3 2026"`, `"last week"`, `"past 6 months"`, `"last spring"`,
   `"since 2025"`, `"since yesterday"`, `"between 2024 and 2025"`,
   `"as of 2026-06-01"`, etc. A bare year alone (e.g. just `"2024"`) is
   ignored — too likely an entity name. Month names come from a closed list,
   cue words need word boundaries, and seasons require a qualifier or a year —
   `"market"`, `"login 2024"`, `"2048-bit"` and `"spring boot config"` do not
   parse. Seasons map to northern-hemisphere astronomical spans
   (spring ≈ Mar 20–Jun 20, summer ≈ Jun 21–Sep 22, autumn/fall ≈ Sep 23–Dec 21,
   winter ≈ Dec 22–Mar 19; `this <season>` and `last <season>` without a year
   use the current or most recent span).
   Explicit params win over parsed phrases.

   Question filler words ("what", "changed", "tell me about", "show", …) are
   ignored when judging whether a date-windowed query is time-only, so
   `"what changed in august 2026"` searches by time alone. A few content-bearing
   words are filler too — `new`, `update`, `list`, `all`, `recent` — so
   `"update in august 2026"` is treated as a time-only query; search for the
   term itself without a date phrase to match on it.

When a window applies it does two things: adds a **temporal channel** to hybrid
search and **filters the observation payloads** in subgraph/fetch responses.
The channel re-weights entities that already matched the text/vector channels —
a window never injects unrelated entities next to a text hit; a query that is
*nothing but* a temporal phrase (`"what changed in October 2026"`) searches by
time alone, with the temporal channel as the base result set. The matched
phrase is stripped from the text used for lexical/vector matching, so
`"alpha in August 2026"` searches for "alpha" plus the window — and a
closed set of question filler words (`what`, `changed`, `happened`, `tell`,
`me`, `the`, `any`, `recent`, `stuff`, `learned`, …) is also ignored when
what remains would otherwise be meaningless: `"what changed in October 2026"`
leaves only filler, so it counts as time-only too. When a window is present
and residual terms match nothing at all, retrieval falls back to the time-only
listing instead of returning an empty page — reported as
`retrieval.temporal.fallback: "temporal_only"`. The resolved
window (and any matched phrase) is echoed back as `retrieval.temporal`.
Entities whose observations all fall outside the window still appear in
subgraph/fetch responses — with an empty `observations` list when nothing
matches the window.

### Token budget

All the same read tools accept `max_tokens` (integer 1–100_000, validated
strictly — digit strings like `"100"` coerce, anything else such as `"0x10"`,
`5.7`, `"1e3"` or `"+5"` is rejected): ranked payload items are packed in
order until the next item would exceed the estimate (~4 chars/token over the
serialized items, deterministic — no tokenizer dependency). Whole items only:
an item that cannot fit is dropped, never cut mid-item.

The budget applies to the page you asked for, not the whole ranked list —
the page slice is taken first, then packed. Items that don't fit on this
page do not move to the next one: next page, next pack. The surrounding
response envelope (mode, pagination, retrieval diagnostics) is estimated
once and counted against the budget as `envelope_tokens`, so a response
can't overrun because its own skeleton was free. When items were dropped
from the requested page, `retrieval.token_budget` reports
`{ max_tokens, estimated_tokens, truncated, dropped_on_page, ... }` and
`retrieval.next_move` suggests how to see the dropped ranks
("lower per_page or raise max_tokens"). Relations are only
dropped when an endpoint entity was removed by the budget itself — edges to
entities outside the fetched set stay (the far endpoint still exists). On
`summarize` the budget is applied to the evidence *before* the summary text,
sources and LLM prompt are built.

The budget estimate also reserves room for the MCP response wrapper
(`version`, `next_move`, and a `context` block when no project context is
active). Budgets below roughly 200 tokens can be smaller than the envelope
alone — the response is then flagged `truncated` with zero items even though
it exceeds the estimate; treat ~200 as the minimum useful `max_tokens`.

## Graph Traversal (2 tools)

These tools perform structural graph queries. `direction` is one of `outgoing`
(source -> target), `incoming` (target <- source), or `both` (default).

#### `traverse_graph`
- **Description:** Perform bounded BFS when `start_entity_id` is supplied, or query edges directly using endpoint/type filters. With no start or filters, returns all relations.
- **Parameters:**
  - `start_entity_id` (integer, optional): The entity to start BFS from. Also accepts entity name.
  - `from_entity_id`, `to_entity_id` (integer, optional): Direct edge filters.
  - `relation_type` (string, optional): Singular relation-type filter.
  - `max_depth` (integer, optional, default: 2, max: 5): Maximum number of hops to expand.
  - `direction` (string, optional, default: `both`): One of `both`, `outgoing`, `incoming`.
  - `relation_types` (array of strings, optional): Restrict traversal to these relation types (canonicalized).
  - `max_entities` (integer, optional, default: 100, max: 1000): Maximum number of entities to return.
  - `include` (array, optional): Any of `entities`, `relations`, and `traversal`.
  - `include_ended` (boolean, optional, default: false): Also return and walk ended relations (R2-2); without it they are neither returned nor walked.
- **Response:** BFS defaults to `{ entities, relations, traversal }`; relation-query mode defaults to `{ relations }`.
- **Caller lookup:** to list an entity's callers, use `direction: "incoming"` with `relation_types: ["calls"]`. There is no `get_callers` tool — the dedicated tool is permanently dropped in favor of this recipe.

#### `find_shortest_path`
- **Description:** Find the shortest hop-count path between two entities. Pass required `from_entity_id` and `to_entity_id` (integer; also accepts entity name); optional `max_depth` (integer, default 2, max 5), `direction` (both|outgoing|incoming, default both), `relation_types` (array of strings). Returns ordered path entities and relations, or found false when none exists within max_depth. Do not use for a full neighborhood from one start; use `traverse_graph` instead. Do not use for 1-hop filters; use `traverse_graph` instead. Do not use for keyword lookup; use `search` instead.
- **Parameters:**
  - `from_entity_id` (integer, required): Source entity. Also accepts entity name (string).
  - `to_entity_id` (integer, required): Target entity. Also accepts entity name (string).
  - `max_depth` (integer, optional, default: 2, max: 5): Maximum number of hops to search.
  - `direction` (string, optional, default: `both`): One of `both`, `outgoing`, `incoming`.
  - `relation_types` (array of strings, optional): Restrict traversal to these relation types (canonicalized).
- **Response:** `{ found, hop_count, direction, entities: [...], relations: [...] }`. When no path exists within `max_depth`, `found` is `false`, `hop_count` is `null`, and `entities`/`relations` are empty. A path never goes through an ended relation (R2-2).

## Batch & Maintenance Tools (7 tools)

#### `suggest_merges`
- **Description:** Live vector scan of duplicate entities; returns pairs and does not merge. Pass optional `threshold` (float, default 0.3 cosine distance), `limit` (integer, default 20), `entity_type` (string). Do not use to execute a merge; use `merge_entities` instead. Do not use for queued dream-state review rows; use `list_maintenance_review` instead. Do not use for observation polarity conflicts; use `detect_contradictions` instead. Do not use for compaction job status; use `dream_state_status` instead.
- **Parameters:**
  - `threshold` (float, optional, default: 0.3): Maximum cosine distance (0 = identical, 1 = unrelated).
  - `limit` (integer, optional, default: 20): Maximum suggestions.
  - `entity_type` (string, optional): Filter to a specific entity type.
- **Response:** Array of `{ entity_a, entity_b, cosine_distance, recommendation }`
- **Time budget (1.98.0):** a call stops scanning after `suggest_merges_time_budget_seconds` (Settings › Embeddings, default 30 s); `next_move` then starts with "Scan stopped after the time budget: N of M entities checked." and the suggestions are the pairs found so far. No new field. The operator setting `suggest_merges_mode` (default `exact`) can switch the per-entity lookup to the HNSW index (`ann`): faster, may miss a close pair.

#### `dream_state_status`
- **Description:** Report the live dream-state compaction job (status, phase, cursor, stats, timestamps). Takes no arguments. Do not use for stored report documents; use `get_maintenance_reports` instead. Do not use for individual review-queue rows; use `list_maintenance_review` instead. Do not use for graph health totals; use `get_graph_stats` instead. Do not use for an on-demand duplicate scan; use `suggest_merges` instead.
- **Parameters:** None

#### `get_maintenance_reports`
- **Description:** Read stored maintenance report documents, not paginated review rows. Pass optional `report_type` (orphans, duplicates, compaction_review, embedding_maintenance, contradictions, or scan_review; omit for the latest of each type) and `limit` (integer, default 5, max 30). Do not use for paginated item_id rows; use `list_maintenance_review` instead. Do not use to apply or dismiss a row; use `apply_maintenance_review` or `dismiss_maintenance_review` instead. Do not use for live compaction job status; use `dream_state_status` instead. Do not use for a live duplicate scan; use `suggest_merges` instead.
- **Parameters:**
  - `report_type` (string, optional): One of `orphans`, `duplicates`, `compaction_review`, `embedding_maintenance`, `contradictions`, `scan_review`. Omit to get the latest report of each type.
  - `limit` (integer, optional, default: 5, max: 30): Maximum number of reports to return (applies when `report_type` is given).
- **Response:** `{ reports: [{ id, report_type, created_at, data }], total }`

#### `apply_maintenance_review`
- **Description:** Apply a queued maintenance-review row (merge, relationship proposal, orphan parent, or relation integrity). Pass required `item_id` (string UUID); optional `report_type` (string, default compaction_review), `dry_run` (bool, default false), `action_params` (hash). Do not use without a queue item_id; use `list_maintenance_review` first. Do not use to skip, ignore, or restore without applying; use `dismiss_maintenance_review` instead. Do not use to merge two known entity ids outside the queue; use `merge_entities` instead.
- **Parameters:**
  - `item_id` (string, required): Maintenance report row UUID.
  - `report_type` (string, optional, default: `compaction_review`): Report type that owns the row.
  - `dry_run` (boolean, optional, default: false): When true, validate and preview without applying. Since 1.58 the answer carries `preview`: `{ ok, effects, warnings, undo }`, what applying would do (the same lookups, no writes).
  - `action_params` (object, optional): Optional overrides for merge/relation/orphan endpoints; for a `contradiction` row, `keep_observation_id` (one of its two observations) is required: that one is kept and the other is marked obsolete. For a `fact_supersede` row (1.64.0): `fact_action` (`supersede` or `retire`) and `replacement` (text); without them it supersedes with the judge's replacement, or retires when there is none. The apply re-checks the fact, the project and the legacy guard, and records `outdated_by`.
- **Response:** Apply result hash (`success`, `message`, kind-specific fields such as `deleted_relation_ids`, and since 1.58 `change_set_uuid`, `undoable`, `not_undoable_reason`), or a dry-run preview with `kind` and `payload`.

#### `list_maintenance_review`
- **Description:** List paginated maintenance-review queue rows (including item_id) for later apply or dismiss. Pass optional `report_type` (string, default compaction_review), `status` (active, dismissed, approved, ignored, or expired; default active), `kind` (string, e.g. entity_merge or orphan_parent), `page` (integer, default 1). per_page is not an input. Do not use for whole report documents; use `get_maintenance_reports` instead. Do not use to apply a row; use `apply_maintenance_review` instead. Do not use to dismiss, ignore, or restore a row; use `dismiss_maintenance_review` instead. Do not use to merge two known entity ids; use `merge_entities` instead.
- **Parameters:**
  - `report_type` (string, optional, default: `compaction_review`): Report type that owns the rows.
  - `status` (string, optional, default: `active`): Row status filter: `active`, `dismissed`, `approved`, `ignored`, `expired`.
  - `kind` (string, optional): Row kind filter, e.g. `entity_merge` or `orphan_parent`.
  - `page` (integer, optional, default: 1): 1-based page. Response `per_page` is fixed at 50.
- **Response:** `{ report_type, status, kind, page, per_page, total_count, total_pages, items: [{ item_id, kind, status, payload, ... }] }`
- **Review kinds:** among the kinds you can filter on, `relation_retype` (1.93.0) is a stored relation type that canonicalizes to `part_of`. Its `payload` has `operation` (`"retype"`), `relation_id`, `from_entity_id`, `from_name`, `to_entity_id`, `to_name`, `old_type`, `new_type` and `reason`. `apply_maintenance_review` applies it (`dry_run: true` previews it) by deleting the variant and creating the `part_of` edge through the normal path, so a cycle or a name taken in the new project is refused with nothing written. When the child already has another `part_of` parent, pass `action_params.parent_choice`: `"move"` moves the child (and its subtree) under the row's target, replacing that parent; `"keep"` keeps the parent and retypes the variant to `relates_to`. Without it the apply answers a validation error naming both (the row's `reason` says when the choice is needed). The row can't be edited. Bulk and group apply and the auto-apply policies never touch it. See [dream_state.md](dream_state.md#review-queue-compaction_review).
- **`relation_retype` `swap` and `add` (Dream State R1b):** the same kind has two more operations, with the same payload keys plus `evidence`. `operation: "swap"`: `relation_id` and the endpoints are a stored `part_of` from an entity of a dependency-like type (the library) to a Project, `old_type` is `part_of`, `new_type` is `depends_on`, and `evidence` is `{ "entity_type", "facts": [{ "observation_id", "entity_id", "entity_name", "content" }] }` (up to three facts of the project that say it uses or used the library). Applying it deletes the `part_of`, creates `Project depends_on library` and moves the library with its own `part_of` children to the global scope, so a search filtered by the project no longer returns it (a traversal from the Project still reaches it over `depends_on`). It is refused, with nothing written, when a global entity holds the library's name (an `entity_merge` suggestion of the two is then queued, and since 1.96.0 one for each same-named, same-type pair of their children: apply the children's first, then the two libraries', then the swap) or a child's name (rename or move the child first). `operation: "add"`: `relation_id` and `old_type` are null, the endpoints are the edge to create (Project → a dependency-like orphan), and `evidence` is `{ "entity_type", "score", "matched_tokens" }`; applying it creates `Project depends_on entity`, with no membership change. A row whose edge is gone, already swapped or already added answers like a stale `retype` row. A swap that meets an ended `Project depends_on library` keeps it ended, and its preview and answer say so (R2-2); a `retype` row whose relation is ended is refused and dismissed by the Dangling policy. `dry_run: true` previews both; neither takes `action_params`. Undo (System › Activity) restores the `part_of` and the project scope. The `auto_apply_relation_retype` policy (off by default) applies `swap` rows only, and leaves one whose `depends_on` would be an ended one. No tool, parameter or schema changed: `kind` and the payload are free-form.
- **`relation_review` (Dream State R1c; applied since R2-2):** a fact of a project (on its root or a member) says that an entity the Project still `depends_on`, or a dependency-like entity it holds by a direct `part_of`, was removed, replaced or dropped. Its `payload` has `relation_id`, `relation_type` (`depends_on` or `part_of`), `from_entity_id`, `from_name`, `to_entity_id`, `to_name`, `evidence` (`{ "observation_id", "entity_id", "entity_name", "excerpt" }`: the fact, cut to 200 characters) and `reason`; one row per relation and fact. `apply_maintenance_review` ends the relation (see [Relation lifecycle](#relation-lifecycle)) with the reason `removal fact #<id> on '<entity>': <excerpt>`, `valid_until` from the fact's `valid_from` when it has one, and `superseded_by_id` when the fact names a replacement (after "replaced … with/by", or "to", "for", "in favour of" after the entity) that the Project has an active `depends_on` to. On a library's `part_of` it first swaps it as a `relation_retype` `swap` row does (the library turns global; the swap's refusals hold), creating the `depends_on` ended, in one change set. The apply re-checks the fact (still active) and the relation: an ended one answers success with nothing written; a `part_of` swapped meanwhile ends the Project's `depends_on`; any other gone or retyped edge is a validation error asking to dismiss the row. `dry_run: true` previews what ends and what replaced it. Dismiss it when the relation still holds (a dismissed pair is not queued again), or snooze it. It can't be edited; it is applied one by one only (bulk and group apply never touch it), and the Dangling policy dismisses it once its relation is ended or gone or its fact is inactive. Since 1.97.0 the `auto_apply_relation_review` policy (off by default) may apply a `depends_on` row (never a `part_of` one) when the fact names the entity as what was removed and nothing says otherwise ([dream_state.md](dream_state.md#review-queue-compaction_review)); such a row then lists as approved by `policy:auto_apply_relation_review`.
- **`relationship_proposal` with `rule: "mention"` (Dream State R3-3a):** with relation links on, dream state writes the edges of the verbs an operator confirmed (`properties.source` `relation_discovery`, with `verb`, `shape`, `observation_id` and `run_id`); a pair whose facts give two different confirmed edges gets no edge but this row instead. `evidence.mappings` lists each reading (`verb`, `shape`, `relation_type`, `direction`, `from_entity_id`, `to_entity_id`, `observation_id`); the row's own ends and type are the first. Applying it as it is writes the first reading. Passing `action_params.relation_type` set to another mapping's type writes that mapping's edge, its way, when the two types differ. When two readings share a type and differ only in direction (A `depends_on` B, B `depends_on` A), the type alone writes the first; pass the other reading's ends as `action_params.from_id` and `action_params.to_id` to choose its direction (ends that differ from the row's are used as given). Dismissing it keeps the pair unlinked for good. It is never auto-applied, the Dangling policy dismisses it once any edge links the two, and `scan_project` leaves it alone. Deleting one of the rule's edges (or an operator undoing its run) keeps the pair unlinked too and counts against its verb; ending it doesn't. No tool, parameter or schema changed.

#### `dismiss_maintenance_review`
- **Description:** Dismiss, ignore, or restore a maintenance-review queue row without applying the suggestion. Pass required `item_id` (string UUID) and `action` (dismiss, ignore, or restore); optional `report_type` (string, default compaction_review), `reason` (string). Do not use to execute the suggestion; use `apply_maintenance_review` instead. Do not use to look up a row; use `list_maintenance_review` instead. Do not use to merge entities; use `merge_entities` instead.
- **Parameters:**
  - `item_id` (string, required): Maintenance report row UUID.
  - `action` (string, required): One of `dismiss`, `ignore`, `restore`. `ignore` snoozes an active row for 30 days: it comes back afterwards, and its suggestion isn't proposed again until then. A dismissed, approved or expired row can't be ignored (restore it first).
  - `report_type` (string, optional, default: `compaction_review`): Report type that owns the row.
  - `reason` (string, optional): Optional dismissal reason.
- **Response:** Updated review-row status payload.

#### `get_graph_stats`
- **Ended relations (R2-2):** `totals.relations` counts every relation, ended ones too (as `observations` counts obsolete ones); `totals.ended_relations` counts the ended ones. Degrees and `orphan_count` read every relation.
- **Description:** Return live knowledge-graph health metrics (totals, entity_type_distribution, orphan_count, most_connected, god_nodes, recent updates). `god_nodes` lists entities whose total incident-edge count exceeds 100 (capped at 10) plus `god_node_count`. Takes no arguments. Do not use for stored report documents; use `get_maintenance_reports` instead. Do not use to page actual entities; use `search` instead. Do not use for a topic summary; use `summarize` instead. Do not use for compaction job status; use `dream_state_status` instead. Software version is included in every successful response.
- **Parameters:** None

## Utility Tools (1 tool)

#### `get_current_time`
- **Description:** Return the current server time as an ISO 8601 string. Takes no arguments; software version is included in every successful response. Do not use for graph health metrics; use `get_graph_stats` instead. Do not use to set observation validity windows; use `graph_write` or `graph_edit` instead.
- **Parameters:** None

## Project Source Scan (2 tools)

#### `scan_project`
- **Description:** Enqueue an asynchronous filesystem scan that reconciles the knowledge graph with a project root; returns a scan_id and does not wait. Pass required `project_root` (string); optional `project_name` (string), `aliases` (comma- or pipe-separated string), `mode` (initial, rescan, or validate; default initial), `dry_run` (bool), `file_globs` (array of strings), `scan_id` (string, resume a paused validation batch). Do not use to poll completion; use `scan_project_status` instead. Do not use to create a single node by hand; use `graph_write` instead. Do not use to scope searches to a project already in the graph; use `set_context` instead.
- **Parameters:**
  - `project_root` (string, required): Absolute path of the project folder, under the operator's scan folders (hidden folders are never scannable).
  - `project_name` (string, optional): Preferred project name. Defaults to the directory name or the LLM-extracted name.
  - `aliases` (string, optional): Comma- or pipe-separated aliases for the project root entity.
  - `mode` (string, optional): `initial`, `rescan`, or `validate`. Default: `initial`.
  - `dry_run` (boolean, optional): When `true`, preview changes without writing to the graph.
  - `file_globs` (array of strings, optional): Optional file globs to scan, relative to `project_root`.
  - `scan_id` (string, optional): Existing scan operation_id to resume a paused validation batch. If omitted, a new scan is started.
- **Response:** `{ scan_id, status: "queued", project_root, mode, dry_run }`. The scan is recorded as `pending` before the reply, so `scan_project_status` finds the `scan_id` at once, even before a job worker starts it.
- **Refusals:** a `validation` error with `code` (`not_mounted`, `denied`, `outside_filter`, `not_found`, `invalid_file_globs`, …) and a `next_move` for that reason. A `scan_id` resumes only a paused scan; a queued, running or finished scan's id (or another operation's) is refused with `scan_id_not_resumable` and nothing is queued. Two concurrent resumes of one paused scan queue a single job.

#### `scan_project_status`
- **Description:** Poll one asynchronous project scan for status, phase, progress, counters, fallback flags, and scan_review items. Pass required `scan_id` (string from `scan_project`). Do not use to start or resume a scan; use `scan_project` instead. Do not use for compaction-job status; use `dream_state_status` instead. Do not use for stored scan_review documents; use `get_maintenance_reports` instead.
- **Parameters:**
  - `scan_id` (string, required): The scan ID returned by `scan_project`.
- **Response:** `{ scan_id, status, phase, message, progress, counters, details, fallback, fallback_reason, scan_review_items, started_at, finished_at, error }`
- **Scan parts (1.66.0):** `counters.parts_total`, `parts_failed`, `files_too_large` and `files_over_budget`, and `details.extraction` (parts done and failed, files read and left out, the input budget, `num_ctx`, `num_predict`, and `partial: true` on a partial scan only). `details.partial` is always set. A partial scan marks nothing missing; see [summarization](summarization.md#project-scans).

## Entity Type Canonicalization

GraphMem automatically normalizes entity types. When creating or updating entities, the `entity_type` field is looked up in the `entity_type_mappings` table. Known variants are rewritten to their canonical form.

Data-exchange import matching and execution share the same canonicalization via `ImportEntityResolver`: an existing entity is reused only on exact name **and** canonical type. An import's children resolve inside the existing Project root of exactly the import's name (1.74.0), never inside the root the fuzzy search merely suggests; the web import's review page, which let an operator merge into another root, was retired in 1.94.0. Since 1.93.1 an import follows the `part_of` edges to decide where a new node goes: only a node linked to the import's root Project by a child-to-parent `part_of` chain is created in the import's project. Every other declared node is created global when absent. That covers a `depends_on` child (exports place one in the tree), anything below it, and any root node after the first. Every declared node, linked or not, is matched by name in the import's project first, then globally, so a node an earlier import put in the project (which the membership repair attaches to the project's root) is found again on re-import instead of copied; one the project doesn't hold now merges into an existing same-named global entity instead of getting a project-scoped copy. The preview (`ImportMatchingStrategy`) looks up in the same order, so it matches what the import writes. A same-name node of another type is not a match (no name-only fallback), so observations and relations stay on the correctly typed entity. The one exception is the **code family** (1.74.0): Class, Module and the Rails role types (Model, Controller, Helper, Job, Mailer, Concern, View, Layout, Decorator, Validator, Strategy, Command, Service, Component, APIEndpoint) name the same entity in one scope, and **specific beats generic**: a stored Class or Module takes the role type a declaration brings (an older import's `Class: GogglesDb::Badge` becomes a `Model`, in place, with no rescan review row), while a stored role type is never made generic again. A role type pairs only with Class and Module: two different role types are never the same entity (a `Test` Model and a guided scan's `test` views-folder Component stay two). Service, Component and APIEndpoint are role types for code (`app/services`, `app/components`, `app/api`) but are also used for non-code entities (guided-scan directories, a hand-written `Service: Redis`), so a code reference typed Class or Module can resolve to a same-named one of those; give hand-written entities names that don't shadow a constant. The guard that keeps a later declarer from claiming a shared reference stub counts the whole family too.

| Canonical Type | Accepted Variants |
|---|---|
| Project | project, workspace, context, repo, repository, codebase |
| Task | task, todo |
| Issue | issue, bug, problem |
| Error | error, exception |
| PossibleSolution | solution, workaround, fix |
| Service | service |
| Component | component, widget |
| Model | model, models, activerecord_model |
| Controller, Helper, Job, Mailer, Concern | controller(s), helper(s), job(s)/active_job, mailer(s), concern(s) (1.74.0) |
| View, Layout | view(s), template(s), partial(s); layout(s) (1.74.0) |
| Decorator, Validator, Strategy, Command | decorator(s), validator(s), strategy/strategies, command(s) (1.74.0) |
| ... | (see `app/lib/graph_vocabulary.rb` for the full list; `db/seeds/entity_type_mappings.rb` seeds it) |

A variant the `entity_type_mappings` table doesn't hold falls back to the code-owned vocabulary (`GraphVocabulary`), so types added in a release canonicalize before `bin/rails db:seed` is run again (1.74.0).

## Relation Type Canonicalization

Relation types are normalized when the type is set: on a create (`graph_write`, the REST API, the importers, the review applies) and on an explicit change of type. The steps:

1. The type is trimmed, lower-cased, and every run of spaces and hyphens, with any underscores next to it, becomes one underscore. A run of underscores alone is kept as typed.
2. The folded type is mapped to a canonical type: a row of the `relation_type_mappings` table first (an operator's choice), else the code-owned vocabulary (`GraphVocabulary::RELATION_TYPE_MAPPINGS`).
3. A type nothing maps stays allowed: it is stored folded, in lower snake case.

Examples: `"Has Many"` and `"has-many"` are stored as `has_many`; `calls_method` is stored as `calls`; `"Synth Links To"`, which nothing maps, is stored as `synth_links_to`. `graph_write` returns the stored type, plus a `type_hint` (`submitted`, `suggested`; the submitted value is the stored, folded type) when the type maps to nothing and a vocabulary type is close to it.

An update that doesn't change the type keeps the stored spelling, and an undo restores a deleted relation with the type it had. Relations stored before this, with variants, are canonicalized by the relation type sweep (see [dream_state.md](dream_state.md#phase-1-relation_types)). The mapping table is no longer seeded: `bin/rails db:seed` loads the entity type mappings only, and a database seeded earlier keeps its relation rows. There is no schema change. Unmapped types are listed on System › Background jobs, where an operator maps or accepts them.

## Vector Search Architecture

GraphMem uses MariaDB 11.8's native VECTOR columns with the MHNSW algorithm for approximate nearest-neighbor search:

1. **Embedding generation**: On entity create/update, the `EmbeddingService` calls Ollama to generate a 768-dimensional vector from the entity's composite text (type + name + aliases + description).
2. **Storage**: Vectors are stored in `VECTOR(768)` columns with cosine distance indexes.
3. **Search**: `VectorSearchStrategy` embeds the query and finds nearest entities via `VEC_DISTANCE_COSINE`.
4. **Hybrid fusion**: `HybridSearchStrategy` merges text and vector results using Reciprocal Rank Fusion (RRF). When a project context is active, in-context entities receive a score boost.

The embedding service is configurable via **System › Settings › Embeddings** (AppSettings) or environment variables (`OLLAMA_URL`, `EMBEDDING_MODEL`, etc.). Resolution priority: AppSettings → ENV → defaults. It gracefully degrades when unavailable.

## Error Handling

MCP `tools/call` failures return `isError: true` with a **single JSON object** as the text content. There is no `Error:` prefix and no Ruby backtrace in the payload. Tools still raise typed exceptions from `call`; FastMCP serializes them at the protocol boundary.

```json
{
  "error": true,
  "category": "not_found",
  "retriable": false,
  "next_move": "Call `search` to verify the identifier, then retry with a known id.",
  "message": "Entity with ID=123 not found.",
  "tool": "get_entities"
}
```

Some errors add a `code` naming the exact reason, for agents that branch on it: `scan_project` refusals (`not_mounted`, `denied`, `outside_filter`, `not_found`, `invalid_file_globs`, … the codes `ScanRootPolicy` returns) and `graph_delete` on a Project (`project_delete_needs_maintenance`, `project_has_members`). The key is absent when there is no code. stdio returns the same envelope as HTTP.

`next_move` is an imperative instruction for the calling agent. It names a sibling tool in backticks when that tool can produce a valid retry input.

| Category | `retriable` | Typical next move |
|---|---|---|
| `not_found` | false | Call `search`, then retry with a known id |
| `validation` | false | Correct the argument format required by the tool schema and retry |
| `permission` | false | Escalate to a human; this client is not authorized |
| `timeout` | true | Retry the tool once, then inform the user of the delay |
| `rate_limit` | true | Wait and retry with backoff (reserved until a limiter exists) |
| `system_error` | false | Escalate to a human; do not retry blindly |

Exception mapping:

- `McpGraphMemErrors::ResourceNotFound` → `not_found`
- `GraphMem::InvalidArgumentsError` (argument validation failures) → `validation`, except entity-name misses (`Entity not found by name`) → `not_found`
- `McpGraphMemErrors::OperationFailed` → `system_error` unless the call site sets `category: "validation"` for a caller-correctable policy
- `McpGraphMemErrors::InternalServerError` and unknown `StandardError` → `system_error` (generic message; original exception is logged server-side)
- `Timeout::Error` / `Net::OpenTimeout` / `Net::ReadTimeout` → `timeout`
- Unauthorized tool calls → `permission`

Empty states that are **not** errors:

- `get_context` `{ status: "no_context" }` is a successful empty state
- A missing `scan_project_status` scan **is** an error (`ResourceNotFound`), not `{ status: "not_found" }`

## Topic labels on read

When [knowledge consolidation](dream_state.md#knowledge-consolidation) has labelled a project, `get_entities`,
`search` and `get_context` read its labels, on the three profiles (unreleased, Dream State R4-3a). They read what is
stored, whether or not the setting is on. A graph with no labels, kinds and links answers as before.

**Asking by label.** `topics` takes the label's name in any case, singular or plural, and a variant or a renamed
label's old name reads as the label it stands for. A fact matches by its own labels or its entity's, those the entity
inherits from its `part_of` ancestors included. `topics_unknown` lists the names that are no label, or an ignored one,
and is `[]` when all are known; `next_move` then points to the lookup. When every name is unknown nothing matches.
In `search`, `topics`, `kinds` and `subtree_entity_id` reach every project unless `project_id` is given, whatever
the active context, so one call compares projects:

```json
{"tool": "search", "arguments": {"query": "User factory", "topics": ["factory"]}}
{"tool": "get_entities", "arguments": {"entity_ids": [42, 57, 91], "topics": ["factory"]}}
```

**On an entity:** `topics`, each `{ label, group, from }`, where `from` is `"own"` or the id of the ancestor it is
inherited from, and, with more than 20 active facts of which at least one is labelled, `topic_outline`:

```json
[{ "label": "testing", "group": "aspect", "facts": 41, "summary": "Specs use real records …", "themes": [{ "label": "fixture", "facts": 19 }] },
 { "label": "release", "group": "aspect", "facts": 22 },
 { "label": "backup", "facts": 2 },
 { "label": null, "facts": 6 }]
```

One row per label its active facts carry as their own, the most facts first, then the facts with none (`label: null`).
The first 15 are full rows; the others have a name and a count only. A fact with two labels counts in both rows. Among
the full rows, an aspect on more than 40 facts is broken down by theme (`themes`) and a theme by aspect (`aspects`), 15
at most. The counts are of the whole entity, whatever the call's filters. `summary` appears once the idle pass wrote one.

**Outline-first.** With `topic_outline_only_over` above 0 (off by default, [settings](app_settings_reference.md)), an
entity with an outline and more active facts than that returns only its facts with no label of their own, unless the
call has `topics`, `kinds`, `query` or `observation_limit`; `observations_truncated` is true and `next_move` says
how to load the rest.

**On a fact** (`get_entities`, `search` with `include: ["observations"]`):

- `kind`, when known: an `experience` fact is a `work_log`, one on the fix side of an agent's or operator's "fixed by"
  link a `fix`, any other what the pass answered, while its text is the same. A work log that no pass has seen and no
  such link names shows its kind only when the call has `kinds`.
- `fixed_by`, on an issue: its active fixes, the newest first, at most 5, each `{ id, entity, created_at }` (the fact's
  id, its entity's name, a date). `fixes`, on a fix: the ids of the active issues it resolves.

### Labels and fixes on write

`graph_write`'s `create_observation`, and an item of its `observations` array, take two optional fields (unreleased,
Dream State R4-3b). Both need [knowledge consolidation](dream_state.md#knowledge-consolidation) on: off, the fact is
written and each topic or id is listed as dropped. `create_entity` and `graph_edit` take neither.

```json
{"tool": "graph_write", "arguments": {"operations": [{"type": "create_observation", "entity_id": 42,
  "text_content": "The nightly export retries a dropped connection.", "topics": ["docs", "retries", "SynthBilling"], "fixes": [1747]}]}}
```

The fact's result then has:

```json
{ "topics": [{ "label": "documentation", "group": "aspect", "from": "own" }, { "label": "retries", "group": "theme", "from": "own" }],
  "topics_mapped": [{ "given": "docs", "used": "documentation", "by": "variant" }],
  "topics_dropped": [{ "topic": "SynthBilling", "reason": "names an entity, a project or a person" }],
  "fixes_linked": [1747] }
```

**`topics`**, up to 2 aspects and 3 themes, in the order given. A name becomes the label with that name (any case,
singular or plural), else the one it is a variant or an alias of, else the adopted theme within 0.05 by meaning, else a
new theme, at most 2 per call. Built-in aliases such as "docs" (documentation), "tests" (testing) and "auth"
(authentication) read as their label here and wherever a tool takes `topics`; `list_topics` finds a label by them too.
`topics_mapped` lists the names stored under another label, `by` `variant` or `near`. A topic never fails the write:
one that can't be stored is in `topics_dropped`, with one of these reasons:

| Reason | When |
|---|---|
| `over the cap` | a third aspect, a fourth theme, or a third new theme in the call |
| `names an entity, a project or a person` | a new theme with the name of an entity of the project, a project or a person |
| `a new theme needs a project` | a new theme on a global entity's fact |
| `ignored on this server` | the operator ignored the label |
| `not a label: 1-40 characters, a letter, no separators` | the form isn't one |
| `labels are off on this server` | knowledge consolidation is off |

**`fixes`**, up to 5 ids of active facts of the same project, or global ones; a global fact fixes global ones only. Each
gets a "fixed by" link (`fixes_linked`): on read the issue shows `fixed_by`, and the new fact is a `fix`. A wrong id
refuses the whole call (`category: "validation"`, naming the id) and nothing is written. While knowledge consolidation
is off no id is checked, and each is in `fixes_dropped`.

A call that drops anything says so in `next_move`. Labels and links belong to the call's change set, so its Undo removes
them. A call with either field that meets another writer on the same rows is tried up to 3 times, then fails with a
retriable `concurrency` error (`code: "concurrent_write"`) and nothing written.

### The label lookup

`search` with `list_topics: true` finds labels, not entities: use it for the name to pass in `topics`.

- With no `query`: the most used labels, with `project_id` that project's by facts first.
- With one: the labels its words match, in this order, as `match` says: `key` (the same words, in any case, singular
  or plural), `name` (all words of one are in the other) and `near` (by meaning, within 0.25, at most 5, with
  `distance`). `near` often holds unrelated labels after the first: read the names.
- Rows: `{ label, group, uses, projects, variants?, match?, distance? }`, and with `project_id` its `facts` and
  `entities`. A variant is listed on the label it reads as; an ignored label never is.
- `retrieval.semantic` is false, with `near_skipped`, when the embedding service gave no vector. A query that finds
  nothing returns an empty list with a `next_move`.
- `topics`, `kinds`, `include`, `entity_types`, `subtree_entity_id`, `perspective`, `max_tokens` and temporal bounds
  are refused with it (`category: "validation"`).

## Tool Overlap Guide

Some tools overlap by design; pick by intent:

| Goal | Prefer | Alternative |
|---|---|---|
| Find entities by keyword/semantic match | `search` | `search` (when you also need observation text and relations in one payload) |
| Page every entity with no query | `search` | `search` (when you have a query) |
| Load known entities by ID | `get_entities` | `get_entities` (single entity with full detail) |
| Load one topic of a long entity | `get_entities` with `topics` | `search` with `topics` and no `query` (which entities hold it, in every project) |
| Find a topic label's name | `search` with `list_topics` | `get_context` (the active project's most used) |
| Explore multi-hop neighborhoods | `traverse_graph` | `traverse_graph` (single-hop edges only) |
| Find how two entities connect | `find_shortest_path` | `traverse_graph` (full neighborhood) |
| Review duplicate entities (live scan) | `suggest_merges` | `list_maintenance_review` (dream-state queue rows) |
| Inspect stored maintenance reports | `get_maintenance_reports` | `list_maintenance_review` (paginated item_id rows) |
| Inspect background compaction state | `dream_state_status` | `get_graph_stats` (live graph totals, not job status) |
| Apply a queued review | `apply_maintenance_review` | `graph_delete` `merge_entities` operation (known source/target ids) |
| Skip a queued review | `dismiss_maintenance_review` | `apply_maintenance_review` (to execute it) |
| Execute a merge of known ids | `graph_delete` `merge_entities` operation | `apply_maintenance_review` (queued merge) |
| Summarize what the graph knows about a topic | `summarize` | `search` + manual reading |
| Poll a project filesystem scan | `scan_project_status` | `scan_project` (to start or resume) |

## Dream-State Background Compaction

Solid Queue runs `DreamStateCompactionJob` on a schedule (`config/recurring.yml`). The job:

1. **Relation-types phase** (1.93.0) -- canonicalizes the stored relation types; a variant of `part_of` is queued as a `relation_retype` review row, never written
2. **Dependency-edges phase** (R1b) -- queues a `relation_retype` `swap` row for each entity of a dependency-like type (framework, gem, tool, software library and test framework by default) that is `part_of` a Project, never written; then (R1c) a `relation_review` row (applied by hand since R2-2: it ends the relation) for each project fact that says an entity the Project still `depends_on` or holds was removed, replaced or dropped
3. **Orphans phase** -- matches orphan nodes (no `part_of` parent, and no Project `depends_on` them) to `Project` roots; auto-parents high-confidence token matches; a dependency-like orphan gets a `relation_retype` `add` row instead
4. **Tree-walk phase** -- walks each project subtree; deduplicates identical observations; auto-merges entities with cosine distance &lt; 0.10
5. **Review queue** -- writes lower-confidence items to `maintenance_reports` (`compaction_review`), readable via `get_maintenance_reports`

Every edge a run creates or changes carries the actor `compaction:<run id>` in its audit row.

Mutating tools and the heavy maintenance tools (`summarize`, `suggest_merges`, `detect_contradictions`, the review apply/dismiss) cooperatively **pause** an active compaction run (`CompactionValve`) so live MCP traffic takes priority. Paused runs resume from their cursor on the next trigger.

To close the loop on the review queue: call `list_maintenance_review`, inspect the suggested merges/parents, and apply the good ones with `apply_maintenance_review` (or the `graph_delete` `merge_entities` operation when both entity ids are already known).

## Best Practices

1. **Set `X-MCP-Client`** in your MCP config when multiple agents share one GraphMem instance.
2. **Use `set_context`** at the start of each session to scope searches to the active project.
3. **Search before create** to avoid duplicates (auto-dedup catches some, not all).
4. **Use `graph_write`** (one batch of `operations`) for session-end "save what I learned" writes.
5. **Run `suggest_merges`** or check `dream_state_status` for compaction progress and review queues.
6. **Keep observations concise** and factual for better embedding quality.
7. **Clear context** (`set_context` with `entity_id: null`) when switching between projects.
