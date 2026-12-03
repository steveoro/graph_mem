# GraphMem REST API Reference

REST API for the GraphMem knowledge graph memory system. The API mirrors the capabilities of the 29 MCP tools, providing entity, observation, relation management, search, context scoping, bulk operations, and maintenance utilities.

## Base URL

```
http://localhost:3030/api/v1
```

## Swagger / OpenAPI

Interactive documentation is available at `/api-docs` when the server is running. The OpenAPI spec is at `swagger/v1/swagger.yaml`.

---

## Memory Entities

### List Entities (paginated)

`GET /api/v1/memory_entities`

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| page | integer | 1 | Page number |
| per_page | integer | 20 | Items per page (max 100) |

**Response:** `200 OK`
```json
{
  "entities": [
    { "id": 1, "name": "MyProject", "entity_type": "Project", "aliases": "mp", "description": "...", "memory_observations_count": 5, "created_at": "...", "updated_at": "..." }
  ],
  "pagination": { "total_entities": 42, "per_page": 20, "current_page": 1, "total_pages": 3 }
}
```

### Show Entity (with observations and relations)

`GET /api/v1/memory_entities/:id`

**Response:** `200 OK` -- includes `observations`, `relations_from`, and `relations_to` arrays. The relation arrays hold every relation, ended ones too (see [Relation lifecycle](#relation-lifecycle)).

Query parameters:
- `include_ranked=true` sorts observations by `trust_score` descending.
- `include_obsolete=true` includes obsolete and superseded observations.
- `query=<text>` ranks observations by relevance before trust.
- `observation_limit=<n>` applies a limit after ranking and adds `observations_truncated` when active observations were omitted.

### Create Entity

`POST /api/v1/memory_entities`

```json
{ "memory_entity": { "name": "New Task", "entity_type": "Task", "aliases": "nt|task1", "description": "..." } }
```

Required: `name`, `entity_type`.

### Update Entity

`PATCH /api/v1/memory_entities/:id`

```json
{ "memory_entity": { "name": "Updated Name", "aliases": "", "description": "new desc" } }
```

### Delete Entity

`DELETE /api/v1/memory_entities/:id` -- `204 No Content`. Cascades to observations and relations (`422` when the delete is refused, see below).

Since 1.93.1, the entity's `part_of` children move one level up, under the deleted entity's own `part_of` parent, with their subtrees, and stay in the same project. When it had no parent they become global. A child parked under it by a `reference_stub` edge is not moved. The delete is refused with `422` (`{ "error": "Validation failed", "details": { "base": [...] } }`) and nothing is deleted when:

- a child's name is already taken in the scope it moves to (only possible at global scope, when the entity had no parent);
- the membership lock stays busy (the message ends "retry shortly");
- the entity is a Project root that still has members (before 1.93.1 this was a `500`).

### Search Entities (hybrid text + vector)

`GET /api/v1/memory_entities/search?q=search+term`

Returns relevance-ranked results with `relevance_score` and `matched_fields`. Context-aware when a project context is active; retrieval diagnostics report `scope_truncated` and `scope_max_entities` when the bounded context subtree is partial.

Optional filters, the same as the MCP `search` tool's, applied inside every channel before ranking (without them the response is unchanged):

| Parameter | Meaning |
|---|---|
| `project_id` | Only this Project entity and its members. Must be a Project root's id. |
| `entity_types[]=` (or `entity_types=A,B`) | Only these entity types: 1-20, exact, case-insensitive. An unknown type matches nothing. |
| `search_in_name`, `search_in_type`, `search_in_aliases`, `search_in_observations` | `false` stops matching the query against that field (default `true`). At least one must stay on. |

When a project context is active, the filters intersect it. With `include_retrieval=true`, `retrieval.filters` echoes them. An invalid filter answers `422` with `{ "error": "..." }`, e.g. `"project_id must be the id of a Project entity."`.

### Merge Entity

`POST /api/v1/memory_entities/:id/merge_into/:target_id`

Merges source entity (`:id`) into target (`:target_id`): reassigns observations and relations, then deletes the source. Returns `204 No Content`.

Since 1.93.1 the target keeps its own relationships and its own parent, and every `part_of` child of the source moves to the target. The source's own parent edge is dropped when the target already has a parent (or re-pointing it would make a cycle); when the target has none, it takes the source's, and the target and its subtree move into that parent's project. The merge's undo restores both. A name already taken in a scope something moves to, or a membership lock that stays busy, answers `422` (`{ "error": "..." }`) and nothing is merged.

---

## Memory Observations

Observations are nested under entities: `/api/v1/memory_entities/:memory_entity_id/memory_observations`

### List Observations

`GET .../memory_observations` -- `200 OK`

### Create Observation

`POST .../memory_observations`
```json
{ "memory_observation": { "content": "An important fact" } }
```

### Show / Update / Delete Observation

- `GET .../memory_observations/:id`
- `PATCH .../memory_observations/:id` with `{ "memory_observation": { "content": "updated" } }`
- `DELETE .../memory_observations/:id` -- `204 No Content`

### Delete Duplicate Observations

`DELETE .../memory_observations/delete_duplicates`

Removes duplicate observations (by content) for the entity, keeping the oldest.

### Rank Observations by Trust Score

`GET .../memory_observations/rank`

Returns the entity's observations sorted by `trust_score` descending. Each observation includes `trust_score`.

Query parameters:
- `include_obsolete=true` includes obsolete and superseded observations.
- `limit=10` limits the number of returned observations.

### Detect Contradictions

`POST .../memory_observations/detect_contradictions`

Scans active observations for semantically similar pairs with opposite polarity. Returns candidate pairs and persists a `contradictions` `MaintenanceReport`.

Query parameters:
- `max_distance=0.35` cosine distance threshold (smaller = stricter).
- `max_results=20` maximum candidate pairs.

---

## Memory Relations

### List/Filter Relations

`GET /api/v1/memory_relations`

| Parameter | Type | Description |
|-----------|------|-------------|
| from_entity_id | integer | Filter by source entity |
| to_entity_id | integer | Filter by target entity |
| relation_type | string | Filter by relation type |
| status | string | `active` or `ended` (default: both; anything else is a `422`) |

### Create Relation

`POST /api/v1/memory_relations`
```json
{ "memory_relation": { "from_entity_id": 1, "to_entity_id": 2, "relation_type": "part_of", "valid_from": "2026-01-15T00:00:00Z" } }
```

`valid_from` and `valid_until` are optional (`valid_until` on or after `valid_from`, else `422`). A relation that exists already answers `200` with it; an ended one is reactivated first (see below).

### Show / Update / Delete

- `GET /api/v1/memory_relations/:id`
- `PATCH /api/v1/memory_relations/:id` with `{ "memory_relation": { "relation_type": "depends_on" } }`
- `DELETE /api/v1/memory_relations/:id` -- `204 No Content` (`422` when a `part_of` delete is refused, see below)

`relation_type` is normalized when it is set (create, or an update that changes it): `"Has Many"` is stored as `has_many`, a known synonym as its canonical type, and an unmapped type in lower snake case. The response shows the stored type. An update that leaves the type alone keeps the stored spelling.

### Relation lifecycle

Since 1.97.0 a relation can be **ended**: it stays as history, hidden from the reads that answer "what is connected now". An ended relation carries `status: "ended"`, `ended_at` (when graph_mem learned it) and `ended_reason`, plus `superseded_by_id` when its replacement is known; `valid_from` / `valid_until` (when it held in the world) appear when set. A relation with no end and no dates carries none of these keys.

- **Ending and reactivating:** `PATCH /api/v1/memory_relations/:id` with `{ "memory_relation": { "status": "ended", "ended_reason": "SynthLib was replaced by SynthParser", "valid_until": "2026-03-31T00:00:00Z" } }` ends it; `"status": "active"` reactivates it (no end, `valid_until` cleared unless given). The other fields of the same `PATCH` are saved with it. A `part_of` is never ended, `ended_reason` is required with `ended` and refused without it, and `status` can't change together with `relation_type`: each is a `422` with nothing written. A relation date (`valid_from`, `valid_until`, on every relation endpoint, bulk included) is a date alone (`2026-06-15`, read as midnight UTC) or an ISO 8601 date-time; any other value is a `422` with nothing written, as over MCP. `"status": "ended"` on a relation that is already ended writes no new end (`200`; the other fields of the same `PATCH` are saved as in a plain `PATCH`), and with an `ended_reason` it is a `422` (reactivate it to end it again). `valid_from` / `valid_until` are editable on any relation.
- **Adding an ended relation again** (`POST /api/v1/memory_relations`, or a `relations` item of `POST /api/v1/bulk`) reactivates its row, with the dates given: the single create answers `200` with `"reactivated": true` in the relation, and bulk lists it with `"reactivated": true`.
- **Reads:** the relation list, the relation itself and `GET /api/v1/memory_entities/:id` return every row. `GET /api/v1/search/subgraph` leaves ended relations out; `POST /api/v1/search/subgraph_by_ids` and `GET /api/v1/graph/traverse` leave them out (and traverse doesn't walk them) unless `include_ended` is true; `GET /api/v1/graph/shortest_path` always does. `GET /api/v1/maintenance/stats` counts them in `totals.ended_relations` (`relations` counts every row).

Since 1.93.0, a create or a type change that makes a relation `part_of`, or stops it being one, takes the membership lock and syncs the child's project in the same transaction. A `part_of` that would give the child a second parent or create a cycle, a name already taken in the new project, or a lock that stays busy is refused with the usual `422` and nothing is saved. A `DELETE` of a `part_of` relation (any case, e.g. `Part_Of`) does the same (after 1.93.0, which didn't sync it): the former child and its subtree leave the project (usually back to the global scope), and if one of their names is taken there, or the lock stays busy, the delete is refused with `422` (`{ "error": "Validation failed", "details": { "base": [...] } }`) and nothing is deleted. Deleting any other relation is unchanged.

---

## Context

Manage the active project context. When set, search endpoints prioritize entities related to the active project.

### Get Context

`GET /api/v1/context`

Returns `{ status: "context_active", entity_id, entity_name, entity_type, description, scope_entity_count, scope_truncated, scope_max_entities }` or `{ status: "no_context" }`. When the bounded project subtree hits its cap, `scope_truncated` is `true` and callers continue with the partial ID set.

### Set Context

`POST /api/v1/context`
```json
{ "project_id": 283 }
```

### Clear Context

`DELETE /api/v1/context`

---

## Search

### Subgraph Search

`GET /api/v1/search/subgraph`

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| q | string | (required) | Search term |
| search_in_name | boolean | true | Search entity names |
| search_in_type | boolean | true | Search entity types |
| search_in_aliases | boolean | true | Search aliases |
| search_in_observations | boolean | true | Search observation content |
| page | integer | 1 | Page number |
| per_page | integer | 20 | Items per page (max 100) |

Returns entities (with observations) and relations between them, paginated. Context-aware; includes a `retrieval` object with `scope_entity_count`, `scope_truncated`, and `scope_max_entities` when a project context is active.

### Subgraph by IDs

`POST /api/v1/search/subgraph_by_ids`
```json
{ "entity_ids": [1, 2, 5], "include_ended": false }
```

Returns the specified entities with observations and the relations exclusively between them; ended relations only with `include_ended: true`.

---

## Summarization

### Summarize

`POST /api/v1/summarize`

Returns deterministic source-backed evidence for a query. When LLM summarization is enabled in operator settings, also returns an LLM-generated synthesis with the same sources.

```json
{
  "query": "Steve programming languages",
  "entity_id": null,
  "scope": "context",
  "max_results": 10,
  "max_observations": 20,
  "max_depth": 0,
  "include_sources": true,
  "style": "concise"
}
```

Example response:

```json
{
  "query": "Steve programming languages",
  "summary": "Steve primarily uses Ruby for Rails projects.",
  "generation_mode": "llm",
  "generated_by": "qwen3:8b",
  "fallback_reason": null,
  "scope": "context",
  "entity_count": 1,
  "observation_count": 2,
  "observations": [],
  "sources": [{ "entity_id": 12, "observation_id": 123 }],
  "retrieval": {
    "scope": "context",
    "context_entity_count": 42,
    "scope_truncated": false,
    "scope_max_entities": 1000,
    "candidate_entity_count": 8,
    "selected_entity_count": 1,
    "excluded_out_of_scope_count": 3,
    "selected_observation_count": 2
  }
}
```

When LLM summarization is disabled or unavailable, `generation_mode` is `deterministic` and `fallback_reason` may be `disabled`, `unconfigured`, or `provider_unavailable`.

---

## Bulk Operations

### Bulk Create

`POST /api/v1/bulk`

Atomic transaction supporting up to 50 total operations. Rolls back entirely on any error. Relation types are normalized as above. Since 1.93.0, a batch with a `part_of` relation takes the membership lock first and syncs each child's project; a refusal (second parent, cycle, name taken, busy lock) rolls the whole batch back with the usual `422`.

```json
{
  "entities": [{ "name": "New Entity", "entity_type": "Task", "observations": ["first obs"] }],
  "observations": [{ "entity_id": 1, "text_content": "new observation" }],
  "relations": [{ "from_entity_id": 1, "to_entity_id": 2, "relation_type": "part_of" }]
}
```

---

## Maintenance

### Suggest Merges

`GET /api/v1/maintenance/suggest_merges`

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| threshold | float | 0.3 | Max cosine distance (0=identical, 1=unrelated) |
| limit | integer | 20 | Max suggestions |
| entity_type | string | (all) | Filter by entity type |

Returns `{ suggestions: [{ entity_a, entity_b, cosine_distance, recommendation }], total, threshold_used }`. It pairs each embedded entity with its nearest higher-id entities **of the same type** within the threshold, as the MCP tool `suggest_merges` does (**changed in 1.98.0**: it paired across types before). It follows the same two settings as the MCP tool (`suggest_merges_mode`, `suggest_merges_time_budget_seconds`; see [app_settings_reference.md](../app_settings_reference.md#embeddings)). When the time budget stops the scan, `suggestions` holds the pairs found so far and the answer adds three keys; a scan that finished has none of them:

| Key | Type | Meaning |
|-----|------|---------|
| stopped_by_budget | boolean | `true`: the time budget stopped the scan |
| entities_checked | integer | the entities whose candidates were looked up |
| entities_total | integer | the embedded entities the scan covers (of `entity_type` when given) |

### Graph Stats

`GET /api/v1/maintenance/stats`

Returns totals (entities, observations, relations, ended_relations, audit_logs), entity type distribution, orphan count, most connected entities, and recently updated entities.

---

## Status & Utilities

### Health Check

`GET /api/v1/status` -- `{ "status": "ok", "version": "1.33.0" }`

### Current Time

`GET /api/v1/time` -- `{ "current_time": "2026-03-05T12:00:00Z" }`

---

## Graph Data (UI)

`GET /api/v1/graph_data`

| Parameter | Type | Description |
|-----------|------|-------------|
| ids | string | 1 to 100 comma-separated entity ids: those entities and the relations among them (Search's "Show as graph") |
| project_id | integer | A project root and its `part_of` subtree |
| entity_id | integer | The neighbourhood of this entity |
| depth | integer | With `entity_id`: `1` (default) or `2` hops |
| scoped_entity_id | integer | Show scoped subgraph (entity + part_of children) |
| root_only | boolean | Show only Project-type entities |
| include_ended | boolean | Also draw (and, with `entity_id`, walk) ended relations; an ended edge's `data` carries `status: "ended"`, `ended_at` and `ended_reason` (Explore's **Show ended relations**) |

Returns Cytoscape.js-compatible `{ elements: [...], options: {...} }`. Every view holds at most 2,000 entities (the lowest ids, the focus always included) and only the relations among them; when the cap applies the body also has `"truncated": true` and `"total": N`. No query reads more than 2,001 ids. A neighbourhood (`entity_id`) stops walking at the cap, so its `total` is a lower bound and the body adds `"total_is_minimum": true`. An invalid `ids`, `depth` or `project_id` is a `422` with a fixed message. Guest-readable.

---

## Project Source Scan

### Start Scan

`POST /api/v1/scan`

```json
{
  "project_root": "/path/to/repo",
  "project_name": "MyProject",
  "aliases": "mp|myproject",
  "mode": "initial",
  "dry_run": false,
  "file_globs": ["README*", "package.json"]
}
```

**Response:** `202 Accepted`

```json
{
  "scan_id": "uuid",
  "status": "queued",
  "project_root": "/path/to/repo",
  "mode": "initial",
  "dry_run": false
}
```

### Scan Status

`GET /api/v1/scan/:scan_id`

```json
{
  "scan_id": "uuid",
  "status": "completed",
  "phase": "completed",
  "message": "Project scan completed",
  "progress": { "current": 5, "total": 5, "percentage": 100.0 },
  "counters": { "entities_created": 1, "observations_created": 3, "relations_created": 2 },
  "fallback": false,
  "fallback_reason": null,
  "scan_review_items": [],
  "started_at": "...",
  "finished_at": "..."
}
```

When LLM summarization is disabled or unreachable, `fallback` is `true` and `fallback_reason` describes why. The scan still creates/updates the `Project` root and extracts manifest and top-level directory entities deterministically.

---

## Error Codes

| Code | Meaning |
|------|---------|
| 200 | Success |
| 201 | Created |
| 204 | Deleted (no content) |
| 404 | Not found |
| 422 | Validation error |
| 500 | Server error |
