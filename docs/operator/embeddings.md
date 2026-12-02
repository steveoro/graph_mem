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

Use the MCP `search` tool or the web search UI. Hybrid search uses vectors whenever they are present;
the indexes speed it up only in the `ann` search mode (see below).

## Search mode: exact or ann

**System › Settings › Embeddings › Search: vector lookup mode** (`vector_search_mode`, 1.98.0; the info
icon next to it says the same in short). It affects **search only**: the MCP `search` tool, the Search
page and the REST search. Merge suggestions (`suggest_merges`) and the other similarity checks
(contradictions, merge evidence, outdated facts, the summarizer's marks) don't read it.

- **exact** (the default): every embedded vector is compared with the query. It never misses a close
  match, and its cost grows with the graph.
- **ann**: semantic search reads the nearest rows from the HNSW index (the VECTOR KEYs) and applies its
  checks to them. Much faster on a big graph, but approximate: it can miss a close match the index
  doesn't reach. A search with a filter (a project, entity types, the observation perspective) always
  stays exact, and so does every search while the indexes are missing.

The value is read on every search, so a change applies at once, in every process.

**When to switch.** Keep `exact` while semantic search is fast enough. On the synthetic bench (one
workstation, 50 clusters; [plan](../plans/mariadb-vector-search-plan.md), step 2, "As built (PR C)"), an
exact entity or observation search took about 20 ms at 10k entities and 10k observations, and about
650 ms at 50k + 50k; with `ann` the 50k searches took about 170-280 ms, and recall against exact
averaged 0.8-0.87, with a few queries missing their cluster entirely. Try `ann` when exact searches
get slow on a large graph, and compare a few searches of your own in both modes before keeping it.

**Before switching to ann:**

1. **Rebuild the indexes if they were built before 1.98.0.** `embeddings:add_indexes` now builds the
   VECTOR KEYs with M=16 (MariaDB's default is 6; `EmbeddingIndexManager::INDEX_M`). An index built
   with M=6 still works, but on clustered vectors its graph breaks into islands, and an `ann` search
   that starts in the wrong one misses whole neighbourhoods. To check, run
   `SHOW CREATE TABLE memory_entities` in the database: the VECTOR KEY line reads `` `M`='16' `` when
   it was built by 1.98.0 or later. To rebuild, click **Drop indexes** (type `DROP`) and then
   **Add ANN indexes** on the Embeddings page, or run `bin/rails embeddings:drop_indexes` and then
   `bin/rails embeddings:add_indexes`. Adding needs every row embedded (backfill first) and takes a
   while on a large graph; search stays exact while the indexes are missing. Re-running
   `add_indexes` alone keeps an existing index as it is. M=16 makes writes slower than M=6: on the
   bench, a single-row insert took about 4.9 ms instead of 3.1 ms at 10k rows, and seeding ran at
   about a third of the speed.
2. **Raise `mhnsw_max_cache_size` on a larger graph.** It's a MariaDB server variable (global): the
   memory each vector index may keep its graph in, 16 MiB by default. A node takes roughly 2 KB at
   768 dimensions and M=16 (an estimate), so the default holds roughly 5-10k nodes per index; past
   that the index reloads nodes from disk and `ann` searches slow down (the 50k bench numbers above
   ran with the default). Set it to about 2-3 KB per row and table, for example 256 MiB for 50k
   entities and 50k observations, in the server's configuration (`mhnsw_max_cache_size = 256M` in a
   `[mariadb]` section; with the `docker-compose.yml` database, add
   `command: --mhnsw-max-cache-size=256M` to the `db` service and recreate it), or until the next
   restart with `SET GLOBAL mhnsw_max_cache_size = 268435456;`.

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

All rake tasks use the same `EmbeddingConfig` resolution as the UI.
