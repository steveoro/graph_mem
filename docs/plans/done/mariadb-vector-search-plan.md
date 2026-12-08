# Plan: make MariaDB vector search use its index (plus zero-vector fixes)

**✅ DONE:** steps 0 and 1 shipped as **1.93.5** (PRs A #197 and B #198); steps 2-4 and 6 as **1.98.0** (PRs C #218, E #220,
D #222, G #224, H #225 and I, which carried the release). Step 5 was taken up by step 6. See the "As built" notes under each
step, and "Deferred" at the end for what this plan leaves open.

> Status: **in progress. Steve said go on 2026-11-25; steps 0 and 1 are done in PRs A and B, released
> as 1.93.5** (see "As built (PR A)" under step 0 and "As built (PR B)" under step 1); steps 2-4 (PRs C,
> E, D, 1.98.0) come after Dream State R2. Decisions taken by Steve on 2026-11-20 and 2026-11-24 (see
> the two "Decisions" sections). Written against `main` at `c546109` (merge of #188, Dream State R1a,
> **1.93.0**). Each kickoff rechecks its own line references against `main`.
>
> **Release renumbered (2026-11-24):** the `part_of` membership PRs took 1.93.1 and 1.93.2, so the
> mcp 1.11.0 bump became 1.93.3 and this plan's step 0 + 1 release 1.93.4 (it was 1.93.2). Later the
> same day the embedding calls moved out of the membership lock (1.93.3, a follow-up of those PRs), so
> the mcp 1.11.0 bump is now **1.93.4** and this plan's step 0 + 1 release is **1.93.5**.
> 1.97.0 is unchanged.
>
> **Release renumbered (2026-11-27):** 1.95.0 went to the first-run setup (#206, #207), so Dream State
> R1b and R1c became 1.96.0 and R2 1.97.0, and this plan's steps 2-4 are now **1.98.0**.
>
> **Step 6 added (Steve, 2026-12-01):** search ranking (per-channel RRF weights as Settings, FULLTEXT
> channels) moves here from Dream State R2, on Graphy's proposal in the R2 plan's review (#211). It joins
> 1.98.0 as PRs G, H and I; see "Step 6" and "Decisions (Dec 1, 2026)".
>
> Motivation: an outside pitch to move graph_mem onto a separate graph/vector database. A code-side
> look showed that graph_mem already stores its vectors in MariaDB 11.8 with HNSW indexes. The
> cheaper win is to make the queries able to use those indexes, and to fix how unembedded rows are
> handled. A new backend isn't needed for that.
>
> **Scope note.** At the current reference graph size (hundreds of entities, a few thousand
> observations, full embedding coverage) vector search speed is **not a bottleneck today**. The
> real bottleneck is LLM summarization on a CPU-only Ollama host, which this plan does not address.
> This plan fixes correctness now (step 0) and prepares the index path for when the graph grows.

## Goal

1. Fix the zero-vector handling bugs first (step 0).
2. Measure before changing anything (step 1).
3. Let the **unfiltered** vector channels use the HNSW index, and keep exact scans wherever a filter
   would make the index path lose rows (step 2).
4. Bring `suggest_merges` and the other similarity checks off O(N) per entity and O(N²) loops (step 3).
5. Stop loading the 3 KB vector with every entity row (step 4).
6. *(Deferred.)* FULLTEXT as an extra text signal next to `LIKE` (step 5).

Out of scope: new gems, a second database or backend, a new embedding model, MCP params or outputs.
Each step keeps the tool budget unchanged.

## Current state (main at c546109, 1.93.0)

**Storage.** `memory_entities.embedding` and `memory_observations.embedding` are
`vector(768) NOT NULL DEFAULT <zero vector>` (`db/structure.sql:219, 259`), with
`VECTOR KEY ... DISTANCE='cosine'` (`structure.sql:231, 292`; default `M=6`). `BEFORE INSERT`
triggers write a zero vector when the value is NULL (`structure.sql:244, 307`;
`app/services/embedding_vector_trigger_manager.rb`). `embedded_at` marks a real vector
(`with_embedding` scope, `app/models/memory_entity.rb:49`, `app/models/memory_observation.rb:48`).
The NOT NULL columns, triggers and index are installed by `rake embeddings:add_indexes`
(`lib/tasks/embeddings.rake:45`, `app/services/embedding_index_manager.rb`). Installs without
the index keep nullable columns.

**Producer.** `EmbeddingService` calls Ollama or an OpenAI-compatible API
(`app/services/embedding_service.rb`). The defaults are `nomic-embed-text`, 768 dims
(`app/services/embedding_config.rb:5-10`). The vector is written by a compare-and-set raw
`UPDATE` (`embedding_service.rb:357-364`).

**Hybrid search.** `HybridSearchStrategy` fuses the channels with weighted RRF, `RRF_K = 60`
(`app/strategies/hybrid_search_strategy.rb:8, 132-179`). The channels are text (64), entity vectors
(67), observation vectors grouped per entity (73) and temporal (90-97), each at `limit * 2`.

**No vector query can use the index today.** MariaDB uses a `VECTOR KEY` only for
`ORDER BY VEC_DISTANCE_*(col, <constant vector>)` (or its alias) `ASC ... LIMIT n`. EXPLAIN on
MariaDB 11.8.6 shows the index is skipped when the query has a `HAVING` on the distance, uses a
scalar subquery as the vector, wraps the distance in an expression (`d + 0`), aggregates
(`MIN(...)` with `GROUP BY`), or has a selective `WHERE` that the optimizer serves from a B-tree
index instead:

| Site | Shape | Index usable? |
|---|---|---|
| `app/strategies/vector_search_strategy.rb:33-45` (entity search) | literal vector, `HAVING < 0.85`, `ORDER BY (vec_distance + 0)` | no (wrapped on purpose) |
| `vector_search_strategy.rb:64-84` (observation search) | `MIN(VEC_DISTANCE_COSINE)` + `GROUP BY` | no |
| `app/services/import_observation_duplicate_detector.rb:88-104` | `(vec_distance + 0)` on purpose (comment at 92-99) | no, correct as is |
| `app/tools/suggest_merges_tool.rb:41-61` | subquery vector, `HAVING`, one query per entity | no |
| `app/controllers/api/v1/maintenance_controller.rb:12-30` (REST copy) | the same | no |
| `app/services/entity_merge_evidence.rb:30-39` | literal, `HAVING`, `LIMIT limit*3` | no |
| `app/services/contradiction_detector.rb:286-302` | subquery, `HAVING`, per anchor | no |
| `app/services/fact_supersede/candidates.rb:152-158` | subquery, `HAVING`, `ORDER BY vec_distance, id` | no |
| `app/services/summarizer_service.rb:221-235` | subquery, `HAVING`, no `ORDER BY` | no (not a kNN) |
| `app/services/observation_relevance_ranker.rb:51-66` | `WHERE id IN (...)` | no (not a kNN; fine) |
| `entity_merge_evidence.rb:139`, `app/services/review_policies/auto_apply_contradiction.rb:123` | pairwise distance | not a kNN (fine) |

`docs/plans/done/ui-3-plan.md:117-121` and `docs/architecture.md:121` rely on the search queries
being exact scans, since a `WHERE` there loses no recall. Step 2 keeps that guarantee for filtered
searches.

**Synthetic measurements** (MariaDB 11.8.6, 20,000 synthetic 768-d rows in 50 clusters, 5% zero
placeholders, default `mhnsw_default_m=6`, `mhnsw_ef_search=20`, `mhnsw_max_cache_size=16 MB`; one
machine; *synthetic, not live data*):

- Exact scan in the current search shape: about 40 ms per query. Estimated to grow linearly, to about
  200 ms at 100k rows and about 2 s at 1M.
- Index (ANN) top-20: about 1 ms.
- ANN recall@20 against exact, over four probes: 20, 17, 15 and 7 out of 20. The misses were near-ties
  (the top-60 distances spanned 0.246 to 0.270 on a tie-heavy set).
- **Hazard:** with the index forced and a selective filter (`WHERE entity_type = <one of 10 types>`),
  the ANN query returned **0 rows** where the exact query returned 5. The index returns its nearest
  rows *before* the `WHERE`, and the `LIMIT` caps them. This is the problem
  `import_observation_duplicate_detector.rb:92-99` describes.
- `suggest_merges` runs one scan per entity. At 20k synthetic entities over 10 types that's about
  20k × 10-15 ms, or **about 4-5 minutes** for one call (estimate from the bench).

**Text channel.** `EntitySearchStrategy` splits the query on whitespace
(`app/strategies/entity_search_strategy.rb:84-90`) and builds `LOWER(field) LIKE '%token%'` ORed
over `name`, `entity_type` and `aliases` (97-106). That's a full scan, and every candidate is loaded
and scored in Ruby (`FIELD_WEIGHTS`, 30-34) before `.first(limit)` (73-77).
`index_memory_entities_fulltext (name, aliases)` exists (`structure.sql:230`; migration
`20260227122154`), but nothing queries it: there are 0 `MATCH ... AGAINST` sites.

**Vectors loaded with every row.** `MemoryEntity` has no `ignored_columns`, so every load carries
the 3 KB vector (768 × 4 bytes). That includes the unbounded `LIKE` candidate set and
`suggest_merges`' `scope.to_a` (`suggest_merges_tool.rb:44`). The readers that actually need the
vector are `app/strategies/dream_state_compactor.rb:228-236` and `entity_merge_evidence.rb:145-152`
(`unpack("e*")`).

## Step 0 (first). Zero-vector placeholders read as "distance 0" (spec first, then fix)

**Code path (confirmed on main).** On an install with the index, an unembedded row holds the zero
vector, not NULL. The `embedding.present?` / `embedding.blank?` guards test the column, so they pass
for those rows:

- `summarizer_service.rb:222` (`contradiction_partner_ids`): the anchor comes from
  `entity.active_memory_observations` (`build_evidence`, 179-180) with no `with_embedding` filter.
- `observation_relevance_ranker.rb:53, 67` (`batch_vector_similarity`).
- `contradiction_detector.rb:287`, `maintenance_controller.rb:21`, `entity_merge_evidence.rb:24, 145`,
  `dream_state_compactor.rb:229`. These callers also filter `with_embedding`, so they're probably
  safe. The step 0 specs confirm it.

**What MariaDB 11.8.6 does with a zero vector** (checked on a scratch DB):
`VEC_DISTANCE_COSINE(<zero>, <any>)` is **NaN**. The text protocol prints it as `0`, it is not
`= 0` and not `< 0.35`, and any arithmetic on it (`d + 0`) raises
**`ERROR 1690 (22003) DOUBLE value is out of range`**. So:

1. **Summarizer contradiction marks (`summarizer_service.rb:221-235`).** As written, the query does
   **not** raise 1690: the `HAVING vec_distance < 0.35` is false for NaN. Instead, an unembedded
   observation silently never gets `[possible contradiction]`. 1690 would appear as soon as the
   query gained an arithmetic `ORDER BY` (the `+ 0` pattern used elsewhere).
2. **Ranking (`observation_relevance_ranker.rb:51-71`).** Unembedded ids are passed to
   `WHERE id IN (...)`. The NaN arrives in Ruby as `0` (inferred from the text protocol; the spec
   confirms it), so `1.0 - distance` gives a **vector score of 1.0, the maximum**. Unembedded
   observations are then pushed *up* in `summarize`, `rank_observations`, and the observation
   ordering of `get_entities` and `traverse_graph` (through `ObservationRankingService`).
3. Any exact scan whose query vector is a zero vector raises 1690 (`(vec_distance + 0)` shapes).
   Today the query vectors come from the embedding service, and rows are filtered by
   `with_embedding`, so that's a guard to keep, not a live bug.

**Specs first** (real MariaDB, synthetic rows, `OLLAMA_URL` pointed at a closed port, the index and
triggers installed by the spec's setup):

- a summarizer spec: one embedded and one unembedded observation on the same entity, with polarity
  conflict text. Expect: no exception, and the unembedded one isn't compared (documents the fixed
  behaviour);
- a ranker spec: an unembedded observation gets `nil` vector similarity, not 1.0;
- for each other guard listed above, a spec that an unembedded anchor is skipped;
- a SQL-level spec that pins the NaN behaviour (`d < x` is false, `d + 0` raises), so a future
  MariaDB that changes it shows up.

**Fix:** replace those guards with `embedded_at.present?` and add `.with_embedding` where ids are
gathered for the ranker. Small change, no migration. It changes the observation order that
`summarize`, `rank_observations`, `get_entities` and `traverse_graph` return, but only in that
unembedded rows stop getting a false top score. **Decided: ships as a bug fix, 1.93.5** (Decision 2;
no MCP params or outputs change).

**As built (PR A, on `main` at 1.93.4).** The step 0 line references held, except the compactor's
helper, which moved (`dream_state_compactor.rb:229` → `257`, `embedding_sql_literal`) and has had no
caller since before `c546109`; its guard is switched anyway, and step 4 can delete it.
- **Test schema.** The committed `db/structure.sql` already has the NOT NULL columns, the VECTOR KEYs
  and the triggers, and `db:schema:load` (CI) or `db:test:prepare` installs them, so every spec runs on
  the index install. The specs install and drop nothing: the shared context `zero-vector placeholders`
  (`spec/support/zero_vector_helpers.rb`) checks the install in `before(:all)` and fails the group
  without it, and `unembedded { … }` checks each record it creates holds the zero vector. This replaces
  the install-and-drop setup "Test burden" describes; PR B can reuse the context.
- **On the old code** 10 of the 16 new examples failed (a 17th, pinning `>=` below, came later):
  the ranker's similarity for a placeholder was 1.0 (score 0.4 with no matching token),
  `ObservationRankingService` and `summarize` ranked it first, the summarizer ran its partner query
  anchored on it, and `EntityMergeEvidence.candidates_for` (and so the tree walk) ran its merge query
  with a zero-vector literal. That last caller is **not**
  covered by `with_embedding`: the tree walk passes every entity. `ContradictionDetector` and
  `suggest_merges` (both copies) were already safe through `with_embedding`, as expected.
- **MariaDB 11.8.9** (local) matches the 11.8.6 notes above; the client reads the NaN as `0.0`
  (mysql2). One more check: `d >= x` is **true** for the NaN, so only a `<` threshold drops it.
- **Also fixed in PR A:** `review_policies/auto_apply_contradiction.rb` (`within_distance?`) guarded its
  pairwise distance with `embedding IS NOT NULL`, which a placeholder passes; the NaN then read as
  0.0, inside any distance cap, so a seeded contradiction row with an unembedded fact was auto-applied
  (a spec showed it). Its pairs normally come from `ContradictionDetector`, which compares embedded
  facts only, so it was latent; it now checks `embedded_at`.

## Step 1. Synthetic benchmark plus EXPLAIN and recall specs

- `lib/tasks/vector_bench.rake` (or `script/vector_bench.rb`): seeds N synthetic entities and
  observations into a **scratch database** created by the task. It never touches the dev or
  production database. The data is 768-d clustered vectors with 5% zero placeholders, generic names
  (`SynthEntity123`) and 10 synthetic types. The task prints p50/p95 per channel (exact and ANN) and
  recall@k against exact, as Markdown for a PR body. It also measures **write cost**: insert and
  embed throughput (rows/s, p95 per write) with and without the `VECTOR KEY`s, the numbers Decision 1
  waits for. It's opt-in, run by hand, and not part of CI.
- Specs (CI, small N of about 2,000 rows so the suite stays fast):
  - **EXPLAIN-shape specs**: for each query in the table above, assert whether
    `key = idx_*_embedding` is expected. Today none should use it; steps 2 and 3 flip the ones they
    change.
  - **recall spec**: ANN against exact recall@10 on the clustered fixture ≥ an agreed threshold
    (Decision 4: ≥ 0.8 average, no single probe below 0.5, as a starting bar).
  - **filter-hazard spec**: documents that ANN with a selective `WHERE` can return fewer rows than
    exact. This is the reason filtered searches stay exact.
- Gate the EXPLAIN specs on `MariaDB >= 11.8` and keep CI pinned to `cimg/mariadb:11.8.10` (11.8.6 until 2026-12-02). Optimizer
  output can change between minors.

**As built (PR B, 1.93.5).** `bin/rails graph_mem:vector_bench` (`lib/tasks/vector_bench.rake`,
`lib/graph_mem/vector_bench/`; how to run it: `docs/development.md`, "Vector index bench") and the specs
`spec/db/vector_index_explain_spec.rb` and `spec/db/vector_index_recall_spec.rb`. Both use one generator,
`GraphMem::VectorBench::Fixture`: a shared direction plus a cluster center plus noise, so two members of
a cluster sit at a cosine distance of about 0.3 and two clusters at about 0.6 (a first cut with
orthogonal clusters left the index stuck in a wrong cluster for many probes). The specs seed 1,000
entities and 1,000 observations in 20 clusters once per group inside a group-level transaction that
`after(:all)` rolls back (`spec/support/vector_index_fixture.rb`); the three files add about 3 s. Checked
on MariaDB 11.8.9 (local) and 11.8.6 (the `mariadb:11.8` image, CI's minor):
- **EXPLAIN.** None of the sites in the table uses the index; the line references held within a few
  lines, except `import_observation_duplicate_detector.rb`, whose query is now at 157-180 (comment
  165-172). **Correction to the table:** a scalar-subquery vector does not keep the index out:
  `ORDER BY VEC_DISTANCE_COSINE(embedding, (SELECT embedding ...)) LIMIT n` uses it on both minors, and
  so does a `WHERE embedded_at IS NOT NULL`. What keeps it out today is the `HAVING` (entity search,
  both `suggest_merges`, merge evidence, contradictions, supersede, the summarizer), `+ 0` (entity
  search, the import detector), the aggregate (observation search) or the missing `ORDER BY` (ranker,
  summarizer, pairwise). A plain one-type `WHERE entity_type = ? ORDER BY d LIMIT 10` is cost-based: on the CI
  fixture (11.8.9) EXPLAIN picks the `entity_type` B-tree for the rarer types and the vector index for
  the commoner ones (8 of 20 probes, which then returned 3-10 rows instead of 10). That is why the typed
  search keeps its `+ 0`.
- **Recall@10 on the CI fixture** (raw `ORDER BY d LIMIT 10` against exact, 40 probes): the index's
  graph differs run to run on the same rows; over 30 runs the average was 0.37-0.85 on 11.8.9 and
  0.66-0.88 on 11.8.6, with probes at 0 (the search stays in a wrong cluster) in almost every run and
  none clearing the Decision 4 bar. The spec asserts a floor of 0.2 and keeps the bar as a skipped
  example for step 2 (skipped rather than `pending`, so a lucky run can't fail the suite). Filter hazard (one of 10 types, 20 probes): exact 200 rows; the index with the
  WHERE 129-198, only 38-135 of them exact; the index's top 10 filtered afterwards 20-34.
- **Bench** (11.8.9, one workstation, default `M=6`, `mhnsw_ef_search=20`, 16 MiB cache; p50):

  | | 10k entities + 10k observations | 50k + 50k |
  |---|---:|---:|
  | entity search, exact (`limit 40`) | 21.7 ms | 717 ms |
  | entity search with a type, exact | 4.9 ms | 544 ms |
  | entity search, raw index shape | 6.6 ms (0.24 ms with a binary literal) | 43 ms (31 ms) |
  | observation search, exact | 1,158 ms | 6,849 ms |
  | observation search, raw index shape | 8.9 ms | 31.5 ms |
  | `suggest_merges`, per entity, exact (one call over every entity) | 1.5 ms (about 14 s) | 201 ms (about 159 min) |
  | recall@10, entities / observations (20 probes) | 0.39 / 0.29 (a second run: 0.40 / 0.57) | 0.34 / 0.61 |
  | INSERT with / without the VECTOR KEYs | 2.3 / 0.7 ms (401 / 1,393 rows/s) | 3.5 / 0.7 ms (220 / 1,372 rows/s) |
  | embedding UPDATE with / without (p95 with) | 1.2 / 1.0 ms (1.9 ms) | 2.6 / 1.0 ms (22 ms) |

  Runs took 43 s and 5.5 min; 200k rows was not run (seeding alone slowed from 3,030 to 1,143 rows/s
  between the two, so it would take well over 20 min). For Decision 1: the VECTOR KEYs make a
  single-row write 2.5-5 times slower at 50k rows, still a few ms (the INSERT puts the placeholder's zero
  vector into the graph too, and costs more than the embedding UPDATE that follows it).
- **Found on the way, for steps 2-3:** a `VEC_FromText('<text>')` that isn't referenced by a `HAVING`
  is parsed again for every row the query reads, about 40-130 µs a row for a full-precision 768-d
  vector. That is most of the exact observation search's cost (`MIN(...)` with `GROUP BY`, no
  `HAVING`), and it makes the raw index shape 25 times slower at 10k when it selects `d` with the text
  literal. A binary literal (or one parse per query) avoids it. Nothing changed here (no runtime change
  in PR B).

## Step 2. Index-friendly vector search for unfiltered queries; exact scans stay for filtered ones

- `VectorSearchStrategy#search`: when the index is active and the call has **no** `SearchFilter`
  scope and **no** `entity_type`, run an inner
  `SELECT id, VEC_DISTANCE_COSINE(embedding, VEC_FromText(?)) AS d ... ORDER BY d LIMIT K`. Apply the
  `embedded_at IS NOT NULL` filter, the `d < 0.85` threshold and the final `LIMIT` in an **outer**
  query. K = `limit × 4`, at least 100, plus the count of unembedded rows (cheap through
  `idx_*_embedded_at`), capped at 1,000. Unembedded placeholders are NaN and the threshold drops them,
  but they can still use up K.
- `#search_observations`: an inner ANN over observations (K as above), then the outer
  `GROUP BY memory_entity_id` with `MIN(d)` and the `perspective` filter applied outside. When
  `perspective` or a scope is set, stay exact.
- **Fallback**: if the index is missing (`EmbeddingIndexStatus`), or any filter is present, keep
  today's exact query unchanged. That keeps the "WHERE loses no recall" guarantee from
  `architecture.md:121`.
- **Setting (Decision 3, Decisions N2-N3):** `AppSettings` `vector_search_mode` = `exact | ann`,
  **default `exact`**. It's an app setting, not an MCP param. The `ann` path runs only when the
  operator sets `ann`, and the plan expects that only once the graph grows. **It governs the search
  channels only** (this step). `suggest_merges` has its own switch, `suggest_merges_mode` (step 3),
  and the scoped checks stay exact in either mode. AppSettings is rails-settings-cached, so this needs
  no migration. The Settings page gains one field with an info tooltip (see "Settings page fields
  and tooltips" below), documented in `docs/app_settings_reference.md`.
- **Recall gate:** the step 1 recall spec runs the search `ann` path and must clear the Decision 4 bar
  (≥ 0.8 average recall@10, no probe below 0.5). If the first K and the index settings don't clear
  it, step 2 tunes K, the `mhnsw_ef_search` session value or the index `M` until they do. Changing
  `M` means rebuilding the index through `embeddings:add_indexes`, with no migration. Step 2 doesn't
  merge below the bar.
- Docs: `docs/operator/embeddings.md` explains `mhnsw_max_cache_size`. The 16 MB default holds
  roughly 5-10k 768-d nodes (estimate). Raise it before switching to `ann` on a larger graph.
- With the default `exact`, result order doesn't change. With `ann` it can, because ANN is
  approximate; that's the operator's choice (Decision 3). No MCP params or outputs change.

**As built (PR C, for 1.98.0; branch `claude/vector-c-ann-search`).** Line references rechecked on `main`
at `8da09929` (1.97.0): `architecture.md:121` is now `:124`; the strategy's queries were where step 1
left them. **Step 2's ANN path is deferred** (Steve, 2026-12-02; "Decisions (Dec 2, 2026)"), so PR C ships
the exact search's speed-up and the tooling to decide on ANN later. No setting, no migration, no gem, no
MCP change (tool counts 12 / 9 / 22, `spec/fixtures/mcp/snapshots/` untouched); searches return the
1.97.0 rows in the same order.
- **Binary literal.** `VectorSearchStrategy#search` and `#search_observations` pass the query vector as
  `VectorQuery.literal` (`x'<packed float32>'`, VectorQuery's only method) instead of `VEC_FromText('<text>')`.
  Both stay exact scans. `spec/db/vector_search_exact_identity_spec.rb` runs the 1.97.0 queries (copied
  into the spec) next to the strategy on the clustered fixture, every probe: untyped, typed, scoped and
  perspective searches return the same rows, in the same order, at the same distances, also with every
  row (limit 1,000), and `VEC_FromText(<text>) = <binary literal>` holds for 40 vectors.
- **`graph_mem:vector_recall`** (`GraphMem::VectorRecall`, `lib/tasks/vector_recall.rake`): a read-only
  recall check on the configured database, the reading behind "Decisions (Dec 2, 2026)" as a task.
  `PROBES` random embedded rows per table (default 50, `SEED` default 1), each probe's exact top 10
  against the index's inner `ORDER BY VEC_DISTANCE_COSINE(...) LIMIT K` (`K` default 100, a list
  allowed), the outer query dropping unembedded rows and the probe; for observations also entities by
  their closest active fact. It prints counts only (rows, the index M, per channel and K the average and
  lowest recall, the probes below 0.5, the perfect probes), runs inside
  `ActiveRecord::Base.while_preventing_writes` with the SQL log off, and refuses without the VECTOR KEYs.
  Operator docs: `docs/operator/embeddings.md`, "Check the index's recall".
- **The deferred ANN shape is tooling only:** `GraphMem::VectorAnn` (`lib/graph_mem/vector_ann.rb`) keeps
  the inner query, the k formula (max(limit × 4, 100) + the rows the outer filter drops, unembedded and,
  for observations, not active; at most 1,000, never below the limit) and the two search channels'
  outer queries. `graph_mem:vector_bench` times it next to exact and reports its recall, and takes
  `INDEX_M=` to rebuild the VECTOR KEYs at another M. The app never calls it.
- **Unchanged from `main`:** the VECTOR KEYs keep MariaDB's default M (`db/structure.sql`,
  `EmbeddingIndexManager`); the recall spec's Decision 4 example is skipped again ("ANN path deferred
  (Steve, 2026-12-02); see the plan"); the EXPLAIN and filter-hazard specs are as step 1 left them.
- **The Settings info-tooltip component moves to PR D** (with its first user, `suggest_merges_mode`): it
  was built in this branch's `e1b8cda0` and reverted here; D cherry-picks `e1b8cda0` and adds back the
  `system.settings.info_button` locale key, which sat in `9dc69c2a`'s locale hunk. **D's own
  `suggest_merges_mode` `ann` path is to be reconfirmed with Steve at D's kickoff**, given the recall
  findings below.
- **Existing spec edited:** `spec/strategies/vector_search_strategy_spec.rb` (its stubbed SQL-shape
  example expected `VEC_FromText`; it now expects the binary literal).
- **Bench, exact search with the binary literal** (one workstation, MariaDB 11.8.9, M=6, 16 MiB
  `mhnsw_max_cache_size`; p50, limit 40; PR B's numbers had the text literal):

  | | 10k + 10k, PR B | 10k + 10k, PR C | 50k + 50k, PR B | 50k + 50k, PR C |
  |---|---:|---:|---:|---:|
  | entity search, exact | 21.7 ms | 19.5 ms | 717 ms | 624 ms |
  | entity search, one type | 4.9 ms | 3.2 ms | 544 ms | 538 ms |
  | observation search, exact | 1,158 ms | 16.0 ms | 6,849 ms | 679 ms |
  | deferred ANN path, entities / observations | — | 3.2 / 9.4 ms | — | 222 / 213 ms |
  | deferred ANN path's recall vs exact, entities / observations (limit 40) | — | 0.50 / 0.61 | — | 0.48 / 0.41 |

- **Measured in this PR's first round (built, then withdrawn by the deferral).** The ANN path behind a
  `vector_search_mode` setting cleared Decision 4's bar on the CI fixture only after the index's M went
  from 6 to 16. Recall@10 of the ANN shape against exact on the CI fixture (1,000 + 1,000 rows, 20
  clusters, built in a transaction as the spec does; 40 probes a run):

  | M | K | `mhnsw_ef_search` | runs | average | lowest probe | runs clearing the bar |
  |---|---|---|---:|---|---:|---:|
  | 6 | 10 / 40 / 100 | 20 | 3 each | 0.68-0.76 / 0.81 / 0.83 | 0.0 | 0 |
  | 6 | plan (~150) | 20 / 100 / 400 | 10 / 10 / 3 | 0.83 / 0.83 / 0.78 | 0.0 | 0 |
  | 6 | 500 | 20 | 3 | 0.83 | 0.0 | 0 |
  | 8 | plan | 20 / 100 | 10 each | 0.96 | 0.0 | 2 of 10 |
  | 12 | plan | 20 | 10 | 0.998 | 0.4 | 9 of 10 |
  | 16 | plan | 20 | 23 | 0.997 | 0.7 | 23 of 23 |
  | 24 | plan | 20 / 100 / 400 | 3 | 0.998 | 0.9 | 3 of 3 |

  At M=6 the clustered fixture's HNSW graph breaks into islands (an index search with `LIMIT 150`
  returned about 55 rows, one cluster), so neither K nor `mhnsw_ef_search` helps (MariaDB searches at
  least LIMIT candidates, so `mhnsw_ef_search` is moot once K >= 100). On the bench's larger fixture (50
  clusters, committed rows) the bar wasn't met at any setting tried: at 10k rows M=16 found 0.80-0.84 of
  the exact results with 3-4 of 20 probes below 0.5, and M=32 with K up to 1,000 and `mhnsw_ef_search`
  200 still left probes at 0; at 50k M=16 found 0.80-0.86. M=16 also slowed single-row writes with the
  VECTOR KEYs (10k rows: an INSERT 3.1 to 4.9 ms, an embedding UPDATE 1.3 to 2.3 ms; seeding to a third of
  the speed). The synthetic clusters are tight and equidistant (0.3 inside, 0.6 between); the live
  reading in "Decisions (Dec 2, 2026)" is the better guide, and `graph_mem:vector_recall` repeats it on any
  install.

## Step 3. `suggest_merges` and the other similarity checks

- `suggest_merges` (MCP tool) and `GET /api/v1/maintenance/suggest_merges`: stop `scope.to_a` over
  every embedded entity. Iterate in id batches without loading the vector. For each entity, run an
  inner ANN query (literal vector, `ORDER BY d LIMIT K`), then apply the type filter, `id > ?`,
  `embedded_at` and the threshold outside. Same-type filtering stays in the outer query, so K must be
  generous. The ANN query is used only when **`suggest_merges_mode`** is `ann` (Decision N2: its own
  switch, separate from `vector_search_mode`); with `exact` (the default) the batching applies and
  each per-entity query stays exact, with the same candidates as today.
- **Setting `suggest_merges_mode` (Decision N2):** `AppSettings` field, `exact | ann`, **default
  `exact`**, not an MCP param, no migration. It governs only `suggest_merges`' per-entity inner query,
  for the MCP tool and the REST copy alike. `vector_search_mode` doesn't affect it, and it doesn't
  affect search.
- **Recall gate for the merge `ann` path (Decision N2; replaced by "Decisions (Dec 3, 2026)": an operator
  check, `graph_mem:vector_recall MERGE=1`, instead of a CI bar):** the step 1 recall spec gains a
  `suggest_merges` probe set: in `ann` mode, the candidate pairs found per probe entity against exact
  must clear the same Decision 4 bar (≥ 0.8 average, no probe below 0.5). If they don't, step 3 raises
  K (the step 2 tuning of `mhnsw_ef_search` and `M` applies too). Step 3 doesn't merge below the bar.
- **Time budget (Decision 6, Decision N1):** the scan stops when a wall-clock budget runs out. The
  budget is the `AppSettings` field **`suggest_merges_time_budget_seconds`** (integer, **default 30**,
  validated as a positive integer through `validates: { numericality: { greater_than: 0,
  less_than_or_equal_to: 600 } }`; the 600 s cap is a proposal so a typo can't make one call run for
  hours, and it gives the Settings page its "Accepted range: 1–600" line). No migration
  (rails-settings-cached). It applies to the MCP tool and `GET /api/v1/maintenance/suggest_merges`
  alike, read once at the start of each call. When the budget runs out, the scan says so with **one
  line in its existing text output** (for example "Scan stopped after the time budget: N of M
  entities checked."), with **no new field**. It still stops at `limit` as today.
- `EntityMergeEvidence.candidates_for`, `ContradictionDetector#find_contradiction_pairs`,
  `FactSupersede::Candidates`, `SummarizerService#contradiction_partner_ids`: replace the
  scalar-subquery vector with the loaded literal (it removes one subquery per row) and move `HAVING`
  to an outer query. These are scoped to one entity, a subtree or an id list, so **they stay exact**.
  That's a cost cleanup with no recall change.
- One shared helper (`VectorQuery.nearest(relation, vector, k:, exact:)`) builds both shapes, so the
  rule "filtered → exact, unfiltered → inner ANN" lives in one place. **The helper reads no setting**:
  each caller passes `exact:` from its own switch (`vector_search_mode` for the search channels,
  `suggest_merges_mode` for `suggest_merges`, always `true` for the scoped checks above).
- **MCP tool behaviour** (approved, Decision 6): `suggest_merges` can stop early on the budget, with
  the text line above. In `ann` mode (`suggest_merges_mode`) it can also return different candidates
  when ANN misses near-ties. The params, output fields and tool count stay unchanged.

**As built (PR D, for 1.98.0; branch `claude/vector-d-suggest-merges`).** Line references rechecked on `main`
at `d547ae17` (PRs C and E merged): `suggest_merges_tool.rb:36-77`, `maintenance_controller.rb:7-45`,
`entity_merge_evidence.rb:24-46` (VEC_FromText of the stored vector since PR E), `contradiction_detector.rb:277-326`,
`fact_supersede/candidates.rb:150-161`, `summarizer_service.rb:211-241`. No migration, gem or package; no MCP
parameter, output field or tool count change (12 / 9 / 22, `spec/fixtures/mcp/snapshots/` byte-identical); the
`suggest_merges` description is unchanged. Steve's kickoff decision is "Decisions (Dec 3, 2026)".
- **`VectorQuery.nearest(relation, vector, k:, exact:, max_distance:, ann_k:)`** builds both shapes and reads no
  setting. `exact`: the relation's rows with their distance in an inner query, the threshold in an outer `WHERE`,
  ordered by `(vec_distance + 0)` (without the `HAVING`, MariaDB merges the inner query and could serve a plain
  `ORDER BY <distance> LIMIT n` from the index; the `+ 0` keeps it out, as the EXPLAIN spec pins). `ann`: PR C's
  inner query (`nearest_sql`, promoted from `GraphMem::VectorAnn` with `ann_k`, `capped_count` and `index_ready?`;
  VectorAnn keeps only the deferred search tooling and delegates), the relation's filters, the threshold and the
  limit outside. `VectorQuery.within` is the unordered exact form (the summarizer's partners have no `ORDER BY`).
- **The scoped checks** pass `exact: true` and read the anchor's stored vector once (one `pluck` per call for the
  contradiction detector's anchors and the summarizer's marks; `stored_vector` for merge evidence and supersede),
  sent as a binary literal; their `HAVING` moved to the outer query. Merge evidence's distance query reads ids only
  and loads its few candidates afterwards with the default columns, so callers (the compactor's `pick_survivor`)
  see full records. **Identity:** `spec/db/vector_scoped_checks_identity_spec.rb` runs the 1.97.0 queries (copied
  in) next to the new ones on the clustered fixture: merge evidence at the default and a wider review distance
  and with 150 rows (and the scored matches, with aliases to lift them over the review floor), contradiction
  candidates over every entity and a subset at two distances, supersede distances on a 300-member project, and the
  summarizer's partners (`LIMIT 5` without `ORDER BY` included): the same rows, in the same order, at the same
  distances. A canary (the exact order flipped, the summarizer's limit at 4) fails four of its six examples.
- **`suggest_merges` and its REST copy** run one `SuggestMergesScan`: the embedded entities in id batches of 500
  (`find_each`; ids, names and types, never the vector), each one's vector read with `stored_vector`, then
  `VectorQuery.nearest` for its 3 nearest higher-id, embedded entities of the same type under the threshold (the
  REST copy too, since Steve's answer 2 of Dec 3; it paired across types before); candidate rows carry id, name
  and type only. `suggest_merges_mode` and the budget are read once per call;
  `ann` needs the VECTOR KEY (else exact), with `ann_k` = `VectorQuery.ann_k(3)` plus the unembedded entities (PR
  C's formula: 100 + unembedded, at most 1,000), counted once per call. Kept at review (2026-12-03): a live graph
  has no unembedded entities, so `ann_k` is 100 there, and the added count keeps the outer filter fed; **a graph
  with many unembedded rows pushes `ann_k` to its cap of 1,000** (the bench's 5% placeholders: 619 at 10k, 1,000
  at 50k), which makes the ann path slower than exact there. In `exact` mode the candidates are the MCP
  tool's 1.97.0 ones (`spec/db/suggest_merges_ann_spec.rb`: its 1.97.0 per-entity query and the whole scan; the
  REST copy's cross-type query was checked the same way until answer 2 made it same-type). The `ann` path is pinned for correctness (same type, higher id, embedded, under the threshold,
  nearest first, never nearer than exact's i-th, the index read with the planned LIMIT, the limit and the budget),
  not recall (Dec 3).
- **The budget line.** The MCP tool's text output is the JSON of its result, whose only free-text field is
  `next_move`; a stopped scan puts "Scan stopped after the time budget: N of M entities checked." before the usual
  hint there (M = the entities the scan covers, `entity_type` applied). No new MCP field (Steve's answer 1 of
  Dec 3). The REST answer, which has no text field, adds `stopped_by_budget: true`, `entities_checked` and
  `entities_total` then (answer 3; absent when the scan finished; Swagger and the REST reference document them),
  and the log gets the line (`[suggest_merges] …`). The operator UI's Review › import of a live scan runs the tool
  and ignores `next_move`.
- **Settings** (Embeddings tab, last, in this order): `suggest_merges_mode` (select, `:vector_lookup_mode`
  validator, blank stores `exact`; read uncached through `AppSettings.suggest_merges_ann?`) and
  `suggest_merges_time_budget_seconds` (1-600; uncached and clamped through `AppSettings.suggest_merges_budget_seconds`).
  The tooltip component is `e1b8cda0` cherry-picked, plus the `info_button` key; its request and system specs moved
  from `vector_search_mode` to the two fields. Wording changes from the drafted keys: the mode's tooltip adds the
  recall check (Dec 3) and its description says "check recall before ann"; the budget's tooltip says the MCP
  tool's answer gives the count (REST has no text) and adds "filter by entity type".
- **`graph_mem:vector_recall MERGE=1`** (`THRESHOLD`, default 0.3; `K`, default the app's `ann_k`; `PROBES`
  probe entities that have an exact candidate, at most 20 × `PROBES` tried): per probe, the share of
  `SuggestMergesScan`'s exact candidates its ann path finds; read-only, counts only. Its spec checks the exact side
  against a brute-force cosine ranking in Ruby and pins the ann side's filters and inner LIMIT.
- **Also changed:** `MemoryEntity`'s counter default skips a narrowed select; existing specs edited for the new SQL
  (the zero-vector examples of the contradiction detector, the summarizer, the tool and the REST copy grepped the
  subquery's id; merge evidence's private literal helper; the EXPLAIN signatures; `vector_recall_spec`'s stub). The
  search channels keep their own exact shapes (PR C's identity spec); there is no `vector_search_mode`.
- **Bench** (one workstation, MariaDB 11.8.9, M=6, `mhnsw_ef_search` 20, 16 MiB cache; **synthetic** rows: 50
  clusters, 5% zero-vector placeholders, 10 types; p50 / p95 of 20 anchors; "before" is `main` at `d547ae17`):

  | `suggest_merges` | 10k, before | 10k, PR D | 50k, before | 50k, PR D |
  |---|---:|---:|---:|---:|
  | one entity, exact (PR D: with its vector read) | 1.13 / 17.1 ms | 1.47 / 22.5 ms | 200 / 516 ms | 199 / 511 ms |
  | one entity, ann (`ann_k` 619 / 1,000) | — | 3.99 / 13.8 ms | — | 231 / 381 ms |
  | one call, limit 20, exact / ann | — | 37 / 64 ms (8 / 13 entities) | — | 4.3 / 3.1 s (8 / 13 entities) |
  | one call past every pair, 30 s budget, exact | every entity, no budget (estimate 10.7 s) | 20.6 s, all 9,481 entities, 18,860 pairs | every entity, no budget (estimate 159 min) | stopped at 30.5 s: 57 of 47,514 entities |
  | the same, ann | — | stopped at 30.0 s: 8,005 of 9,481 | — | stopped at 30.2 s: 163 of 47,514 |
  | ann candidates' share of exact's (synthetic) | — | 0.553, 33 of 81 entities below 0.5 | — | 0.455, 52 of 96 below 0.5 |
  | merge evidence, one entity (exact) | 4.24 / 9.10 ms | 3.69 / 8.18 ms | 204 / 513 ms | 192 / 486 ms |

  The ann path is slower than exact here because the placeholders push `ann_k` to 619 and 1,000: at `K` 100 one
  entity took 1.02 ms at 10k and 46 ms at 50k (p50, 40 anchors), its share of exact's 0.52 and 0.32. On this
  fixture's islands (PR C) neither K clears Decision 4's bar; the live graph's entity channel did (0.99 at K
  100-160), which is why the operator's `MERGE=1` reading decides. **The exact shape's outer `WHERE`**, measured
  against a `HAVING` on the same binary literal and columns (40 anchors × 3, run in sequence): 1.39 against 1.23
  ms at 10k (the distance is computed twice), and 26 against 46 ms at 50k, where the buffer pool warmed as the
  shapes ran, so that one is inconclusive; both beat 1.97.0's shape (1.45 ms, 123 ms). 200k rows was not run (as
  in B, C and E). Kept at review (2026-12-03): the outer `WHERE` with `(vec_distance + 0)`, as the plan asks and
  the identity spec covers; a `HAVING` would gain about 0.16 ms an entity at 10k.

## Settings page fields and tooltips (steps 2 and 3; Decision N3)

Steve's requirement: each of the three new settings gets an **info tooltip** that says plainly what it
controls and which feature it affects, so `vector_search_mode` and `suggest_merges_mode` can't be
confused.

**How the Settings page renders help today** (checked on `main`): every field comes from
`SettingsSchema` (`app/services/settings_schema.rb`) and renders through
`app/views/system/settings/_field.html.haml`: a label (`system.settings.fields.<key>.label`), the
input, and an **always-visible hint paragraph** `%p.system-hint{ id: "setting_<key>_help" }` with the
text of `system.settings.fields.<key>.description` (the input points at it with
`aria-describedby`; `SettingsFieldsHelper#settings_field_input`), then the accepted range for numeric
fields. Locale file: `config/locales/system_settings.en.yml`. **There is no tooltip or info-icon
component on the Settings page today** (the only tooltip in the app is the Explore graph's node
tooltip, `app/javascript/graph/tooltip.js`, which doesn't fit a form).

**So:** keep the existing pattern (label + short `.description` hint) and add a small accessible info
tooltip, rendered by `_field` only when the optional key `system.settings.fields.<key>.tooltip`
exists (so no other field changes):

- an info button right after the label: `%button.system-info{ type: "button", aria: { label:
  t("system.settings.info_button", label: t(field.label)), describedby: "setting_<key>_tip",
  expanded: "false" } }` showing an "i" glyph. It's a
  real `<button>`, so it's keyboard focusable, and it never submits the form;
- the tip: `%span.system-info__tip{ id: "setting_<key>_tip", role: "tooltip", hidden: true }` with the
  `.tooltip` text;
- shown on hover and on keyboard focus, toggled on click/tap (touch), hidden with **Escape** and on
  blur. CSS in `app/assets/tailwind/system.css` (`.system-info`, `.system-info__tip`, using the
  existing `--color-ui-*` tokens) plus a tiny Stimulus controller (`settings_tip_controller.js`,
  about 20 lines, no new package) for Escape, the click toggle and `aria-expanded`;
- the text stays in the DOM (`hidden` toggled), so screen readers read it through
  `aria-describedby`; the always-visible `.description` hint stays as today.
- spec: a request/view spec that the three fields render the button and the tip with the
  `aria-describedby` link, and that a field without a `.tooltip` key renders no button.

**Where:** the three fields go in the **Embeddings** tab (`define_group(:embeddings, ...)`), after the
embedding fields, in this order: `vector_search_mode`, `suggest_merges_mode`,
`suggest_merges_time_budget_seconds`. The two modes use `input: :select, choices: %w[exact ann]` and a
validator `:vector_lookup_mode` in `SettingsSchema::Validators` that accepts `exact` and `ann` and
stores the blank option ("— use ENV / default —") as `exact`. Readers treat any value other than `ann`
as `exact`. The budget is a plain integer field (its range comes from the `validates` above). The
labels name the feature first, so the two modes differ at a glance.

**Drafted `en` locale keys** (`config/locales/system_settings.en.yml`):

```yaml
en:
  system:
    settings:
      info_button: "About: %{label}"   # the info button's aria-label
      fields:
        vector_search_mode:
          label: "Search: vector lookup mode"
          description: "Search only. exact (default) or ann; see the info icon."
          tooltip: "How semantic search finds similar memories. exact checks every vector: slower on big graphs, never misses. ann uses the HNSW index: much faster, may rarely miss a close match. Affects search only, not merge suggestions. Searches with a filter always stay exact."
        suggest_merges_mode:
          label: "Merge suggestions: vector lookup mode"
          description: "Merge suggestions only. exact (default) or ann; see the info icon."
          tooltip: "How merge suggestions (suggest_merges) find entities that look like duplicates. exact compares each entity with every other one: slower on big graphs, never misses a pair. ann uses the HNSW index: much faster, may rarely miss a close pair. Affects merge suggestions only, not search. The time budget below still applies."
        suggest_merges_time_budget_seconds:
          label: "Merge suggestions: time budget (seconds)"
          description: "Merge suggestions only. Default 30."
          tooltip: "The most seconds one merge suggestions run (suggest_merges, from MCP or the REST API) may take. When time runs out it stops and its text says how many entities it checked. To check more, raise this or switch merge suggestions to ann. Affects merge suggestions only, not search."
```

**Docs:** `docs/app_settings_reference.md`, Embeddings section, gains the three rows (setting,
default, range, effect) with the same plain wording, and says which switch affects which feature.

## Step 4. Stop loading the 3 KB vector with every entity row

- `MemoryEntity` and `MemoryObservation`: exclude `embedding` from default selects. Either
  `self.ignored_columns += ["embedding"]` with an explicit `pluck`/`select` where it's read, or a
  default scope through `select(column_names - ["embedding"])`. The step 4 kickoff picks one after
  checking that `ignored_columns` doesn't break the raw `UPDATE` writers.
- Explicit readers: `app/strategies/dream_state_compactor.rb:228-236`, `entity_merge_evidence.rb:145-152`, the
  `embedding_service.rb` binary helpers (126-136), the merge snapshot (`entity_merge_snapshot.rb:10`,
  `embedding_hex`) and the step 0 guards (these switch to `embedded_at`).
- `as_json` already leaves the vector out (`memory_entity.rb:53-56`), so no output changes. This is a
  pure performance change and needs no approval beyond the plan.

**As built (PR E, for 1.98.0; branch `claude/vector-e-no-default-vector`).** Line references rechecked on
`main` at `0e114492` (PR C merged): the compactor's reader is `dream_state_compactor.rb:270-281`, merge
evidence's `entity_merge_evidence.rb:156-167`, the binary helpers `embedding_service.rb:122-141`, the merge
snapshot `entity_merge_snapshot.rb:21-22, 50-51`, `as_json` `memory_entity.rb:55-57`. No migration, gem,
setting or MCP change (tool counts 12 / 9 / 22, `spec/fixtures/mcp/snapshots/` untouched).
- **Picked `ignored_columns`**, in a concern both models include (`EmbeddingColumn`,
  `app/models/concerns/embedding_column.rb`). Checked first, as the kickoff asked: the vector is only ever
  written by raw SQL that names the column itself (`EmbeddingService#store_vector`, the merge undo's
  `UNHEX`, the spec helpers' `UPDATE`s, the bench fixture's INSERTs), so ignoring it in the model changes
  none of them. A model INSERT now leaves the column out instead of sending `NULL`: the row takes the
  column's default, the zero vector (NULL on an install without the VECTOR KEYs), where the trigger used to
  replace the `NULL` with the same zero vector; the spec checks the placeholder. An install whose column
  default drifted (`embeddings:add_indexes` warns of it and leaves an indexed column alone) still inserts:
  on MariaDB 11.8.9 in strict mode, an INSERT that leaves out a NOT NULL column with no default succeeds
  when the BEFORE INSERT trigger fills it (checked on a scratch table); with neither a default nor the
  trigger, both the old and the new INSERT fail. The default-scope option
  was rejected: `select(column_names - ["embedding"])` as a default scope turns every `count` into a
  multi-column `COUNT(...)` (an SQL error), prepends its columns to every `select(:id)` subquery ("Operand
  should contain 1 column"), and comes back through every `unscoped`.
- **A missed reader fails loudly.** With the column ignored, `record.embedding` raises `NoMethodError`
  and `Model.new(embedding: …)` `ActiveModel::UnknownAttributeError`, but `record[:embedding]` and
  `read_attribute` would read nil (a default scope has the same hole through `read_attribute`). So the
  concern overrides `read_attribute` for that one name: unless the query selected the column, it raises
  `ActiveModel::MissingAttributeError` naming the explicit reads. `attributes["embedding"]` is the one
  silent path left (nothing reads it). Canary: with merge evidence's old reader put back, 12 examples fail
  (merge evidence, the compactor, the dream-state acceptance specs, the compaction job), although its
  `rescue StandardError` turns the `NoMethodError` into "no candidates".
- **Explicit reads:** `Model.stored_vector(id)` (the unpacked floats, nil for no row) and
  `pluck(:embedding)`; a query that selects the table's `*` still gets the column (as an extra attribute).
- **Every reader found** (`app/`, `lib/`, `config/`, rake tasks, specs):
  - *Read the loaded attribute, switched:* `EntityMergeEvidence.vector_sql_literal` → `MemoryEntity.stored_vector`
    (new example: an entity loaded without the vector finds its pair, with the literal the column gave);
    `DreamStateCompactor#embedding_sql_literal` had no caller (PR A's note) and is deleted with its spec
    example; the bench's `merge_ann` channel → `MemoryEntity.stored_vector` (covered by the bench's
    end-to-end spec); `spec/services/observation_relevance_ranker_spec.rb` stubbed `embedding: nil` on
    `instance_double`s, which a verifying double now refuses (the ranker never read it): stubs removed.
  - *Explicit SQL or `pluck`, unchanged and passing:* `GraphMem::VectorRecall` (`SELECT embedding`), the
    merge snapshot (`pick(Arel.sql("HEX(embedding)"))`), `spec/lib/graph_mem/vector_recall_spec.rb`
    (`pick(:embedding)`, `pluck(:id, :embedding)`), `spec/support/zero_vector_helpers.rb`
    (`pick(:embedding, :embedded_at)`).
  - *`except("embedding")` that is now a no-op, kept as a guard for a record loaded with `*`:* `as_json` in
    both models, `Auditable#auditable_snapshot`, the merge snapshot's source, `ChangeSetUndo::Merge::NOT_RESTORED`,
    `spec/support/sql_exchange_helpers.rb`.
  - *Not readers:* the binary helpers `embed_entity_binary` / `embed_observation_binary` embed the record's
    text and pack the result; the step 0 guards already read `embedded_at` (no `embedding.present?` left);
    every distance query computes in SQL (both search channels, the ranker, the summarizer, contradictions,
    supersede, the import detector, the SQL import's review seeds, the auto-resolve policy, `suggest_merges`
    and its REST copy, `pair_distance`, `VectorAnn`); the SQL exchange writes named columns and never the
    vector; no `dup`, `becomes`, `attributes` copy or `embedding_changed?`-style check of these models exists.
  - *Still load the vector for their few rows, deliberately unchanged:* the entity search's
    `select("memory_entities.*", distance)` (at most `limit` rows; PR C's identity spec pins its rows and
    order), `suggest_merges` and its REST copy (3 candidates per entity) and `EntityMergeEvidence.candidates_for`
    (`limit × 3`), which D rewrites, and `StaleMemoryScanner.addressed_items` (`memory_observations.*`).
- **Bench:** `graph_mem:vector_bench` gains a Row loading section (`GraphMem::VectorBench::RowLoad`): each
  load runs with every column, as 1.97.0 loaded it (the two models stop ignoring the column for the block),
  then with the default select. Its write-cost INSERT now leaves the vector column out, as the app's does.
  One workstation, MariaDB 11.8.9, the bench's synthetic rows (no descriptions, observations of a few words,
  so the vector is most of a row; a real row's text makes the share smaller); p50 of 20 runs, then for one
  load the bytes Ruby malloc'd (GC off for the load) and `Bytes_sent`:

  | Load (rows at 10k / 50k) | 10k, every column | 10k, default | 50k, every column | 50k, default |
  |---|---:|---:|---:|---:|
  | One project's entities, `where(project_id:).to_a` (995 / 4,990) | 9.8 ms, 3.0 MB, 3.1 MB | 7.5 ms, 38 KB, 132 KB | 438 ms, 14.8 MB, 15.3 MB | 435 ms, 179 KB, 666 KB |
  | The same with their observations preloaded (2,007 / 9,963) | 37.7 ms, 6.3 MB, 6.2 MB | 30.9 ms, 380 KB, 269 KB | 950 ms, 31.3 MB, 30.5 MB | 929 ms, 1.2 MB, 1.3 MB |
  | The entity with the most observations, with them (8 / 9) | 0.43 ms, 31 KB, 29 KB | 0.49 ms, 8 KB, 5 KB | 0.45 ms, 34 KB, 32 KB | 0.49 ms, 8 KB, 5 KB |
  | Every embedded entity, `suggest_merges`' scan (9,481 / 47,514) | 75 ms, 28.2 MB, 29.0 MB | 56 ms, 313 KB, 1.2 MB | 609 ms, 141 MB, 145 MB | 428 ms, 1.5 MB, 5.9 MB |

  The bytes Ruby mallocs drop 17 to 93 times and the bytes MariaDB sends 23 to 25 times wherever rows are
  many; the time 18 to 30% for the big loads at 10k and for the full scan at 50k. Where MariaDB's own read
  dominates (one project's members at 50k, about 435 ms either way, 950 / 929 ms with their facts) the time
  barely moves: the server reads the same rows in both cases and only sends less. A single entity with its
  facts is too small to measure. The
  search channels kept PR C's numbers (10k: entity 20.8 ms, typed 3.9 ms, observations 17.3 ms; 50k: 635,
  533, 622 ms). 200k rows was not run (as in B and C).
- **Deviations from the step:** the concern, `stored_vector` and the `read_attribute` guard (the step says
  only "explicit `pluck`/`select` where it's read"); the compactor's dead reader deleted rather than
  switched; the plan's reader list named the binary helpers and the merge snapshot, which never read the
  loaded attribute (no change); the `*` selects above stay.

## Step 5 (deferred). FULLTEXT as an extra text signal alongside `LIKE`

**Deferred by Decision 7: not scheduled, no PR.** It's kept here for a later decision. **Taken up by Step 6
(Steve, 2026-12-01):** its entity channel is Step 6's 6b, and the observations' index it left out is 6c.
The findings below still hold.

Checked on MariaDB 11.8.6 with `utf8mb4_general_ci` and InnoDB defaults:

- `innodb_ft_min_token_size = 3`: tokens of 1-2 characters (`ui`, `gm`) are never indexed.
- `_` is a word character: `graph_mem` is one token, so `graph` doesn't find it (a boolean
  `graph*` does).
- CamelCase isn't split: `Sweep` doesn't find `RelationTypeSweep`, while `LIKE '%sweep%'` does.
- Hyphens split tokens. Matching ignores case and accents (`citta` finds `Città`).
- The default stopword list applies. Changing the token size or stopwords means rebuilding the
  index (server settings). FT changes become visible at commit. Deleted rows linger in the FT index
  until `OPTIMIZE TABLE`.

So FULLTEXT **can't replace** `LIKE` for graph_mem's identifier-style names. The proposal is a
boolean-mode prefix match (`MATCH(name, aliases) AGAINST('tok*' IN BOOLEAN MODE)` for tokens of 3 or
more characters). It would be used either as a fifth RRF channel with a low weight, or to bound the
`LIKE` candidate set on large graphs, in both cases fused with `LIKE` rather than replacing it. The
existing index is reused, so there's no migration. A FULLTEXT index on
`memory_observations.content`, where FT fits prose better, **would need a migration and Steve's
approval** (not in this plan).

The quality gain isn't proven. If it's ever picked up, it ships only with a before/after on a fixed
synthetic query set, and it changes result order, so it needs Steve's approval then.

## Step 6. Ranking: per-channel RRF weights and FULLTEXT channels (1.98.0)

**Steve's decision of 2026-12-01, on Graphy's proposal in the Dream State R2 plan's review (#211):** search
ranking is this plan's, not R2's. Sized here; no code now. Each part gets its own kickoff.

**Today.** `HybridSearchStrategy#build_score_maps` (`app/strategies/hybrid_search_strategy.rb:132-182`) fuses
four channels with RRF (`RRF_K = 60`, `:8`). Only the text channel is weighted, by its own score
(`(1.0 + normalized)`, `:146`); the entity-vector (`:153`), observation-vector (`:166`) and temporal (`:179`)
channels each add a plain `1 / (RRF_K + rank + 1)`. Entity search and `search`'s subgraph mode match text
with `LIKE` (`entity_search_strategy.rb:94-100`, `subgraph_search_service.rb:161-165`), although
`index_memory_entities_fulltext (name, aliases)` exists (`db/structure.sql:230`).

- **6a. Per-channel RRF weights as Settings** (PR G). One float setting per channel (`search_weight_text`,
  `search_weight_entity_vector`, `search_weight_observation_vector`, `search_weight_temporal`, and the
  FULLTEXT channels' once they exist), default 1.0, range 0 to 3, each with an info tooltip (Decision N3's
  component). The text channel keeps its own score term, multiplied by its weight. With every weight at
  1.0 the order is today's, and a spec pins that. Applied in `HybridSearchStrategy` only: subgraph mode
  ranks with `SearchRelevanceBooster`, not RRF. No migration. About 400 to 600 lines with specs.
- **6b. A FULLTEXT channel for entities** (PR H). The boolean-mode prefix match Step 5 describes
  (`MATCH(name, aliases) AGAINST('tok*' IN BOOLEAN MODE)`, tokens of 3 or more characters) on the existing
  index: a fifth RRF channel in summary mode, with its weight from 6a, and an extra candidate source in
  subgraph mode. Fused with `LIKE`, never replacing it (Step 5's findings: `graph_mem` is one token,
  CamelCase isn't split). No migration. About 600 to 900 lines with specs.
- **6c. A FULLTEXT channel for observations** (PR I). A FULLTEXT index on `memory_observations.content`, so
  a migration: `db/structure.sql` must keep its `vector(768)` lines (AGENTS.md's gotcha). It touches a graph
  table but no column a graph_mem-sql script carries, so the SQL exchange's current format version only
  moves its `max_schema`, with no v3 (Steve, 2026-12-01, D2; free since the R2 plan's answer 10 takes
  `max_schema` out of the byte-compared text). `docs/data_exchange.md`'s rule says so then: an index-only
  migration on a graph table doesn't add a format version. An observation-text channel joins the
  observation-vector channel, with its weight. About 600 to 900 lines with specs.
- **The gate, from Step 5:** each of H and I ships with a before/after on a fixed synthetic query set, and
  the PR posts the numbers. Result order changes, which Steve accepted in principle on 2026-12-01; the
  weights' defaults keep today's order until he changes them.
- **Not MCP-visible as parameters:** settings, not tool arguments. The result order of `search` changes
  only when FULLTEXT channels or non-default weights are on; G's defaults change nothing.

**As built (PR G, for 1.98.0; branch `claude/vector-g-rrf-weights`).** Line references rechecked on `main` at
`1380e0b8` (PRs C, E and D merged): `build_score_maps` is `hybrid_search_strategy.rb:132-182`, the four
contributions at `:146`, `:153`, `:166` and `:179`. No migration, gem or package; no MCP parameter, output field or
tool count change (12 / 9 / 22, `spec/fixtures/mcp/snapshots/` byte-identical).
- **Settings.** `search_weight_text`, `search_weight_entity_vector`, `search_weight_observation_vector` and
  `search_weight_temporal`: float fields from `AppSettings::SEARCH_WEIGHT_CHANNELS` (a fifth channel is one more
  name there plus its locale text), default 1.0, `numericality` 0 to 3 (so the Settings page shows "Accepted range:
  0-3"), in a new **Search** tab between Embeddings and Summaries (no search group existed; the Embeddings tab
  holds the embedding service and merge suggestions, and the weights are about ranking). Each has a label, a
  description and an info tooltip (PR D's component) saying what the channel is, that 0 makes it count for nothing and up to 3
  makes it count more, that it affects search ranking (and the entity lookup `summarize` does first, which calls
  `HybridSearchStrategy`) and not merge suggestions or subgraph mode, and that at 1.0 the ranking is as before.
- **Saving (Graphy, #224).** The four fields share a validator (`SettingsSchema::Validators.search_weight`): a plain
  decimal number or an error, since `to_f` turned blank, `abc`, `NaN`, `Infinity`, `0x2` and `0,5` into a valid 0;
  the other float fields keep their blank-or-0 meaning. The group's `check` (`check_search_weights`) refuses a save
  after which all four weights would be 0 (merged with the stored ones when only some are posted).
- **Reading.** `AppSettings.search_weights` reads the four in one uncached query, once per `search`, clamps each to
  0-3, and answers 1.0 for a value that is missing, unreadable or not a number (like PR D's budget).
- **Applying.** Each channel's contribution is multiplied by its weight in `build_score_maps`, the text channel's
  `(1.0 + normalized)` term included. A channel at 0 **still runs**: it keeps its candidates and its `matched_fields` label
  and adds nothing to their score, so those results rank by the other boosts (name match, relations, context) and after the results other channels found, instead of vanishing. When any weight is 0, ties in the final sort keep first-seen order (text, entity vector, observation vector, temporal), so `first(limit)` keeps the channel's top ranks; the default path sorts as before (Graphy, #224).
  **Steve's decision of 2026-12-03** (the first build skipped a weight-0 channel entirely, so a query that is only a
  date found nothing; he chose "counts nothing, not switched off"). With the temporal weight at 0 a purely
  time-based query still lists the in-window entities, and `summarize`'s temporal fallback still works; with the
  text weight at 0 a name-only match still appears. Subgraph mode is untouched.
- **Identity at 1.0.** `spec/strategies/hybrid_search_strategy_weights_spec.rb` fixes the four channels' results
  on a synthetic set (every channel contributes to the result) and compares the whole result (order, scores to the
  last digit, `matched_fields`) with numbers captured from the 1.97.0 code, with nothing stored and with all four
  stored as 1.0. Per channel, a raised weight gives the hand-computed score and the expected order change, and 0
  adds nothing to the channel's results' scores while its own candidates stay (ranked by the other boosts, after what other channels found), including a purely temporal query at temporal 0.

**As built (PR H, for 1.98.0; branch `claude/vector-h-fulltext-entities`).** Line references rechecked on `main` at
`63f6c616` (PR G merged). No migration, gem or package; no MCP parameter or tool count change (12 / 9 / 22,
`spec/fixtures/mcp/snapshots/` byte-identical); the one output change, only with the switch on, is the `"fulltext"` value
in `matched_fields` (approved by Steve). Off by default behind its own switch ("Decisions (Dec 3, 2026, PR H)").
- **Settings.** `search_fulltext_enabled` (boolean, default false) and `search_weight_fulltext` (`fulltext`, a fifth
  `AppSettings::SEARCH_WEIGHT_CHANNELS` entry: 0-3, PR G's validator, default **0.25**, the one channel whose default
  isn't 1.0, `AppSettings::SEARCH_WEIGHT_DEFAULTS`; the gate below is why), in the Search tab after the four weights, the
  switch just before its weight, each with an info tooltip: what it adds (words and word beginnings of names and aliases,
  any order, fused with the existing matching), what it can't do (CamelCase, `_`-joined names, 1-2 letter words), off by
  default and results unchanged while off; the weight's tip says why it is 0.25 and that it doesn't apply to subgraph
  mode. `AppSettings.search_settings` reads the switch and the five weights in **one** uncached statement (Graphy's
  review of #225: a separate read of the switch added one settings query to every search, even with the switch
  off), used by `HybridSearchStrategy`, `SubgraphSearchService` and the all-zero check; `search_fulltext_enabled?` and
  `search_weights` are its two halves. A failed read is the switch off and every default; a weight that is missing,
  unreadable or not a number is its own default. Per search, after the process's first (which builds
  `EmbeddingService`'s instance and reads its settings, as before): summary mode runs one settings query, as on
  1.97.0 (the weights'); subgraph mode runs one when name and aliases are both searched (to read the switch; 1.97.0
  read none there) and none otherwise. `spec/services/search_settings_queries_spec.rb` counts them.
- **The all-zero check** counts the FULLTEXT weight only while the switch is on after the save (as posted, or as stored
  when the save doesn't post it): with the switch off the four can't all be 0; with it on, the FULLTEXT weight alone may
  carry the ranking (its default, 0.25, counts as above 0). Turning the switch off when only the FULLTEXT weight is above
  0 is refused too.
- **The query** (`FulltextSearchStrategy`). `MATCH(memory_entities.name, memory_entities.aliases) AGAINST(? IN BOOLEAN MODE)`
  on the existing index, ids ordered by that relevance, then id. The boolean string is built from the search text: cut
  at 1,000 characters (invalid bytes become spaces), split on non-word characters (so `+ - < > ( ) ~ * " @` and every
  other operator go), tokens of 3-84 characters (InnoDB's token sizes) with a letter or digit, not one of InnoDB's default
  stopwords of 3+ letters, unique, at most 8, each `tok*` (or `+tok*`). It is a bound parameter (`Arel.sql(sql, bind)`)
  of one fixed SQL text; no token left, no query. `spec/strategies/fulltext_search_strategy_spec.rb` runs 17 hostile
  inputs (operators only, `@distance`, quotes and SQL, backslashes and NUL, a `MATCH` inside the text, 20,000 words, a
  100,000-character word, non-Latin scripts, full-width operators, emoji, invalid UTF-8, binary, nil) through both forms:
  none raises, each gives nil or only word tokens with their own `*` and `+`, and the SQL captured for every one is the
  same text once the quoted string is replaced. A failed query logs and answers nothing; a timeout goes through.
- **Summary mode** (`HybridSearchStrategy`, and so `summarize`'s lookup): a fifth RRF channel right after the text one,
  `1 / (60 + rank + 1)` times its weight, any word matching (`tok*`), `limit * 2` ids, the filter's scope, label
  `"fulltext"` in `matched_fields`; its ids join the temporal channel's candidates. It doesn't run without the text
  channel (`text: false`), for a purely temporal query, or when the filter leaves out name or aliases (the index covers
  both together, so it would match a field the caller turned off). Off, it isn't run and `search_weight_fulltext` is
  dropped from the weights, so a stored 0 can't switch `rank_scores` to its tie-break.
- **Subgraph mode** (`SubgraphSearchService`): the `LIKE` ids, then the FULLTEXT ids they don't hold, then the vector
  ones, ranked by `SearchRelevanceBooster` as before. **Every word required** (`+tok*`, up to 500), when both name and
  aliases are searched. Any-word matching was measured on the set below and dropped: subgraph recall@10 0.333 and MRR
  0.355 (below the switch off's 0.367 / 0.368), since the booster ranks the many one-word matches by type and relations
  and buries the answer; every word required gives 0.800 / 0.735.
- **Identity with the switch off.** `spec/services/search_fulltext_off_identity_spec.rb` (committed synthetic graph:
  InnoDB FULLTEXT sees only committed rows, so the channel would find these names) compares 21 calls' whole output with
  `spec/fixtures/search/fulltext_off_golden.json`, captured from the code before PR H (its own commit, which passes on
  `63f6c616`): `HybridSearchStrategy` (raw scores, matched fields; plain, windowed, text-only), `search` in summary mode
  (plain, filtered, windowed) and subgraph mode (with observations and relations, windowed, paged, names only) and
  `summarize`. Ids are named, the clock frozen. It passes with nothing stored and with the switch stored off at weight 0
  and 3, and differs with the switch on (so it would see a leak).
- **The gate** (`spec/fixtures/search/eval_query_set.yml`, `SearchEval` in `spec/support/search_eval.rb`;
  `SEARCH_EVAL_REPORT=1 bundle exec rspec spec/services/search_eval_spec.rb`). Synthetic: 20 curated entities and 480
  seeded fillers made from the same words, in one shuffled order; 30 queries (14 where FULLTEXT should help: word order,
  word prefixes, hyphen and punctuation, noise words; 9 where it can't: CamelCase, `_`-joined, 1-2 letter words, the
  middle of a word; 7 neutral). **Lexical channels only** (the specs have no embedding service), so subgraph mode off
  has only its whole-phrase `LIKE`; with real embeddings its vector channel would find some of the "helps" answers too.
  Latency: one `search` call through `GraphSearch`, 30 queries x 5 passes, development machine (MariaDB 11.8.9):

  | Mode | FULLTEXT | recall@10 | MRR | helps R@10 / MRR | can't help R@10 / MRR | neutral R@10 / MRR | median ms | p95 ms |
  |---|---|---|---|---|---|---|---|---|
  | summary | off | 0.933 | 0.917 | 0.857 / 0.857 | 1.000 / 0.944 | 1.000 / 1.000 | 3.5 | 9.5 |
  | summary | on (default 0.25) | 1.000 | 0.923-0.925 | 1.000 / 0.929 | 1.000 / 0.856-0.861 | 1.000 / 1.000 | 4.3 | 14.1 |
  | summary | on (weight 1.0) | 0.933 | 0.841 | 1.000 / 0.929 | 0.778 / 0.635 | 1.000 / 0.929 | 4.3 | 13.4 |
  | summary | on (weight 0.5) | 1.000 | 0.864 | 1.000 / 0.929 | 1.000 / 0.713 | 1.000 / 0.929 | 4.1 | 13.7 |
  | subgraph | off | 0.367 | 0.368 | 0.000 / 0.000 | 0.444 / 0.450 | 1.000 / 1.000 | 1.6 | 4.1 |
  | subgraph | on | 0.800 | 0.735 | 0.929 / 0.821 | 0.444 / 0.450 | 1.000 / 0.929 | 3.9 | 5.0 |

  **Reading.** Subgraph mode is where it helps: its `LIKE` needs the whole phrase in order, and FULLTEXT finds 13 of the
  14 "helps" answers (10 at rank 1, 3 at rank 2); it misses "how does the deploy pipeline work", since every word is
  required and `does`/`work` aren't stopwords. It costs one rank on "alert router": a filler holding both words (one in
  its alias) is a Workflow, a type the booster ranks above the answer's Service. In summary mode the existing token `LIKE` already finds the word-order and prefix answers at rank 1, so
  FULLTEXT adds only the hyphen and punctuation ones (`order-service`, `schema/migrator`, not found off, rank 2 on), and at
  weight 1.0 it pushes names it can't see below entities it can: `parser kit` 1 -> 21, `order cache` 1 -> 22,
  `backup runner` 1 -> 8, `alert router` 1 -> 2, so the set's MRR drops from 0.917 to 0.841. At 0.25, the default since
  Steve's answers (Decisions), those come back (1, 4 or 5, 1, 1): recall@10 0.933 -> 1.000 and MRR about 0.92, still
  above off (0.917). FULLTEXT relevance depends on the index's statistics (InnoDB weighs each word by how many indexed
  rows hold it), so the exact MRR moves by a few thousandths between databases: this development database gave 0.925
  (can't help 0.861, `order cache` 4th), and Graphy's fresh synthetic database 0.923 (0.856, 5th) on every run; the
  table shows both. Latency
  (the re-run for the 0.25 default; the earlier run read 3.4 -> 3.9 and 1.5 -> 3.3 ms): about +0.8 ms median in summary
  mode and +2.3 ms in subgraph mode (one more query and the switch read), p95 +4.6 / +0.9 ms; a development machine's
  single runs, so read them as "under a few ms", not to the tenth.
- **Deviations from 6b.** Subgraph mode requires every word (measured above); stopwords are dropped (a required one
  matches nothing); the channel runs only when both name and aliases are searched; its results are labelled
  `"fulltext"` in `matched_fields` (as each channel labels its own; visible only with the switch on; approved by Steve,
  see Decisions); the weight defaults to 0.25, not 1.0 (Decisions); the gate is a spec
  and its support module, not a rake task, so it never writes to an operator's database.

**As built (PR I, for 1.98.0; branch `claude/vector-i-fulltext-observations`).** Line references rechecked on `main` at
`d56c5c5b` (PR H merged). One migration (the index, D2), no gem or package; no MCP parameter or tool count change (12 / 9 /
22, `spec/fixtures/mcp/snapshots/` byte-identical); the one output change, only with its switch on, is the
`"observation_fulltext"` value in `matched_fields` (Steve's choice of label, "Decisions (Dec 3, 2026, PR I)"). Off by
default behind its own switch.
- **Migration** `20261204120000_add_fulltext_to_memory_observations`: `index_memory_observations_fulltext (content)`,
  nothing else. `db/structure.sql` gains that `FULLTEXT KEY` line and the `schema_migrations` row; its two `vector(768)`
  columns, the VECTOR KEYs and the pragma lines are unchanged (the test database's dump also rewrote two trigger
  endings, put back by hand). A table's first FULLTEXT index makes InnoDB rebuild it (to add `FTS_DOC_ID`), VECTOR KEY
  included. Timed on scratch copies of the table in the test database (synthetic facts, each with a random 768-d unit
  vector; MariaDB 11.8.9): **0.55 s at 5,000 facts and 29 s at 50,000**, nearly all of it the VECTOR KEY's rebuild (0.2 s
  and 1.5 s on copies without one); the real `db:migrate` on 5,000 facts took 0.51 s. A graph of a few thousand facts
  migrates in about a second. SQL exchange: v2's `max_schema` moves from `20261201120000` to `20261204120000`, no v3
  (D2); `docs/data_exchange.md` already had the rule and now names the version.
- **Settings.** `search_fulltext_observations_enabled` (boolean, default false) and `search_weight_observation_fulltext`
  (`observation_fulltext`, a sixth `SEARCH_WEIGHT_CHANNELS` entry: 0-3, PR G's validator, default **0.05**, chosen
  from the gate below; Steve, 2026-12-04), in the Search tab after the names' pair, the switch just before its
  weight, each with an info tooltip (what it adds, what it can't do, its own switch, off changes nothing; the weight's
  why and that it doesn't apply to subgraph mode). `AppSettings::SEARCH_SWITCHES` maps each switch to its channel; the
  Search tab's order and the all-zero check (each FULLTEXT weight counts only while its own switch is on) come from it.
  `AppSettings.search_settings` reads both switches and the six weights in **one** statement and now returns a
  `SearchSettings` value (`fulltext`, `observation_fulltext`, `weights`, and `weights_in_force`, which drops the weight
  of each switch that is off); `search_fulltext_enabled?`, `search_fulltext_observations_enabled?` and `search_weights`
  read it. Queries per search: summary mode one, as on 1.97.0; subgraph mode one when name and aliases are both searched
  or facts are, none otherwise (`spec/services/search_settings_queries_spec.rb`).
- **The query** (`ObservationFulltextSearchStrategy`): `MATCH(memory_observations.content) AGAINST(? IN BOOLEAN MODE)`,
  active facts only, the perspective and the entity scope the observation-vector channel takes,
  `GROUP BY memory_entity_id ORDER BY MAX(relevance) DESC, memory_entity_id`, entity ids only (each entity ranked by its
  best fact). The boolean string comes from `FulltextQuery`, PR H's sanitizer moved out of `FulltextSearchStrategy`
  unchanged and shared by both channels; the spec runs H's 17 hostile inputs (now `spec/support/fulltext_hostile_inputs.rb`)
  and finds one SQL text. A failed query logs and answers nothing; a timeout goes through.
- **Summary mode** (`HybridSearchStrategy`, and so `summarize`'s lookup): a sixth RRF channel right after the
  observation-vector one, `1 / (60 + rank + 1)` times its weight, any word matching, `limit * 2` ids, label
  `"observation_fulltext"`; its ids join the hydration batch and the temporal channel's candidates, and are cut to the
  scope's ids like the observation-vector channel's. It runs with the text channel (so in the Search page's Text mode
  too, being lexical), not with `text: false`, for a purely temporal query, or when the filter leaves out facts
  (`search_in_observations: false`). Off, it isn't run and its weight is dropped (`weights_in_force`).
- **Subgraph mode** (`SubgraphSearchService#fulltext_merged_ids`): when facts are searched and the switch is on, the
  entities with **one active fact holding every word** (`+tok*`, up to 500, same perspective and filter) join the
  candidates after the `LIKE` ids, as PR H's names do; the booster ranks them as before.
- **Identity with the switch off.** PR H's golden gains 15 calls aimed at facts (four entities with five active facts
  and one obsolete fact; hybrid plain, windowed and text-only, summary mode with facts only, subgraph mode with facts,
  windowed and facts only, `summarize`), captured from `d56c5c5b` in their own commit. **Finding:** on this database
  three of H's own subgraph entries failed on unchanged code, because the facts within an entity (and its relations)
  come from a preload with no `ORDER BY`, so their order follows the plan MariaDB picks; the golden now compares those
  two lists by id, everything else byte for byte. It passes with nothing stored and with the switch stored off at
  weight 0 and 3 (all 36 entries); with it on the calls aimed at facts differ and the obsolete fact counts for nothing.
- **The gate** (`SEARCH_EVAL_REPORT=1 bundle exec rspec spec/services/search_eval_spec.rb`). The synthetic set gains
  facts (curated ones on ten entities, a generated one on each filler, naming other entities' words) and 15 queries
  whose answer only a fact holds: 11 where FULLTEXT should help (word order, word prefixes, words apart, noise words;
  `quart arch` also matches "Search" names by `LIKE`) and 4 where it can't (CamelCase, `_`-joined, 1-2 letter words, the
  middle of a word). A spec checks that no other lexical channel finds those answers. **Lexical channels only**, as for
  PR H. Synthetic: 500 entities, 500 facts, 45 queries; one `search` call through `GraphSearch`, 45 queries x 5 passes,
  development machine (MariaDB 11.8.9), the test tables freshly rebuilt:

  | Mode | Names | Facts | recall@10 | MRR | helps (14) | can't help (9) | neutral (7) | fact helps (11) | fact can't (4) | median ms | p95 ms |
  |---|---|---|---|---|---|---|---|---|---|---|---|
  | summary | off | off | 0.644 | 0.633 | 0.857 / 0.857 | 1.000 / 0.944 | 1.000 / 1.000 | 0.091 / 0.091 | 0 / 0 | 3.5 | 8.8 |
  | summary | on 0.25 | off | 0.689 | 0.638 | 1.000 / 0.929 | 1.000 / 0.856 | 1.000 / 1.000 | 0.091 / 0.091 | 0 / 0 | 4.3 | 11.6 |
  | summary | on 1.0 | off | 0.644 | 0.583 | 1.000 / 0.929 | 0.778 / 0.635 | 1.000 / 0.929 | 0.091 / 0.091 | 0 / 0 | 4.2 | 11.0 |
  | summary | on 0.5 | off | 0.689 | 0.598 | 1.000 / 0.929 | 1.000 / 0.713 | 1.000 / 0.929 | 0.091 / 0.091 | 0 / 0 | 4.3 | 13.3 |
  | summary | off | on 0.05 | 0.867 | 0.742 | 0.929 / 0.866 | 1.000 / 0.944 | 1.000 / 1.000 | 0.909 / 0.526 | 0 / 0 | 6.5 | 12.6 |
  | summary | off | on 0.1 | 0.867 | 0.742 | 0.929 / 0.866 | 1.000 / 0.944 | 1.000 / 1.000 | 0.909 / 0.526 | 0 / 0 | 6.3 | 11.0 |
  | summary | off | on 0.25 | 0.867 | 0.742 | 0.929 / 0.866 | 1.000 / 0.944 | 1.000 / 1.000 | 0.909 / 0.526 | 0 / 0 | 5.9 | 10.7 |
  | summary | off | on 1.0 | 0.800 | 0.526 | 0.857 / 0.485 | 0.778 / 0.646 | 1.000 / 0.753 | 0.909 / 0.526 | 0 / 0 | 6.3 | 11.1 |
  | summary | on 0.25 | on 0.05 | 0.889 | 0.748 | 1.000 / 0.940 | 1.000 / 0.856 | 1.000 / 1.000 | 0.909 / 0.526 | 0 / 0 | 6.4 | 12.2 |
  | summary | on 0.25 | on 0.1 | 0.867 | 0.746 | 0.929 / 0.935 | 1.000 / 0.856 | 1.000 / 1.000 | 0.909 / 0.526 | 0 / 0 | 5.8 | 12.8 |
  | summary | on 0.25 | on 0.25 | 0.867 | 0.719 | 0.929 / 0.933 | 1.000 / 0.726 | 1.000 / 1.000 | 0.909 / 0.526 | 0 / 0 | 6.7 | 13.0 |
  | summary | on 0.25 | on 1.0 | 0.800 | 0.533 | 0.929 / 0.517 | 0.667 / 0.633 | 1.000 / 0.753 | 0.909 / 0.526 | 0 / 0 | 6.6 | 13.0 |
  | subgraph | off | off | 0.289 | 0.290 | 0 / 0 | 0.444 / 0.448 | 1.000 / 1.000 | 0.091 / 0.091 | 0.250 / 0.250 | 3.1 | 7.0 |
  | subgraph | on | off | 0.578 | 0.534 | 0.929 / 0.821 | 0.444 / 0.448 | 1.000 / 0.929 | 0.091 / 0.091 | 0.250 / 0.250 | 5.4 | 7.8 |
  | subgraph | off | on | 0.467 | 0.445 | 0 / 0 | 0.444 / 0.448 | 1.000 / 1.000 | 0.818 / 0.727 | 0.250 / 0.250 | 4.9 | 8.2 |
  | subgraph | on | on | 0.756 | 0.690 | 0.929 / 0.821 | 0.444 / 0.448 | 1.000 / 0.929 | 0.818 / 0.727 | 0.250 / 0.250 | 5.7 | 8.3 |

  (Each kind: recall@10 / MRR.) PR H's rows reproduce its table on its 30 queries (0.917 off, 0.923-0.925 at 0.25), except
  subgraph mode's "can't help" MRR, 0.448 here against 0.450: the filler facts mention "invoice", so `voice`'s `LIKE` on
  facts finds more entities (28th instead of 21st).

  **Reading.** Facts are where it helps: in ranked search the fact queries go from 1 of 11 in the top 10 (`exporter
  tax archive`, by its name word) to 10 of 11, the ten fact-only answers at ranks 1, 1, 2, 2, 2, 3, 3, 3, 4 and 32; in
  subgraph mode from 1 to 9 of 11, 7 at rank 1. Ranked search puts them a little lower than subgraph mode because the post-fusion boosts
  (type priority, relations) reorder the many entities a fact word finds, and below whatever the text channel's `LIKE`
  finds in names: `quart arch` is 32nd since `arch` is inside "Search", which several names hold. Subgraph mode misses
  the two queries whose words no single fact holds all of (`which keys sign tenant cookies`: `which` isn't one of
  InnoDB's stopwords, so it is required too; `exporter tax archive`: `exporter` is in the name). The four "can't help" queries stay unfound, except `duplicates`,
  which subgraph mode's `LIKE` finds inside "Deduplicates" with the switch off too. On the 30 name queries the facts'
  channel costs nothing at its default (MRR 0.917 -> 0.921 alone, 0.924 -> 0.929 with the names' FULLTEXT; recall@10
  0.933 -> 0.967 alone, `order-service` found 8th through a fact, 1.000 with both). **Why 0.05:** with the names'
  channel on (where `schema/migrator` is 2nd without facts), a finer sweep put it 4th at 0.025, 6th at 0.05, 8th at
  0.075, 12th at 0.1, 16th at 0.15 and 18th at 0.25, with the "can't help" MRR at 0.861, 0.856, 0.856, 0.856, 0.800 and
  0.726; the set's MRR peaked at 0.05 (0.759 in that run, 0.748 in the table's) and 0.05 keeps every name query in the
  top 10. With the names' channel off, every weight from 0.025 to 0.25 ranked the same; the fact answers ranked the
  same at any weight above 0 (at 0 they ranked higher, 0.78 MRR, because a 0-scored channel's hits keep its own order
  instead of being reordered by the boosts; 0 isn't a sensible default, since those hits would then rank after every
  other channel's). **What the set can't show:** with the embedding service up each vector channel lists up to twice
  the limit, and an entity only the facts' FULLTEXT finds scores `weight / 61` at best before the boosts, below the last
  of those (`1 / 80` at limit 10) at any weight under about 0.75. At 0.05 the channel mostly reorders what the other
  channels found (a fact match is worth about three ranks near the top); it stands alone in Text mode and while
  embeddings are down. Measuring that needs real embeddings, so on a copy of a real graph.

  **Variance.** FULLTEXT relevance depends on the index's statistics, and InnoDB keeps a deleted row in them until the
  table is rebuilt (`OPTIMIZE TABLE`, `ALTER TABLE ... FORCE`): the same run after 50,000 synthetic facts had been
  inserted and deleted gave the fact queries an MRR of 0.412 instead of 0.526 (and +8 ms median), back to 0.526 after a
  rebuild; across runs on the same rebuilt tables the fact MRR read 0.526-0.571. Obsolete facts stay indexed for good
  (only active ones are matched), so they count in the statistics too.

  **Latency.** On the 500-fact set: about +2-3 ms median in summary mode and +2 ms in subgraph mode (single runs on a
  development machine). At larger sizes (synthetic facts, each 12-25 words drawn from 65, so a query word is held by a
  quarter of the facts: the worst case for an any-word match): at 5,000 facts the any-word query took 4.8 ms median,
  summary mode 2.8 -> 10.4 ms, subgraph mode 8.9 -> 23.6 ms (more candidates to rank). At 50,000 facts summary mode took
  **2.1 s** with the switch on (10.6 ms off), and the any-word query alone 1.5-2.7 s; the every-word query of subgraph
  mode stayed at 13 ms median (subgraph mode itself took 4.1 s off and 4.4 s on: its whole-phrase `LIKE` on facts scans
  the table). The cause is the buffer pool: the any-word query reads the row of every fact that matches, scattered over
  the table, and a fact row with its embedding takes 3-5 KB. At 50,000 facts the table was about 200 MB against the
  default 128 MB `innodb_buffer_pool_size`, and one query read some 13,000 pages from disk; the same 50,000 rows without
  the embedding column (14 MB) took 43 ms, and 20,000 embedded facts (11,000 matching) 21 ms. A graph of a few thousand
  facts is far from that; `docs/app_settings_reference.md` says to check the pool before turning the switch on for a
  large graph.
- **Deviations from 6c.** Its own switch and a default weight of 0.05, not 1.0 (Steve's kickoff asked for the switch;
  the weight is from the gate, and he approved it on 2026-12-04); the label `"observation_fulltext"` (his choice); the channel follows
  the text channel, not the semantic one, since it is lexical; subgraph mode requires every word in one fact, as H's
  names; subgraph mode now reads the settings statement whenever facts are searched (PR H's read only when name and
  aliases both were); `search_settings` returns a value object instead of `[switch, weights]`; the golden compares an
  entity's facts and relations by id, not in order (the finding above).

## Releases (Decision 5)

The train as it reads on `main` (`docs/plans/dream-state-semantics-plan.md`, "Order and size";
`docs/plans/done/sql-exchange-plan.md` (Delivery); `docs/plans/done/mcp-sdk-1.11.0-plan.md:1-4`), with this plan's
releases placed:

| Version | What |
|---|---|
| 1.93.0 | Dream State R1a (#188, shipped) |
| 1.93.1 | `part_of` membership, PR 1 (`docs/plans/done/part-of-membership-plan.md`, shipped) |
| 1.93.2 | `part_of` membership, PR 2 (scans, rake tasks, dream state, integrity sweep; `docs/plans/done/part-of-membership-plan.md`, shipped) |
| 1.93.3 | Embeddings outside the membership lock (a follow-up of the `part_of` membership PRs, shipped) |
| 1.93.4 | mcp 1.11.0 bump |
| **1.93.5** | **This plan: step 0 (zero-vector bug fix) + step 1 (benchmark and specs)**, PRs A and B (shipped) |
| 1.94.0 | SQL exchange (five PRs incl. the JSON retirement, `docs/plans/done/sql-exchange-plan.md`, shipped) |
| 1.95.0 | First-run setup (#206, #207, `docs/plans/done/first-run-setup-plan.md`, shipped) |
| 1.96.0 | Dream State R1b and R1c (R1b-1 #204 and R1b-2, shipped) |
| 1.97.0 | Dream State R2 (shipped) |
| **1.98.0** | **This plan: steps 2-4** (`vector_search_mode`, `suggest_merges_mode`, `suggest_merges` time budget setting, no vector on default loads), PRs C, E, D, **and step 6** (per-channel RRF weights, FULLTEXT channels), PRs G, H, I (shipped; the ANN path deferred) |
| 1.99.0 | Dream State R3 (`docs/plans/relation-discovery-plan.md`: R3-0 to R3-3, with the housekeeping PR, the `tree_walk` fix and two independent PRs) |
| unnumbered | Dream State R4 (after 1.99.0) |

- **1.93.5 right after the mcp 1.93.4 bump.** It's a bug fix with no migration and no new surface.
- **Step 1 ships with step 0 in 1.93.5.** It's specs plus an opt-in rake task, with no runtime change.
  The plan already orders B right after A, and shipping it early also gives the write-cost numbers
  that Decision 1 waits for well before 1.97.0. If PR B isn't ready when A is, A ships alone as
  1.93.5 and B becomes the first PR of the 1.97.0 train (no version of its own).
- **Steps 2-4 as one minor, 1.98.0, after R2 and before R3.** R3's "embedding-near entities of
  different types" rule can then use step 3's helper.
- Step 5 is deferred and has no version; Step 6 takes up its channel in 1.98.0 (Steve, 2026-12-01).

## PR breakdown

| PR | Scope | Size | Depends on | Approval needed |
|---|---|---|---|---|
| A | Step 0: specs, then guard fixes (summarizer, ranker, the other guards). **1.93.5** | S, ~250-450 lines | none | decided: bug fix (Decision 2) |
| B | Step 1: bench rake task (search latency, recall, write cost), EXPLAIN-shape, recall and filter-hazard specs. **1.93.5** (release in this PR) | S/M, ~500-800 lines | A | none (specs and opt-in tooling) |
| C | Step 2: inner-ANN search channels, exact fallback, `vector_search_mode` setting (default `exact`, **search only**) with its info tooltip, plus the Settings info-tooltip component (`_field`, CSS, Stimulus controller), recall tuning to the bar, operator docs. **1.98.0** **As built (Dec 2): ANN deferred; C ships the exact search's binary literal, `graph_mem:vector_recall` and the bench's ANN tooling; the tooltip component moves to D.** | M, ~800-1,200 lines | B | decided (Decisions 3, 4, N2, N3) |
| D | Step 3: `VectorQuery` helper (`exact:` from each caller's own setting), `suggest_merges` batching, `suggest_merges_time_budget_seconds` (default 30) and text line, separate `suggest_merges_mode` (default `exact`) with ANN in `ann` mode and its recall gate, both fields with info tooltips, subquery → literal in the scoped checks. **1.98.0** **Since Dec 2: also the Settings info-tooltip component (cherry-pick `e1b8cda0`); its `ann` path to be reconfirmed at kickoff.** **As built (Dec 3): the `ann` path stays, gated by the operator's `graph_mem:vector_recall MERGE=1` instead of a CI bar (Decisions, Dec 3); the budget line goes in `next_move`; the REST copy pairs same-type and gains the budget keys (Steve's answers, Dec 3).** | M, ~900-1,400 lines | B, C (inner-ANN shape, tooltip component) | decided (Decisions 6, N1, N2, N3) |
| E | Step 4: stop loading vectors by default; explicit readers. **1.98.0** **As built (Dec 2): `ignored_columns` through `EmbeddingColumn`, with a loud `read_attribute` guard and `stored_vector`; the bench's Row loading section.** | S/M, ~300-600 lines | A | none (performance only) |
| F | Step 5: **deferred** (Decision 7), not scheduled; taken up by G-I | — | — | — |
| G | Step 6a: per-channel RRF weights as Settings, with tooltips; defaults keep today's order. **1.98.0** **As built (Dec 3): a new Search tab; a weight of 0 makes its channel count for nothing (it still runs and keeps its candidates; Steve, Dec 3), see "As built (PR G)".** | S/M, ~400-600 lines | D (tooltip component, since Dec 2) | decided (Decisions Dec 1) |
| H | Step 6b: FULLTEXT entity channel (existing index), fused with `LIKE`, before/after numbers. **1.98.0** **As built (Dec 3): off by default behind `search_fulltext_enabled` (Decisions, Dec 3, PR H), with `search_weight_fulltext` (default 0.25, Steve); subgraph mode requires every word; see "As built (PR H)".** | M, ~600-900 lines | G | decided (Decisions Dec 1) |
| I | Step 6c: FULLTEXT index on observations (migration), observation-text channel, before/after numbers. **1.98.0** (release in this PR) **As built (Dec 4): off by default behind its own switch, `search_fulltext_observations_enabled` (Decisions, Dec 3, PR I), with `search_weight_observation_fulltext` (default 0.05, from the gate; Steve, 2026-12-04); label `"observation_fulltext"`; subgraph mode requires every word in one fact; see "As built (PR I)".** | M, ~600-900 lines | G, H | decided (Decisions Dec 1) |
| Release | Version, CHANGELOG, `sync_skill_version` (in the last PR of each release) | S | — | — |

Each PR stays under the ~3,000-line stop. Order: **A → B** (1.93.5, after mcp 1.93.4), then after R2
**C → E → D → G → H → I** (1.98.0; E can come before C, D reuses C's inner-ANN query shape and the Settings
tooltip component, G reuses the component too, and I carries the release). F is deferred, and G-I take up
its channel. **No new gems. No migrations** in A-H; I adds the observations' FULLTEXT index. Removing the index machinery
(Decision 1, if the benchmark says so) would be a separate PR with a migration and needs Steve's
approval.

## Test burden

- CI: keep the single rspec job on **`cimg/mariadb:11.8.10`** (11.8.6 until 2026-12-02; see "Decisions (Dec 2, 2026)"). No new matrix. EXPLAIN-shape specs are
  gated on `>= 11.8` and get rechecked whenever the image is bumped.
- Fixtures: synthetic only (`SynthEntity…` names, seeded random clustered vectors, 5% zero
  placeholders). The index and triggers are installed in the spec setup the way
  `embeddings:add_indexes` does it, and dropped afterwards so other specs see the usual schema.
- Recall thresholds: ANN against exact recall@10 ≥ 0.8 average, with no probe below 0.5, on the
  ~2,000-row CI fixture (Decision 4, a starting bar that step 2 must clear). The same bar applies to
  `suggest_merges` in `ann` mode (candidate pairs per probe entity against exact, Decision N2), replaced by
  "Decisions (Dec 3, 2026)": CI pins that path's correctness, and the operator checks its recall with
  `graph_mem:vector_recall MERGE=1`. In `exact` mode `suggest_merges` keeps today's results (PR D:
  `spec/db/suggest_merges_ann_spec.rb`).
- Performance: the bench rake task is opt-in and never runs in CI (CircleCI medium is too noisy).
  Each of B, C, D and E pastes its numbers into the PR body at 10k, 50k and 200k synthetic rows. B
  includes write cost with and without the index.
- Expected suite growth: about 15-25 spec examples, mostly in services and strategies, plus a
  few seconds of index setup.

## Decisions (Nov 20, 2026)

Steve's answers to the plan's open questions:

1. **HNSW indexes: keep them.** Decide again after step 1's benchmark has measured their write cost.
   Dropping them would be an operator action (`embeddings:drop_indexes`), and fully removing the
   machinery would be a separate PR with a migration that needs approval.
2. **Step 0 ships as a bug fix**, although it changes observation order for unembedded rows in
   `summarize`, `rank_observations`, `get_entities` and `traverse_graph`.
3. **Index search is not the default.** Step 2 ships an app setting `vector_search_mode`
   (`exact | ann`, not an MCP param) that defaults to `exact`. Flip it only if the graph grows.
4. **Recall bar accepted as a starting bar**: ≥ 0.8 average recall@10, no probe below 0.5. Step 2's
   tuning must actually clear it.
5. **Releases:** step 0 as **1.93.5**, right after the mcp 1.93.4 bump, with step 1 alongside it (renumbered twice on 2026-11-24, see the note at the top).
   Steps 2-4 as **1.98.0**, after R2 and before R3.
6. **`suggest_merges` may stop on a time budget** and say so with a line in its existing text
   output. No new field.
7. **Step 5 (FULLTEXT) is skipped for now** and stays in the plan as deferred.

## Decisions (Nov 24, 2026)

Steve's answers to the two questions raised for the 1.98.0 kickoff (both now resolved):

- **N1. The `suggest_merges` time budget is an app setting**, `suggest_merges_time_budget_seconds`,
  **default 30 s**, a positive integer (proposed cap 600). rails-settings-cached, no migration. It
  applies to the MCP tool and `GET /api/v1/maintenance/suggest_merges` alike, and is documented in
  `docs/app_settings_reference.md` (step 3).
- **N2. Two separate switches.** `vector_search_mode` (`exact | ann`, default `exact`) governs the
  search channels only (step 2). A new `suggest_merges_mode` (`exact | ann`, default `exact`) governs
  only `suggest_merges`' per-entity inner query (step 3). The scoped checks
  (`EntityMergeEvidence`, `ContradictionDetector`, `FactSupersede::Candidates`, `SummarizerService`
  partners) stay exact whatever either switch says. `VectorQuery` takes `exact:` from each caller's
  own setting. The Decision 4 recall bar applies to both `ann` paths.
- **N3. Each of the three settings gets an info tooltip** on the Settings page that says plainly what
  it controls and which feature it affects, so the two modes can't be confused. The wording and the
  component are in "Settings page fields and tooltips".

No MCP params or outputs change: all three are app settings.

## Decisions (Dec 1, 2026)

Steve's decision on a proposal from Graphy's first review of the Dream State R2 plan (#211, round 1):

- **D1. Search ranking belongs to this plan, as Step 6 in 1.98.0** (PRs G, H, I): per-channel RRF weights as
  Settings, a FULLTEXT channel for entity and subgraph search on the existing index, and a FULLTEXT index on
  observations (a migration). It revises Decision 7 for that channel; Step 5's other findings stand. Each PR
  ships the before/after its part needs (Step 6, "The gate").
- **D2. An index-only migration needs no new graph_mem-sql version** (Steve, 2026-12-01). 6c's FULLTEXT index
  on `memory_observations` changes no column a script carries, so v2 moves its `max_schema` instead of a v3.
  A v2 export made on 1.97 still imports on 1.98.

## Decisions (Dec 2, 2026)

- **One MariaDB patch everywhere: 11.8.10, pinned** (Steve, 2026-12-02). CI ran `cimg/mariadb:11.8.6`, production
  the floating `mariadb:11.8` tag (11.8.6 when last pulled, the newest 11.8.x on a re-pull) and the development
  machine 11.8.9. The minors differ in observable ways: PR C's bench read a VECTOR KEY's M from `SHOW CREATE TABLE`,
  which 11.8.6 and 11.8.9 print differently. CI and `docker-compose.yml` now pin 11.8.10; production moves when its
  `db` container is pulled and restarted, and a development machine when its package reaches 11.8.10.
- **Decision 1 is settled: the HNSW indexes (VECTOR KEYs) stay** (Steve, 2026-12-02, after PR B's write-cost
  numbers). PR B measured a single-row write 2.5-5 times slower with them at 50k rows, still a few ms, and
  step 2's `ann` path needs them. Nothing else changes.
- **Step 2's ANN path is deferred; PR C ships the exact search's speed-up** (Steve, 2026-12-02). A
  read-only reading of a live graph's real embeddings (506 entities and 3,807 facts, all embedded, at the
  default M=6 and `mhnsw_ef_search` 20; 50 real vectors per table as probes; the raw inner ANN against
  exact; recall@10 at K 100-160): the **entity channel** averaged 0.986-0.994, lowest probe 0.9, which
  clears Decision 4's bar; the **observation channel** (entities ranked by their closest fact) averaged
  0.90-0.91 with its lowest probe at 0.2-0.5 and 0-2 probes below 0.5, which doesn't. At this size the
  exact search with the binary literal is already fast (about 16-20 ms per channel at 10k synthetic
  rows), so there is nothing to win yet for that risk. So: no `vector_search_mode` setting, the VECTOR
  KEYs keep the default M, and the recall bar stays a skipped example; `graph_mem:vector_recall` lets an
  operator repeat the reading when the graph has grown, and `GraphMem::VectorAnn` keeps the shape for
  the bench. PR D's `suggest_merges_mode` `ann` path is to be reconfirmed at D's kickoff for the same
  reason, and the Settings info-tooltip component moves to D with its first user.

## Decisions (Dec 3, 2026)

Steve's decision at PR D's kickoff (2026-12-03), on the reconfirmation "Decisions (Dec 2, 2026)" asked for:

- **`suggest_merges_mode` stays an opt-in setting**, as planned (`exact | ann`, default `exact`, merge
  suggestions only), **but its `ann` path is not gated by the synthetic CI recall bar.** PR C found that at
  MariaDB's default M=6 the synthetic clustered fixture can't clear Decision 4's bar, while the entity
  channel on a live graph's real vectors did. Instead:
  - `bin/rails graph_mem:vector_recall` (PR C's read-only, counts-only check) gains a **merge-shape mode**
    (`MERGE=1`): per probe entity it compares the `ann` path's candidate pairs (the inner ANN query, then the
    same-type, `id > ?`, `embedded_at` and threshold filters outside) with the `exact` ones, and reports the
    same counts (average, lowest, probes below 0.5, perfect probes);
  - the operator docs (`docs/operator/embeddings.md`, `docs/app_settings_reference.md`, and the setting's
    tooltip and description) tell the operator to run it and compare it with Decision 4's bar (average ≥ 0.8,
    no probe below 0.5) before switching to `ann`;
  - CI pins the `ann` path's **correctness** (same-type candidates within the threshold, the filters, the
    batching, the budget), not its recall on the synthetic fixture;
  - the merge-shape mode gets an oracle-based spec like `vector_recall_spec`'s "what it measures" block: a
    brute-force check of the exact side, and the filters pinned.

  This replaces step 3's "Recall gate for the merge `ann` path" and the "Test burden" line that applies the
  bar to `suggest_merges` in CI.
- **The budget stop's `next_move` also says "Pass entity_type to scan one type at a time."** when the call passed
  no `entity_type` (Steve, 2026-12-03, on Graphy's #222 review): the scan has no cursor, so a repeated call
  re-checks the same lowest ids, and scanning one type at a time is how an agent makes progress on a big graph.

Steve's answers to the questions PR D's first report raised (2026-12-03):

1. **The budget line stays in `next_move`**, as built: the MCP tool's text output is the JSON of its result,
   and `next_move` is its one free-text field. No new MCP field.
2. **The REST copy pairs same-type, like the MCP tool.** `GET /api/v1/maintenance/suggest_merges` paired an
   entity with its nearest entities of any type (the MCP tool gained the type filter in July 2026; the REST
   copy never did). It now pairs only entities of the same type: a REST behaviour change, in the CHANGELOG,
   Swagger and the REST reference.
3. **The REST copy says when the budget stopped the scan:** its JSON then gains `"stopped_by_budget": true`,
   `"entities_checked": N` and `"entities_total": M`; the keys are absent when the scan finished.

## Decisions (Dec 3, 2026, PR H)

Steve's decision at PR H's kickoff (2026-12-03):

- **The FULLTEXT entity channel ships off by default, behind its own switch**: a boolean setting in Settings › Search,
  `search_fulltext_enabled`, default **false**, with an info tooltip, plus `search_weight_fulltext` (0-3, PR G's
  validator; default 1.0 at kickoff, **0.25** since his answers below), which applies only while the switch is on.
- **With the switch off, search (summary and subgraph modes) and `summarize`'s entity lookup are byte-identical to
  1.97.0**: the same ids, order, scores and `matched_fields`, proved by a golden captured from the code before PR H, for
  both modes.
- **With the switch on**, the FULLTEXT matches fuse into the ranking (summary mode) and join the subgraph candidates.

Steve's answers on the first build (2026-12-03):

- **`search_weight_fulltext` defaults to 0.25**, not 1.0; the range stays 0-3, with PR G's validator. On the gate's
  synthetic set, 1.0 lowered summary-mode MRR from 0.917 to 0.841, because FULLTEXT can't see CamelCase or `_`-joined
  names and its matches on other names push those down; 0.25 kept it at about 0.92, still above off (0.917), and
  recall@10 rose from 0.933 to 1.000 (the exact MRR moves by a few thousandths between databases, see As built).
  The tooltip and `docs/app_settings_reference.md` say so, and that the weight doesn't apply to subgraph mode.
- **The `"fulltext"` label in `matched_fields` stays**: approved as PR H's one MCP-visible change, and it appears only
  with the switch on. `matched_fields` reaches MCP clients: the `search` tool's output and its results view
  (`lib/graph_mem/mcp_apps/view/search_view.js`, which lists the values after "matched"). The CHANGELOG says so;
  `docs/mcp_tools.md` describes no `matched_fields` values, so it has nothing to add.
- **PR I's fact (observation) FULLTEXT channel gets its own switch**, not this one.
- **PR G's text-channel wording is corrected**: the text channel (`EntitySearchStrategy::FIELDS`) matches entity names,
  types and aliases, not descriptions (the `search_weight_text` description and tooltip, and the settings reference).
  The entity-vector wording stays: the entity embedding is built from type, name, aliases and description.

## Decisions (Dec 3, 2026, PR I)

Steve's decisions at PR I's kickoff (2026-12-03):

- **The facts' FULLTEXT channel gets its own switch**, `search_fulltext_observations_enabled`, default **false**, with an
  info tooltip, plus `search_weight_observation_fulltext` (0-3, PR G's validator), which applies only while the switch is
  on. Both are read in the one `AppSettings.search_settings` statement, and the all-zero check counts the weight only
  while its switch is on. The weight's default is to be chosen from the gate and confirmed by Steve in the PR's review
  (PR I proposes 0.05; see "As built (PR I)").
- **With the switch off, search (summary and subgraph modes), `summarize` and everything else are byte-identical to
  before**, proved by extending PR H's golden with calls aimed at facts, captured from the code before PR I.
- **The channel's results are labelled `"observation_fulltext"` in `matched_fields`** (Steve's choice of label,
  2026-12-03; he confirmed it on the PR on 2026-12-04): a new value MCP clients see, only while the switch is on.

## Deferred

What this plan measured and left for later (1.98.0):

- **The index (ANN) search path** (step 2, PR C; "Decisions (Dec 2, 2026)"). No `vector_search_mode` setting: search
  stays an exact scan with the binary literal. On a live graph's real vectors the entity channel cleared Decision 4's
  recall bar and the observation channel didn't (average 0.90-0.91, lowest probe 0.2-0.5). **The recall bar** stays
  Decision 4's: recall@10 against exact at least 0.8 on average and no probe below 0.5, for each channel, on the
  database's own vectors. `bin/rails graph_mem:vector_recall` repeats the reading when the graph has grown;
  `GraphMem::VectorAnn` keeps the query shape for the bench, and `spec/db/vector_index_recall_spec.rb`'s bar is a
  skipped example.
- **Its CI recall gate on synthetic vectors**: the clustered fixture can't clear the bar at MariaDB's default M=6, so
  `suggest_merges_mode`'s `ann` path is checked by the operator (`graph_mem:vector_recall MERGE=1`), not in CI
  ("Decisions (Dec 3, 2026)").
- **The FULLTEXT weights' defaults with embeddings running.** The gate's set is lexical only; how the facts' weight
  (0.05) and the names' (0.25) do next to the vector channels wants a measurement on a copy of a real graph ("As built
  (PR I)").
- **FULLTEXT matching of facts on a large graph**: an any-word match reads every matching fact's row, which costs
  seconds once the table outgrows the InnoDB buffer pool ("As built (PR I)", Latency).
