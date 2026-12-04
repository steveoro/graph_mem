# Operator embeddings workflow

Use this guide when setting up or maintaining vector search from the GraphMem operator dashboard.

## 1. Configure

1. Sign in at `/operator/login`.
2. Open **System › Settings › Embeddings** (`/system/settings?tab=embeddings`).
3. Set URL, model, provider, and dimensions as needed. Leave fields blank (or dims `0`) to defer to environment variables.
4. Save. The embeddings page shows each value with a source badge (AppSettings / ENV / Default).

## 2. Test connection

On the settings tab or the **Embeddings** page (`/system/embeddings`), click **Test connection**. Fix URL/model/dimension mismatches before backfilling.

## 3. Backfill missing embeddings

When vector columns exist but records lack embeddings:

1. Open **Embeddings** → **Backfill missing** (or enable scheduled backfill in settings).
2. Monitor **Background Jobs** at `/system/queue`.
3. The last job result appears on the embeddings page when complete.

## 4. Add ANN indexes

When coverage is 100% and no NULL embeddings remain:

1. Click **Add ANN indexes** on the embeddings page (or run `bin/rails embeddings:add_indexes`).
2. Confirm the **Vector search ready** indicator turns **Yes**.

The task is idempotent: it skips columns/indexes/triggers that are already correct and reinstalls missing or drifted ones. Re-running it is also the repair path when `db:schema:dump` warns that the dump came from a DB without the embedding indexes/triggers (see `docs/troubleshooting.md`). A non-zero exit — or an alert flash — means drift it could not repair safely.

## 5. Verify search

Use MCP `search_entities` or the web search UI. Hybrid search uses vectors when indexes are active.

## Check the index's recall

Semantic search compares every vector (an exact scan), so its results never depend on the ANN
indexes. An index (ANN) search mode would be faster on a big graph, but it can miss close matches; it
was measured and deferred in 1.98.0 ([plan](../plans/done/mariadb-vector-search-plan.md), step 2 and
"Decisions (Dec 2, 2026)"). `graph_mem:vector_recall` measures, on your own vectors, how much an index
search would miss, so you can decide whether to ask for that mode. Run it when exact searches get slow
on a grown graph, and again after rebuilding the indexes (for example with another M).

```bash
bin/rails graph_mem:vector_recall                          # 50 probes per table, K=100
bin/rails graph_mem:vector_recall PROBES=100 K=40,100,160  # in Docker: docker compose exec app bin/rails …
```

| Variable | Default | Meaning |
|---|---|---|
| `PROBES` | 50 | probe rows per table, picked at random among the embedded ones |
| `SEED` | 1 | the random seed (the same seed picks the same probes) |
| `K` | 100 | the index search's LIMIT; a comma-separated list compares several |

For each probe it takes the probe's own vector and compares its exact top 10 (every embedded row,
the probe left out) with the index search: the `K` nearest rows the index returns, minus unembedded
rows and the probe, top 10. For observations it also compares the channel search uses: entities ranked
by their closest active fact. It's **read-only**: it runs inside
`ActiveRecord::Base.while_preventing_writes` (any write raises) with the SQL log off, says so in its
output, and prints counts only, never a name or a text. It refuses when the VECTOR KEYs are missing
(add them first, see 4. above). Each probe costs about one exact search per channel (tens of ms at 10k
rows, well under a second at 50k), so it takes seconds on a small graph and a few minutes on a large one.

**Reading it.** Per channel and `K`: the average recall@10, the lowest probe, the probes below 0.5 and
the perfect probes (all 10 found). Decision 4's bar for an index search is an average of at least 0.8
**and** no probe below 0.5, per channel. A probe at 0 or near it means the index search never reached
that vector's neighbourhood: the index's graph has islands. A larger `K` rarely fixes that; an index
built with a larger M can (on a synthetic graph M=16 did at 1k rows but not at 10k), at a higher write
cost. For example, a live graph of 506 entities and 3,807 facts at M=6 measured 0.99 on entities (lowest
probe 0.9: clears the bar) but 0.90-0.91 on the observation channel with its lowest probe at 0.2-0.5
(doesn't). On a large graph, raise MariaDB's `mhnsw_max_cache_size` (a server variable, 16 MiB per index
by default, roughly 5-10k 768-d nodes) before judging speed: past it the index reloads its graph from
disk, which slows index searches and index writes.

## Merge suggestions: exact or ann

`suggest_merges` (the MCP tool on `/mcp/maintenance`, and `GET /api/v1/maintenance/suggest_merges`) looks,
for each embedded entity, for its nearest higher-id entities of the same type within the threshold (the
REST copy paired across types before 1.98.0). Two settings on **System › Settings › Embeddings** govern it, and nothing else (searches
stay exact whatever they say):

- **Merge suggestions: vector lookup mode** (`suggest_merges_mode`, default `exact`). `exact` compares
  each entity with every other one, which never misses a pair but costs one scan per entity, so it grows
  with the square of the graph (on a synthetic bench: about 1 ms an entity at 10k entities, 200 ms at
  50k). `ann` asks the HNSW index for each entity's nearest rows (`max(3 × 4, 100)` plus the unembedded
  rows, at most 1,000) and applies the type, id and threshold filters to those: much faster, but it can
  miss a close pair the index doesn't return, or return a farther one instead. Without the VECTOR KEYs
  it runs `exact`.
- **Merge suggestions: time budget (seconds)** (`suggest_merges_time_budget_seconds`, default 30, 1-600).
  One call stops scanning when it runs out; the MCP answer's `next_move` then starts with "Scan stopped
  after the time budget: N of M entities checked." and lists the pairs found so far; the REST answer adds
  `"stopped_by_budget": true`, `"entities_checked": N` and `"entities_total": M` (absent when the scan
  finished). To check more, raise it, pass an `entity_type`, or use `ann`.

**Before switching to `ann`**, check how much it would miss on your graph:

```bash
bin/rails graph_mem:vector_recall MERGE=1                    # 50 probes, threshold 0.3, the app's K
bin/rails graph_mem:vector_recall MERGE=1 PROBES=100 K=100,500 THRESHOLD=0.35
```

| Variable | Default | Meaning |
|---|---|---|
| `MERGE` | off | `1`: check `suggest_merges`' ann path instead of the search channels |
| `PROBES` | 50 | probe entities that have at least one exact candidate (up to 20 × `PROBES` entities are tried) |
| `THRESHOLD` | 0.3 | `suggest_merges`' threshold (its default) |
| `K` | the app's | the index's inner LIMIT; the app uses `max(3 × 4, 100)` plus the unembedded entities, at most 1,000 (marked "the app's"); a list compares others |
| `SEED` | 1 | the random seed |

Per probe it runs the probe's exact candidates (up to 3: same type, higher id, embedded, under the
threshold) and its ann candidates (the index's `K` nearest, then the same filters), and counts the share of
the exact ones the ann path found. Same guarantees as above: read-only, counts only, refuses without the
VECTOR KEYs. **Keep `exact` unless the `K` marked "the app's" shows an average of at least 0.8 and no
probe below 0.5** (Decision 4's bar, [plan](../plans/done/mariadb-vector-search-plan.md) "Decisions (Dec 3,
2026)"). Few probes ("N tried, P had one") make a weak reading: raise `PROBES`, or `THRESHOLD`. Run it again
after the graph has grown or the indexes were rebuilt.

## Changing model or dimensions

After changing model or dims in settings or ENV:

1. Test connection.
2. **Regenerate all** embeddings (destructive to existing vectors; required when dimensions change). The page asks you to type `REGENERATE`; **Drop indexes** asks for `DROP`.
3. Drop and re-add indexes if column definitions must change.

## CLI equivalents

| Operator action | Rake task |
|---|---|
| Test connection | `embeddings:check` |
| Backfill | `embeddings:backfill` |
| Regenerate | `embeddings:regenerate` |
| Add indexes | `embeddings:add_indexes` (idempotent — also reinstalls insert triggers) |
| Drop indexes | `embeddings:drop_indexes` |
| Check the index's recall (read-only, no UI) | `graph_mem:vector_recall` |
| Check `suggest_merges`' ann path before `suggest_merges_mode` = `ann` (read-only, no UI) | `graph_mem:vector_recall MERGE=1` |

All rake tasks use the same `EmbeddingConfig` resolution as the UI.
