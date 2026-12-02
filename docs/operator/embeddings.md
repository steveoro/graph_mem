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
was measured and deferred in 1.98.0 ([plan](../plans/mariadb-vector-search-plan.md), step 2 and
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

All rake tasks use the same `EmbeddingConfig` resolution as the UI.
