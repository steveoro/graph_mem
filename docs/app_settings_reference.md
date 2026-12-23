# App Settings Reference

GraphMem stores operator-tunable runtime settings in the primary MariaDB `settings` table via [`rails-settings-cached`](https://github.com/huacnlee/rails-settings-cached) and the `AppSettings` model.

## Operator UI

- **URL:** `/system/settings` (one tab per group); the backup group is on `/system/backups` and the access group on `/system/access`. The groups, labels, types, ranges and validators all come from `SettingsSchema` (`app/services/settings_schema.rb`), and a save writes only the posted group's keys: an invalid value answers `422` with the field marked and nothing saved. `project_scan_roots` is the one legacy key in no group (`SettingsSchema::LEGACY_KEYS`).
- **Auth:** session login at `/operator/login` (`OPERATOR_USERNAME` / `OPERATOR_PASSWORD`, or `credentials.operator.username` / `credentials.operator.password`). The same form signs in the optional read-only guest (see `enable_guest_access` below); guests can't open the settings.
- **Tabs:** Feature Flags, Embeddings, Search, Summaries, Imports, Project Scans, Telemetry & retention, Review policies. **Backups** and **Access** have their own pages.

## Feature Flags

| Setting | Default | Effect |
|---|---|---|
| `enable_dream_state_compactor` | `true` | When `false`, `DreamStateCompactionJob` and manual compaction start are skipped. |
| `enable_garbage_collector` | `true` | When `false`, `GarbageCollectionJob` and manual GC runs are skipped. |
| `enable_stale_memory_scan` | `true` | **Stale memory scan.** When `false`, the scheduled scan that flags stale observations for review is skipped. |
| `enable_contradiction_detection` | `true` | **Contradiction detection.** When `false`, the contradiction detector (in the stale memory scan and the `detect_contradictions` endpoint) finds no pairs. |
| `enable_review_policy_no_shared_subject` | `true` | **Review policy** (1.78.0). Dismisses pending `contradiction` rows and "Outdated by a fact" rows (judged ones too since 1.80.0) whose two facts share no subject by their keyword paths, including facts on two sibling entities the paths don't connect, and (1.96.1) "Outdated by a fact" rows whose two facts are on one entity, name no entity and share no LLM word. Since 1.101.1, with `knowledge_consolidation_enabled` on, also rows whose two facts both have themes and share none that counts ("the facts share no theme"), unless they are within 0.10, a search term found the row, or it is a `Key: value` change; and since 1.102.0 rows about a work log ("a work log is never outdated or contradicted"): the older fact of an "Outdated by a fact" row, either fact of a contradiction. The keyword checks do nothing while `fact_keywords_enabled` is off, the theme and work-log checks while `knowledge_consolidation_enabled` is. `bin/rails graph_mem:fact_keywords:review_report` shows the counts first, read-only. |
| `scheduled_run_catch_up_enabled` | `true` | **Start the scheduled jobs when the machine is idle** (1.99.0, Dream State R3-3b; the boot catch-up of 1.86.0 before). Every 5 minutes (production), `ScheduledRunCatchUpJob` starts "Run all scheduled jobs now" when nothing used graph_mem (an MCP tool call, a page of this app, a REST request; not the live refreshes) for `scheduled_run_idle_minutes`, counted from the latest activity, Solid Queue's start or a wake from sleep, whichever is latest: one run per idle period, at least `scheduled_run_min_gap_hours` after the last start. When someone comes back it stops the run between steps ("Paused for activity") and resumes it after the next idle period. While no run has finished for 24 hours, 15 idle minutes are enough. A run the operator paused is never resumed by itself and blocks new starts; a run cut off by a power cut is resumed. Turned off, the scheduled jobs run only from the button (production has no night times since 1.99.0). See [Dream State](dream_state.md#when-it-runs-the-idle-trigger-r3-3b). |
| `scheduled_run_idle_minutes` | `60` | Range 15-720. **Idle minutes before the scheduled jobs start** (1.99.0): how long nothing must use graph_mem before the idle trigger starts or resumes the scheduled run. |
| `scheduled_run_min_gap_hours` | `6` | Range 1-24. **Minimum hours between two starts** (1.99.0): the idle trigger starts no new scheduled run within this many hours of the last start (a resume isn't a start; compaction runs started from the card don't count). |
| `mcp_apps_enabled` | `true` | **MCP Apps views** (1.87.0). MCP servers declare the MCP Apps extension (`io.modelcontextprotocol/ui`), list the `ui://graph-mem/graph` view and link `traverse_graph` and `find_shortest_path` to it, so hosts that support the extension render it ([protocol_compat.md](protocol_compat.md#mcp-apps)). Saving a change rebuilds the HTTP MCP servers (open sessions close); a stdio runner picks it up when restarted. Turned off, MCP answers exactly as in 1.86.2. |
| `mcp_skills_enabled` | `false` | **Skills over MCP** (1.91.0). MCP servers declare the Skills extension (`io.modelcontextprotocol/skills`, no `directoryRead`), answer `skills/list` and `skills/get`, and serve the repo's `skills/` as `skill://` resources with SHA-256 digests (`project-scan` not on readonly) ([protocol_compat.md](protocol_compat.md#skills-over-mcp)). No host we use consumes it yet. If a file under `skills/` can't be loaded, the server is built without the extension (logged as `[McpSkills] skills not served`). Saving a change rebuilds the HTTP MCP servers (open sessions close; once per save, with `mcp_apps_enabled` too); a stdio runner picks it up when restarted. Turned off, MCP answers exactly as in 1.90.0. |
| `llm_keywords_enabled` | `true` | **LLM keywords** (1.83.0). For a fact whose keyword path mentions no entity, ask the summary LLM chain for 1–3 words naming what it is about (never a value), so two such facts on one entity can be told apart: the same subject, related or unrelated (`FactKeywords::LlmWords`). Computed by `FactKeywordsJob` after the paths and by a project scan for its own facts. Needs `fact_keywords_enabled`. Turned off, nothing is asked and stored words are ignored. `bin/rails graph_mem:fact_keywords:llm_report` counts them, read-only. |
| `fact_keywords_enabled` | `true` | **Fact keywords** (1.77.0). When `true`, every fact gets a keyword path (`FactKeywords`): its project, the entity that holds it, then the project's entities it mentions, in the order it names them. Computed by `FactKeywordsJob`, requested after a fact is written or its text changes and run by the scheduled run for anything left pending (one run at a time, under a database lock since 1.99.0); a project scan computes its own new facts before it commits. Turned off, nothing is computed and stored paths stay as they are. |
| `fact_supersede_enabled` | `true` | **Source fact supersede** (1.64.0). When `true`, a new or changed source fact queues `FactSupersedeJob`, which proposes "Outdated by a fact" review rows in the fact's project. Proposals only; applying on its own needs `enable_auto_apply_fact_supersede` (Review policies, off by default). |
| `knowledge_consolidation_enabled` | `false` | **Knowledge consolidation (topic labels)** (Dream State R4-1a). With the scheduled jobs, `KnowledgeConsolidationJob` asks the `consolidation` chain for each fact's kind and topic labels (aspects and themes) and each member entity's aspects, from one shared vocabulary ([dream state](dream_state.md#knowledge-consolidation)). Nothing in the graph moves: labels sit in their own table. Each pass is one undoable change set and writes no review row. Since 1.101.1 (R4-2) it also makes facts pair by a shared theme ([contradiction detection](contradiction_detection.md#pairing-by-a-shared-theme)), tells the judge the kinds and shared labels, and has the pass link a fix to the issue it resolves, with calls of the `judge` chain. Since R4-3a the pass also summarizes the labels of entities with more than 20 facts. Off, nothing is asked, facts are compared as if they had no label, and labels and links already written stay. |
| `knowledge_consolidation_projects` | `""` | The Project roots the pass labels, by name, comma-separated, case-insensitive. Blank: every project the cloud rule allows. |
| `knowledge_consolidation_local_llm` | `false` | **Let Ollama answer the consolidation pass.** Off: a project is labelled only when its prompts can reach a cloud entry (the project has Cloud on and the `consolidation` chain names a cloud provider); the others are skipped and named in the pass's report. Since 1.102.0 the pass also skips `ollama` in its chains, so a call no cloud model answers waits for a later pass, and a `judge` chain with no cloud provider leaves the "fixed by" links out. On: every project is labelled, and Ollama answers where a chain names it and the cloud isn't allowed or doesn't answer. The question that finds aliases needs a cloud model either way. |
| `knowledge_consolidation_timeout` | `420` | Range 30-600. The most seconds one consolidation LLM call (a batch of up to 20 facts) may take, on Ollama and on the bridge. A call cut off leaves its batch pending. |
| `topic_outline_only_over` | `0` | Range 0-1000; 0 is off. **Load long entities outline-first over (facts)** (Dream State R4-3a). An entity with more active facts than this, loaded by `get_entities` with no `topics`, `kinds`, `query` or `observation_limit`, returns its `topic_outline` and only the facts with no label of their own ([topic labels on read](mcp_tools.md#topic-labels-on-read)). It takes effect from 21 facts up, at least one of them labelled, since a shorter list has no outline. |

`enable_guest_access` is on **System › Access** (see [MCP Access](#mcp-access)).

**Review policies** (System › Settings › Review policies) gain in 1.64.0: `fact_supersede_max_distance` (0.45, 0.2-0.6: how close an observation must be to a source fact to be checked against it), `enable_auto_apply_fact_supersede` (`false`) and `auto_apply_fact_supersede_min_confidence` (0.9, 0.8-0.99). See `docs/architecture.md` "Source facts and fact supersede". And in 1.101.1 `pairing_theme_max_percent` (35, 10-100, whole numbers; "Common theme limit for pairing (%)"): a theme on more than this share of a project's active labelled facts doesn't count when two facts are compared by a shared theme; 100 turns the limit off, and a project under 20 labelled facts has none. Used only with `knowledge_consolidation_enabled` on.

**Auto-resolve value changes** (1.92.0, the same panel; `ReviewPolicies::AutoApplyContradiction`):

| Setting | Default | Range | What it does |
|---|---|---|---|
| `enable_auto_apply_contradiction` | `true` | — | **On by default.** A contradiction that is a plain value change is resolved without a question: two facts of one entity, with the same source and perspective, that are one `Key: value` line each with the same key and one changed value ("Port: 3000", later "Port: 3001"). The older fact is marked superseded by the newer one (link and reason set, nothing deleted), at most 100 per run. Undo the policy run on Review › Policies to revert: a fact the policy superseded once and that is active again (the run was undone, or you re-activated it) is never superseded by it again while its audit row is kept (90 days), so the pair stays in the queue for you. With knowledge consolidation on, a pair with a work log on either side is left alone: a work log is true when written. Turn it off to review these by hand. |
| `auto_apply_contradiction_free_text` | `false` | — | Also resolve two sentences that differ only in one or two values. Needs the toggle above. |
| `auto_apply_contradiction_max_distance` | `0.10` | 0.02–0.15 | Free text only: the most the two facts may differ (cosine distance). |
| `auto_apply_contradiction_max_tokens` | `2` | 1–2 | Free text only: how many values may differ. |

Never applied: different keys ("Port (dev)" / "Port (test)"), a changed unit ("5s" / "5m"), list-like values, a tie on which fact is newer, facts of two entities, sources or perspectives, and any contradiction that isn't a value change.

**Dependency-like entity types** (Dream State R1b, the same panel; `DependencyLikeTypes`):

| Setting | Default | What it does |
|---|---|---|
| `dependency_like_types` | `Framework, Gem, Tool, SoftwareLibrary, TestFramework` | The entity types a project **uses** rather than owns, comma-separated. A type matches by its canonical type (`EntityTypeMapping`, so the vocabulary's aliases count: `lib`, `library` and `frameworks` are Framework, `gem` and `rubygem` are Gem, `tools` is Tool), compared case-insensitively with the listed types canonicalized the same way; a Project never matches. It drives four things: the dream-state `dependency_edges` step queues a `relation_retype` row (`swap`) for an entity of such a type that is `part_of` a Project; phase `orphans` queues an `add` row (`Project depends_on entity`) for an orphan of such a type instead of parenting it; the `auto_apply_relation_retype` policy applies only those swaps; and a project scan links a global entity of such a type instead of making a project copy (see [dream_state.md](dream_state.md#phase-2-dependency_edges)). Saved normalized (`Gem, Tool`); each entry is a type name (letters, digits, spaces, `.`, `-`, `_`, up to 64 characters, not Project or one of its aliases), at most 20. Blank turns all four off. Read uncached, so a change applies to the next run. Each change writes an audit row. |
| `enable_auto_apply_relation_retype` | `false` | **Auto-apply dependency swaps** (`ReviewPolicies::AutoApplyRelationRetype`). Applies `relation_retype` rows of operation `swap` only (never `retype`, which creates a `part_of`, nor `add`), at most 100 per run, and only when the entity is still of a dependency-like type and the project has no fact that names the entity (held by it, its keyword path holds it, or its text names it while the path is pending) with an ownership phrase: "part of this project", "our own", "maintained here", "vendored", "forked" (`OWNERSHIP_PHRASES`). A name taken in the global scope skips the row (the swap queues an `entity_merge` suggestion when the namesake has the same type); a busy membership lock counts as busy and ends the step. Each run is an undoable change set (Review › Policies). |
| `enable_auto_apply_relation_review` | `false` | **Auto-end removed dependencies** (`ReviewPolicies::AutoApplyRelationReview`, 1.97.0). Ends a Project's `depends_on` from its `relation_review` row (never a `part_of` row), at most 100 per run, only when all four rules agree: the fact names the entity as what was removed (`RemovalEvidence::ObjectParse`); it doesn't also name it right after "replaced … with", "replaced … by", "switched to", "migrated to", "moved to", "upgraded to", "in favour of" or "in favor of" (`REPLACEMENT_MARKERS`); no newer fact of the project names it with a use phrase and no removal phrase (a read capped at 200 facts counts as one); and no audit row of the last 90 days reactivated the relation, by any actor. A busy membership lock counts as busy and ends the step. Each run is an undoable change set (Review › Policies); Undo makes its relations active again. |

**Knowledge entity types** (Dream State R3-1, the same panel; `DiscoveryKnowledgeTypes`):

| Setting | Default | What it does |
|---|---|---|
| `discovery_knowledge_types` | `Task, Issue, PossibleSolution, Step, Feature, BestPractice, TaskList, Workflow, ProjectPlan, Error, Documentation` | The entity types that record work or knowledge rather than code, comma-separated, matched as `dependency_like_types` is (by canonical type, case-insensitively, so `bug` and `todo` count; a Project never matches), with the same entry rules. A project scan's validation (`ProjectScanValidator`) leaves the manual facts and the relations of an entity of such a type alone (a fact an earlier scan wrote on it is still checked), and never queues a usage relation into one, nor a relation dream state's relation discovery wrote, for deletion: the source files are the truth for code, not for a task's history. A complete scan's missing-entity pass doesn't queue such an entity for deletion either (`delete_entity`), unless it has just obsoleted the entity's last scan-written facts, or an earlier scan wrote one of its active outgoing relations. Blank: validation checks every entity, as before. Read uncached; each change writes an audit row. |

**Verb candidates** (Dream State R3-2, the same panel; `RelationVerbAdoption`, see [dream_state.md](dream_state.md#the-third-rule-mentions-counted-r3-2)):

| Setting | Default | What it does |
|---|---|---|
| `relation_verb_min_count` | `3` (1 to 100) | The uses a verb needs in its main shape (a Step naming code is knowledge → code) before the Relation vocabulary page lists it as a candidate to confirm. |
| `relation_verb_min_holders` | `3` (1 to 50) | The distinct entities those uses must come from, in that shape, so one entity's facts can't make a candidate. |
| `relation_verb_min_consistency` | `70` (50 to 100) | The percent of the verb's counted uses, in every shape, that its main shape must hold. Every bound is inclusive: 7 uses of 10 make a candidate. |

Read uncached and clamped to their ranges right after each dream-state run's relationship discovery phase (`RelationDiscoveryFinishJob`); a candidate that falls below the bar goes back to counting, and a confirmed, suspended or ignored verb keeps its status. Each change writes an audit row.

**Relation links** (Dream State R3-3a, the same panel; `RelationLinkWriter` and `RelationLinkReverts`, see [dream_state.md](dream_state.md#writing-the-edges-and-correcting-itself-r3-3a)):

| Setting | Default | What it does |
|---|---|---|
| `relation_links_auto_apply` | `false` | At the end of each dream-state run, write the edges of the confirmed verbs: one undoable change set per run (`dream.relation_links`), listed on Activity and on the Relation vocabulary page. A pair whose facts give two different confirmed relations is queued in Review instead. Off, runs still count and learn the verbs, and still read the reverts of earlier edges. |
| `relation_links_per_run` | `100` (1 to 1000) | The most edges one run writes, besides the fixed caps of 25 per verb and shape and 10 per named entity. What the caps leave, the next run finds again. |
| `relation_verb_max_revert_rate` | `20` (1 to 100) | A confirmed verb is suspended when this percent of its edges of the last 90 days (after its Resume) were removed by a person or an agent or undone with their run, counted from 10 edges. Both bounds are inclusive: 2 of 10 suspends. An ended edge doesn't count. |

Read uncached and clamped, in the same job, after the counting.

Boolean flags consumed by background workers use direct database reads so Solid Queue processes see UI changes without restart.

## Database Backup

On **System › Backups** (`/system/backups`), with **Run backup now** and the files. **Restore** asks you to type the file name again (checked on the server: a mismatch answers `422` and restores nothing); **Delete** asks for a confirmation.

| Setting | Default | Effect |
|---|---|---|
| `backup_folder_path` | `db/backup` | Relative to `Rails.root` or absolute path for `.sql.bz2` files. |
| `backup_keep_max` | `10` | Keep the N newest managed backups per environment (`*_<env>.sql.bz2`) after each successful dump. Legacy manually named files are not pruned. |
| `backup_schedule_cron` | from `recurring.yml` | Read-only display of `DatabaseBackupJob` schedules for the current environment. |
| `enable_scheduled_backups` | `false` | When `true`, `DatabaseBackupJob` runs on the production schedule in `config/recurring.yml` (1pm and 5pm GMT). |

### Rake tasks

- `bin/rails db:dump` — create `{YYYYMMDDHHMM}_{env}.sql.bz2`, then prune old files
- `bin/rails db:list_backups` — list backups for the current environment
- `bin/rails db:restore` — destructive restore (`FILE=` optional)

### Docker

Mount the host backup directory to match `backup_folder_path` (see `DB_BACKUP_HOST_PATH` in `docker-compose.yml`).

## Embeddings

| Setting | Default | Effect |
|---|---|---|
| `embedding_url` | `""` | Embedding server URL. Blank defers to `OLLAMA_URL` ENV. |
| `embedding_model` | `""` | Model name. Blank defers to `EMBEDDING_MODEL` ENV. |
| `embedding_provider` | `""` | `ollama` or `openai_compatible`. Blank defers to `EMBEDDING_PROVIDER` ENV. |
| `embedding_dims` | `0` | Expected vector size. `0` defers to `EMBEDDING_DIMS` ENV or default `768`. |
| `embedding_backfill_schedule_cron` | from `recurring.yml` | Read-only display of `EmbeddingScheduledBackfillJob` schedule. |
| `enable_scheduled_embedding_backfill` | `false` | When `true`, the scheduled run's backfill step runs for records missing embeddings. |
| `suggest_merges_mode` | `exact` | **Merge suggestions only** (`suggest_merges`: the MCP tool and `GET /api/v1/maintenance/suggest_merges`): how each entity's look-alikes are found. `exact` compares it with every other embedded entity (slower on a big graph, never misses a pair); `ann` reads the HNSW index's nearest rows and filters them afterwards (much faster, may miss a close pair; without the VECTOR KEYs it runs `exact`). Search never reads it: searches stay exact. **Before `ann`**, run `bin/rails graph_mem:vector_recall MERGE=1` and keep `exact` unless its average is at least 0.8 with no probe below 0.5 ([operator guide](operator/embeddings.md#merge-suggestions-exact-or-ann)). Any value but `ann` means `exact`; read on each call, uncached. 1.98.0. |
| `suggest_merges_time_budget_seconds` | `30` (1-600) | **Merge suggestions only**: the most seconds one `suggest_merges` call (MCP or REST) may scan. When it runs out the scan stops with the pairs found so far: the MCP tool's `next_move` then starts with "Scan stopped after the time budget: N of M entities checked.", and the REST answer adds `stopped_by_budget: true`, `entities_checked` and `entities_total`. It still stops at `limit` first. To check more, raise it, pass an `entity_type`, or switch the mode to `ann` (check its recall first). Read once per call, uncached. 1.98.0. |

The two `suggest_merges_*` settings come last in the tab, each with an info button (ⓘ) whose tooltip says the same, so they can't be mistaken for search settings.

Resolution order for runtime embedding config: **AppSettings → ENV → defaults** (`EmbeddingConfig`). Saving the Embeddings tab calls `EmbeddingService.reset_instance!`.

See [operator embeddings guide](operator/embeddings.md).

## Search

Per-channel weights of the hybrid search's ranking (1.98.0, step 6a of the [vector search plan](plans/done/mariadb-vector-search-plan.md)), and the switches of the two FULLTEXT channels: names and aliases (step 6b, [below](#fulltext-matching)) and facts (step 6c, [below](#fulltext-matching-of-facts)). `HybridSearchStrategy` fuses four channels with Reciprocal Rank Fusion (one more for each FULLTEXT switch that is on); each channel's contribution is multiplied by its weight. Each weight is a float from 0 to 3 (default `1.0`; `search_weight_fulltext` `0.25`, [why](#fulltext-matching); `search_weight_observation_fulltext` `0.05`, [why](#fulltext-matching-of-facts)), has an info button (ⓘ) whose tooltip says the same as the table, and is read once per search, uncached and clamped to 0-3, in one settings query together with both FULLTEXT switches (`AppSettings.search_settings`), so every process sees a change on its next search and a search costs one settings query, as before the switches existed. A save takes only a plain number (`1`, `1.5`, with a decimal point): blank, `abc`, `NaN`, `0x2` and `0,5` are refused with a 422 and nothing is saved, so a typo can't silently mean 0. **At least one weight in force must stay above 0**: a save that would leave the four at 0 is refused, unless a FULLTEXT switch is on (as saved, or as stored when the save doesn't post it) with its weight above 0. While a FULLTEXT switch is off its weight isn't in force and doesn't count.

| Setting | Default | Effect |
|---|---|---|
| `search_weight_text` | `1.0` (0-3) | **Text matches**: the query's words found in entity names, types and aliases (`EntitySearchStrategy::FIELDS`). The channel keeps its own score term (`1 + its score / the top score`); the weight multiplies the whole contribution. |
| `search_weight_entity_vector` | `1.0` (0-3) | **Meaning of entities**: the entity embedding's nearest neighbours. Contribution `1 / (60 + rank + 1)`, times the weight. |
| `search_weight_observation_vector` | `1.0` (0-3) | **Meaning of facts**: entities ranked by their nearest observation embedding. Same term, times the weight. |
| `search_weight_temporal` | `1.0` (0-3) | **Dates**: a date or period in the query re-weights the entities the other channels found (it adds no candidate of its own, except for a query that is only a date). Same term, times the weight. |
| `search_fulltext_enabled` | `false` | **FULLTEXT matching of names and aliases** (step 6b): adds MariaDB FULLTEXT word and word-prefix matches on entity names and aliases, fused with the existing matching. Off by default; while off, search is exactly as before (see [FULLTEXT matching](#fulltext-matching)). |
| `search_weight_fulltext` | `0.25` (0-3) | **FULLTEXT matches**, while `search_fulltext_enabled` is on: `1 / (60 + rank + 1)`, times the weight. Ignored while it is off, and in subgraph mode. Lower by default than the others (Steve, 2026-12-03): on the synthetic query set, `1.0` lowered summary-mode MRR from 0.917 to 0.841, since FULLTEXT can't see CamelCase or `_`-joined names and its matches on other names push those down; `0.25` kept it at about 0.92, still above off (0.917) (see [FULLTEXT matching](#fulltext-matching)). |
| `search_fulltext_observations_enabled` | `false` | **FULLTEXT matching of facts** (step 6c): adds MariaDB FULLTEXT word and word-prefix matches on the text of active facts (observations), fused with the existing matching. Its own switch, apart from the names' one. Off by default; while off, search is exactly as before (see [FULLTEXT matching of facts](#fulltext-matching-of-facts)). |
| `search_weight_observation_fulltext` | `0.05` (0-3) | **FULLTEXT matches of facts**, while `search_fulltext_observations_enabled` is on: `1 / (60 + rank + 1)`, times the weight. Ignored while it is off, and in subgraph mode. Lower by default than the names' one (Steve, 2026-12-04): on the synthetic set, with the names' FULLTEXT on too, `0.1` pushed `schema/migrator` from 2nd to 12th and `0.25` lowered the MRR of CamelCase and `_`-joined name queries from 0.86 to 0.73; `0.05` kept every name query in the top 10, and the fact answers ranked the same at any weight above 0 (see [FULLTEXT matching of facts](#fulltext-matching-of-facts)). |

- **With the four weights at `1.0` (their default) and both FULLTEXT switches off, the ranking is the one before 1.98.0**: the same results, in the same order, at the same scores (golden specs pin it).
- **`0` makes a channel count for nothing, it doesn't switch it off** (Steve, 2026-12-03): the channel still runs and still finds its candidates (with their `matched_fields` label), but adds nothing to their score, so those results rank by the other boosts (name match, relations, context) and after the results other channels found, instead of vanishing; ties keep the channel's own order, so `limit` keeps its best ones. With the temporal weight at 0 a query that is only a date still lists the entities with facts in that time (ordered by the post-fusion boosts); with the text weight at 0 a name-only match still appears. To really stop a channel's cost (the embedding call), turn off what feeds it (`semantic: false`, embeddings) rather than the weight.
- **Raising a weight** (up to 3) makes the channel count more against the others; the post-fusion boosts (exact name, entity type, relation count, context) are added after, unchanged.
- **What it affects:** the ranked search (`search` in summary mode, `GET /api/v1/memory_entities/search`, the Search page) and the entity lookup `summarize` does first, which all call `HybridSearchStrategy`. Not merge suggestions, and not subgraph mode (`include` values), which ranks with `SearchRelevanceBooster`, not RRF. No MCP parameter changes; the only output changes are the FULLTEXT channels' labels in `matched_fields`, `"fulltext"` (names) and `"observation_fulltext"` (facts), each only while its switch is on.
- The FULLTEXT channels of 1.98.0 (PRs H and I of the plan) take one more `search_weight_<channel>` each: `search_weight_fulltext` is the entities' (PR H), `search_weight_observation_fulltext` the facts' (PR I).

### FULLTEXT matching

`search_fulltext_enabled` (1.98.0, step 6b of the [vector search plan](plans/done/mariadb-vector-search-plan.md); **off by default**, Steve, 2026-12-03) turns on `FulltextSearchStrategy`: a boolean-mode prefix match, `MATCH(name, aliases) AGAINST('tok* tok*' IN BOOLEAN MODE)`, on the existing index `index_memory_entities_fulltext (name, aliases)` (no migration). It is read once per search, uncached, in the same settings query as the weights (in subgraph mode only when name and aliases are both searched, or facts are, for the [facts' switch](#fulltext-matching-of-facts)); a failed read is off.

- **What it adds:** words and word beginnings of entity names and aliases, in any order (`service order` and `ord serv` find "Synth Order Service"; `order-service` and `schema/migrator` find names whose words are separated by spaces). Matching ignores case and accents.
- **What it can't do:** split CamelCase (`SynthParserKit` is one word to it, so `parser kit` doesn't find it) or `_`-joined names (`synth_order_cache` is one word, so `order cache` doesn't), see words of 1-2 letters (`ui`, `ci`) or InnoDB's stopwords (`the`, `for`, `with`...), or match the middle of a word (`voice` doesn't find "Invoice"). The existing `LIKE` matching still finds all of those: FULLTEXT is fused with it, never in its place.
- **Ranked search** (the `search` tool's summary mode, its REST copy, the Search page in Auto and Text modes, and the entity lookup `summarize` does first): a fifth RRF channel, right after the text one, where any word may match (more words rank higher); its results carry `"fulltext"` in `matched_fields`, and `search_weight_fulltext` weighs it. It doesn't run without the text channel (the Search page's Semantic mode), for a query that is only a date, or when a search leaves out name or aliases (`search_in_name` / `search_in_aliases` false: the index covers both together).
- **Subgraph mode** (`include` values): an extra candidate source next to the whole-phrase `LIKE`, where **every** word must match (up to 500 entities), then ranked by `SearchRelevanceBooster` as before. Any-word matching was measured and dropped: it buried the answers under entities holding one of the words. The weight doesn't apply here.
- **The query is built from the search text with only its word characters**: cut at 1,000 characters, split on everything else (so no boolean operator `+ - < > ( ) ~ * " @` gets through), words of 3 to 84 characters that aren't stopwords, at most 8, each followed by `*`, bound as a parameter of one fixed SQL text. A search with no such word runs no FULLTEXT query.
- **Measured on a synthetic set** (500 entities, 30 queries, the plan's "As built (PR H)" has the tables): subgraph mode gains the most (recall@10 0.37 to 0.80, MRR 0.37 to 0.74), since its `LIKE` needs the whole phrase in order. In ranked search the answers it adds come with a cost when it weighs as much as the other channels: at `search_weight_fulltext` 1.0, CamelCase and `_`-joined names (which it can't see) dropped below entities it does match (MRR 0.917 to 0.841). Hence the default `0.25` (Steve, 2026-12-03), where recall@10 rose from 0.93 to 1.00 and MRR stayed at about 0.92, still above off (0.917). FULLTEXT relevance depends on the index's statistics (InnoDB weighs each word by how many indexed rows hold it), so the exact MRR moves by a few thousandths from one database to another. Measure on your own graph before raising it.

### FULLTEXT matching of facts

`search_fulltext_observations_enabled` (1.98.0, step 6c of the [vector search plan](plans/done/mariadb-vector-search-plan.md); **off by default**, its own switch, Steve, 2026-12-03) turns on `ObservationFulltextSearchStrategy`: the same boolean-mode prefix match on the facts' text, `MATCH(content) AGAINST('tok* tok*' IN BOOLEAN MODE)`, on the index `index_memory_observations_fulltext (content)` (migration `20261204120000`, index only). It counts **active** facts only, keeps to the perspective and the project/type filter the observation-vector channel uses, and ranks each entity by its best-matching fact. The query is built exactly as for names (`FulltextQuery`: word characters only, 3-84 characters, no stopwords, at most 8 words, one fixed SQL text). It is read in the same settings query as the weights and the names' switch (in subgraph mode whenever facts are searched); a failed read is off.

- **What it adds:** facts whose words, or word beginnings, the query holds in any order and with other words between (`manifest parcel` and `parc mani` find "Delivers parcel manifests to the warehouse dock"). Neither vectors (when the embedding service is down, or in the Search page's Text mode) nor the `LIKE` of subgraph mode, which needs the whole phrase, find those.
- **What it can't do:** the same as for names: CamelCase and `_`-joined words (`backfill job` doesn't find "TenantBackfillJob"), words of 1-2 letters (`s3`, `eu`), stopwords, the middle of a word (`duplicates` doesn't find "Deduplicates"; subgraph mode's `LIKE` still does).
- **Ranked search:** a sixth RRF channel, right after the observation-vector one, where any word may match; its results carry `"observation_fulltext"` in `matched_fields` (Steve's choice of label, 2026-12-03), and `search_weight_observation_fulltext` weighs it. It follows the text channel (it doesn't run in the Search page's Semantic mode, nor for a query that is only a date) and doesn't run when a search leaves out facts (`search_in_observations: false`).
- **Subgraph mode:** an extra candidate source next to the whole-phrase `LIKE` on facts, where **one active fact must hold every word** (up to 500 entities), ranked by `SearchRelevanceBooster` as before. The weight doesn't apply here.
- **Measured on a synthetic set** (500 entities, 500 facts, 45 queries, 11 of them answered only by a fact; lexical channels only; the plan's "As built (PR I)" has the tables): the fact queries' recall@10 rose from 0.09 to 0.91 in ranked search (MRR 0.09 to 0.53: the answers come in at ranks 1-4, one at 32, below the entities whose names hold the query's words, which the text channel ranks first) and from 0.09 to 0.82 in subgraph mode (MRR 0.73). On PR H's 30 name queries the default `0.05` cost nothing: MRR 0.917 to 0.921 alone, 0.924 to 0.929 with the names' FULLTEXT on, every answer still in the top 10. Weighed higher it hurts them: at `0.1` with the names' FULLTEXT on, `schema/migrator` fell from 2nd to 12th; at `0.25` the CamelCase and `_`-joined ones' MRR fell from 0.86 to 0.73; at `1.0` alone the 30 queries' MRR fell to 0.60. **What the set can't show:** with the embedding service up, each vector channel lists up to twice the limit, and an entity only this channel finds scores `weight / 61` at best before the boosts, below the last of those (`1 / 80` at limit 10) at any weight under about 0.75; so at the default its matches mostly reorder what the other channels found, and stand alone mainly in Text mode or while embeddings are down. The same caveat as for names: relevance depends on the index's statistics, and facts deleted or made obsolete stay in them (a deleted fact until the table is rebuilt or `OPTIMIZE TABLE` runs; an obsolete one for good, since only active facts are matched but all are indexed). On the test database, 50,000 deleted synthetic facts moved the fact queries' MRR from 0.53 to 0.41 until the table was rebuilt.
- **Cost:** about 2 ms more per search on that set; on 5,000 synthetic facts, about 8 ms more in ranked search and 15 ms more in subgraph mode (more candidates to rank). Ranked search matches any word, so a word many facts hold makes MariaDB read each of those facts' rows. That stays in milliseconds while the `memory_observations` table fits in InnoDB's buffer pool (about 20 ms for 11,000 matching facts out of 20,000), and stops when it doesn't: a fact row with its embedding takes 3 to 5 KB, and on a test database with 50,000 facts (about 200 MB) and the default 128 MB pool, a query matching half of them read some 13,000 pages from disk and took 1.5 to 2.7 s (43 ms with the same rows minus the embedding column, which fit). The every-word match of subgraph mode stayed at 10 to 40 ms there (the whole-phrase `LIKE` it adds to already took about 4 s at that size). Before turning it on for a large graph, check that the table fits in `innodb_buffer_pool_size`.

## Summaries

| Setting | Default | Effect |
|---|---|---|
| `enable_llm_summarization` | `false` | When `true`, `summarize` attempts LLM synthesis after building deterministic evidence. When `false`, only deterministic extractive output is returned. |
| `summary_url` | `""` | Text-generation server URL. Blank defers to `SUMMARY_URL`, then `OLLAMA_URL` ENV. |
| `summary_model` | `""` | Interchangeable model name (e.g. `qwen3:8b`). Blank defers to `SUMMARY_MODEL` ENV or default. |
| `summary_provider` | `""` | `ollama` or `openai_compatible`. Blank defers to `SUMMARY_PROVIDER` ENV or `ollama`. |
| `summary_timeout` | `0` | HTTP timeout in seconds. `0` defers to `SUMMARY_TIMEOUT` ENV or default `30`. |
| `summary_max_tokens` | `0` | Maximum generated output tokens. `0` defers to `SUMMARY_MAX_TOKENS` ENV or default `256`. |
| `summary_num_ctx` | `0` | Ollama context window sent as `options.num_ctx` on every generation request (2048-131072). `0` defers to `SUMMARY_NUM_CTX` ENV or default `8192`. |
| `summary_observations_per_entity` | `3` | Maximum observations selected per entity before capping. `0` disables the cap. |

Resolution order for runtime summarization config: **AppSettings → ENV → defaults** (`SummarizationConfig`). Saving the Summaries tab calls `SummaryGenerationClient.reset_instance!`.

The `SUMMARY_*` variables apply to native runs only (`bin/dev` loads `.env`). `docker-compose.yml` doesn't pass them to the container, on purpose, so there it is **AppSettings → defaults**, with `summary_url` falling back to `OLLAMA_URL` (passed). Set the container's values in this tab.

The embedding model and summary model are independent. Retrieval continues to use `EmbeddingConfig`; summarization uses `SummarizationConfig`.

See [summarization guide](summarization.md).

### Provider chains and the host bridge

Which provider each LLM task tries: Ollama (the default) or an agent CLI on the host, through the loopback bridge ([agent-CLI backends](agent_cli_backends.md)). A bridge entry is used only for projects with Cloud on (Projects page) and only while the app has the two environment variables below; otherwise the chain moves on. Shown in **Settings › Summaries**, with the **Host bridge** block (**Check now**) and **Host setup** (the host command for the current chains).

| Setting | Default | Effect |
|---|---|---|
| `llm_chain_summary`, `llm_chain_scan`, `llm_chain_judge`, `llm_chain_consolidation` | `ollama` | The providers the task tries, in order. One of a fixed list (`Llm::Chain::VALUES`): `ollama`, `agent_cli`, `agent_cli,ollama`, `ollama,agent_cli`, and `claude`, `devin`, `claude,devin`, `devin,claude`, each also followed by `ollama`. `ollama` alone behaves as before the bridge existed. |
| `llm_profile_claude_model`, `llm_profile_devin_model` | `""` | The model a `claude` or `devin` entry tries first, one its lockdown gate passed. Blank: the entry answers "not configured" and the chain moves on. |
| `llm_profile_claude_backup_models`, `llm_profile_devin_backup_models` | `""` | Up to three more models, comma-separated, tried in order when a model is unavailable, over quota, rate limited, needs payment or wasn't tested by the gate. Background jobs only: a request tries each entry's primary model once. |
| `llm_agent_cli_profile` | `""` | The profile an `agent_cli` entry uses (`claude` or `devin`). Blank: `agent_cli` is skipped. |
| `llm_agent_cli_model` | `""` | The model an `agent_cli` entry runs when its profile has no `llm_profile_<name>_model` (that field wins when set). |
| `llm_inline_cloud_tasks` | `""` | Blank: no `summarize` request (MCP or REST) waits on the bridge. `summary`: it tries each bridge entry of its chain once, primary model only, then Ollama if listed. `detect_contradictions` never uses the bridge. |
| `llm_inline_cloud_timeout` | `20` | The most seconds each such request attempt waits (5-60). With two profiles in the chain a request can wait twice this, plus the summary timeout for Ollama. |
| `llm_budget_<task>_calls` | `0` | Bridge calls the task (`summary`, `scan`, `judge`, `consolidation`) may make per calendar day, retries and backup models included. `0`: no limit. Over it, the call goes to the next chain entry. |
| `llm_budget_<task>_tokens` | `0` | Estimated tokens (prompt plus answer) the task may send to the bridge per calendar day. `0`: no limit. |

Environment only (no setting; see `.env.example`):

- `LLM_BRIDGE_URL`: exactly `http://127.0.0.1:<port>` (default port 8765). Unset or any other form: every bridge entry is skipped.
- `LLM_BRIDGE_TOKEN_FILE`: the bridge's token file, owned by the app's uid and mode 0600. Default `~/.local/state/agent-cli/bridge.token` in the app user's home, which in the container (`HOME=/home/rails`) doesn't exist, so set it to the host path.

`script/llm_bridge/setup.sh` prints both (`--write-env` appends them to `.env`). In Docker the app reads them when it is created: recreate it with `bin/up app` after a change.

## Imports

| Setting | Default | Effect |
|---|---|---|
| `import_observation_duplicate_max_distance` | `0.35` | Maximum semantic distance for treating imported observation text as an existing fact (the headless JSON import and the SQL import's follow-up use it). Range `0.20` (strict) to `0.50` (broad). |

The headless JSON import (`graphify:import`, `rails_ast:import`) embeds the texts it compares before it takes the membership lock (1.93.3: every distinct text, one embedding call each) and only looks the vectors up under it. When the embedding service fails then, the import fails before writing anything, as before. A fact the pre-read missed (its entity or facts changed before the lock) is matched by its exact text only, and the import's log says how many ([troubleshooting](troubleshooting.md#problem-an-import-matched-facts-exactly-only)).

## Project Scans

| Setting | Default | Effect |
|---|---|---|
| `project_scan_subfolders` | `Projects` | Comma- or newline-separated folders, relative to the scan root, that may be scanned (e.g. `Projects, work/clients`). Read uncached on every scan request and at job start, so a change applies at once in every process. Blank = the whole scan root (hidden folders and secret files stay blocked). Replaces `project_scan_roots`, which is ignored and can be cleared from Settings. |
| `project_scan_chunk_output_tokens` | `2048` | The answer budget of one part of an LLM scan, sent as `num_predict` (512-8192). Each part's files get `(summary_num_ctx − this − the prompt) × 0.9` tokens. See [summarization](summarization.md#project-scans). |
| `project_scan_max_chunks` | `16` | The most parts (model requests) one LLM scan sends (1-64). Files past it aren't sent: they are counted and listed, and the scan is partial. |
| `project_scan_bytes_per_token` | `3.0` | The scan's token estimate (2.0-6.0, no tokenizer). Lower it when parts come back cut or rejected (smaller, more parts); raise it for fewer, fuller parts. |
| `project_scan_fact_duplicate_max_distance` | `0.2` | How close (cosine distance, 0.05-0.4) a scanned fact may be to one its entity already holds and still be skipped as the same fact reworded (1.76.0). Lower is stricter; without embeddings only an exact repeat is skipped. |

Every scan entry point (dashboard, `POST /api/v1/scan`, MCP `scan_project`, job start) resolves the path through `ScanRootPolicy`: the scan root comes from `GRAPH_MEM_SCAN_ROOTS` (in Docker, the read-only home mount) or natively `Dir.home`; `PROJECT_SCAN_ROOTS` is gone. See [container scan mounts](container_scan_mounts.md) and the [project scan skill](../skills/project-scan/SKILL.md) for the scan workflow.

## MCP Access

On **System › Access** (`/system/access`), under the access status rows, with `enable_guest_access` (`true`: lets the read-only guest sign in; no effect until a guest password is set in `GRAPH_MEM_GUEST_PASSWORD` or credentials `guest.password`; when `false`, signed-in guests are signed out on their next request).

Additive parts of the three MCP allowlists (UI-2a). Each adds to its ENV variable, which the tab shows as read-only text and which can't be removed here. Read uncached by `GraphMem::McpAccessLists`; a save applies at once through `OfficialMcp.refresh_access!` (a hosts or origins change also closes open MCP sessions). Validated on save (any refused entry: `422`, nothing saved) and audited per changed key. Not secrets. See [MCP access control](mcp_access_control.md#adding-entries-at-runtime-system--access).

| Setting | Default | Effect |
|---|---|---|
| `mcp_extra_allowed_ips` | `""` | Addresses or CIDR ranges appended to the effective `GRAPH_MEM_MCP_ALLOWED_IPS` list (the defaults when unset). `any`/`all`/`*` and a `/0` refused; public ranges only with `GRAPH_MEM_MCP_TOKEN`, and inactive while it is unset. Ignored when ENV allows any IP. |
| `mcp_extra_allowed_hosts` | `""` | Host names, IPv4 or IPv6 addresses, with an optional `:port`, added to `GRAPH_MEM_MCP_ALLOWED_HOSTS`. Loopback names are always accepted and not stored. |
| `mcp_extra_allowed_origins` | `""` | Exact `http(s)://host[:port]` origins added to `GRAPH_MEM_MCP_ALLOWED_ORIGINS`: accepted by the transport and granted CORS on `/mcp`. |

## Retention

These settings are on the **Telemetry & retention** tab.

| Setting | Default | Effect |
|---|---|---|
| `compaction_review_row_retention_days` | `30` | Range 0-365. `MaintenanceReportRowCleanupJob` (a step of the scheduled run, after compaction) deletes approved, dismissed and ignored review rows older than this; active rows are kept. `0` uses the default (30). |
| `operation_progress_retention_days` | `90` | Range 0-3650 (1.103.0). The daily garbage collection deletes the progress rows of completed operations (scans, imports, exports, scheduled runs) older than this, and of failed ones older than twice this. The last row and the last completed one of each kind and project always stay. `0` keeps them all. |
| `tool_invocation_retention_days` | `90` | See [operator tool telemetry](operator/telemetry.md#retention-and-pruning). |

## Mission Control Jobs

- **URL:** `/system/queue` (System › Queue)
- **Auth:** same operator session (sign in at `/operator/login`)
- **Purpose:** inspect Solid Queue jobs, recurring tasks, and failures
