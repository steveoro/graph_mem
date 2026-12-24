# Plan: newest first, undoable entity deletes, and the last UI items

> **Status (2026-12-24):** done. P1 (#266), P2 (#269), P3 (#270) and P4 (#271) shipped in 1.103.0, P5 (#273) and P6
> (#274) in 1.104.0; both releases were checked in production the same day. One look is left, about the end of March
> 2027: what the read counts of item 3 say about relation weights and an unused-entity list. It took the ranking ideas
> left under "R4" in [`dream-state-semantics-plan.md`](../dream-state-semantics-plan.md) and the UI and retention items
> of [`ideas/further_development_ideas.md`](../ideas/further_development_ideas.md).

## Context

Knowledge consolidation is finished ([plan](knowledge-consolidation-plan.md)). Three things were left over: ranking
that knows age and use, a handful of UI items never scheduled, and one gap found on 2026-12-23: deleting an entity is the
one common change that Undo doesn't cover.

## Measurements (production graph, 2026-12-23, read-only, counts only)

| What | Count |
|---|---|
| Active facts / entities / active relations | 3,771 / 497 / 837 |
| Pairs of facts on one entity within distance 0.15, written a day or more apart | 47 |
| … of these, with the **same** trust score / the older higher / the newer higher | 35 / 2 / 10 |
| Relations with a `weight` / a `confidence` | 1 / 0 |
| Calls in 60 days: `search`, `get_entities`, `traverse_graph` | 476, 152, 2 |
| Entities with no relation but `part_of`, no child and no active fact | 1 |
| `operation_progresses` rows since 2026-07-15 | 325 |
| Classes in `graph.css` / named nowhere in the code | 78 / 57 |
| Raw colours in `graph.css` / in all the Tailwind files together | 67 / 9 |

What they say:

- **Age matters, and a tie-break covers most of it.** Every ranked read breaks a tie by position or id
  (`ObservationRankingService`, `GraphSearch::Snippets`), so the *older* of two equally trusted facts comes first.
- **There is no data for relation weights.** `traverse_graph` is hardly called, and `tool_invocations` stores argument
  keys only, never an id. So this plan records use first and computes no weight.
- **An unused-entity list would hold one row.** It isn't built; the counts of item 3 make it possible later.
- **Dark mode is cheap once `graph.css` is cleaned:** the pages already read 16 colour tokens (`@theme`).

## 1. Undo for a deleted entity (P2; answer 2)

Today a set that deletes an entity is `none` / `hard_delete` (`ChangeSet::Context::HARD_DELETE_TYPES`). Its audit rows
hold every column of the entity, its facts and its relations, so most of an undo is there already, and
`ChangeSetUndo::Merge#restore_source` restores an entity for a merge.

- **What comes back:** the entity, its facts and its relations, with their ids; its `part_of` children go back under it.
  The delete gave each child a new edge to the grandparent in the same set, so inverting the set's creates removes it.
- **What the audit rows miss:** topic labels, "fixed by" links and the pass's state rows go by `ON DELETE CASCADE`, with
  no audit row. The delete saves the labels and links in the set's `snapshot` (4 MB cap, as for merges). State rows and
  summaries aren't saved: the next pass writes them again.
- **References from other facts and relations:** the database sets `superseded_by_id` and `outdated_by_id` on facts, and
  `superseded_by_id` on relations, to NULL when their target goes. The snapshot keeps all three, and the undo sets them
  back where they are still empty.
- **Refusals, with nothing changed:** the name is taken in its scope, the project or the parent is gone, a child was moved
  or deleted since, or a relation's other end is gone. Each is named, as in every other conflict.
- **Vectors:** the restored rows are embedded again after the lock is released (`Effects#reembed`).
- **Scope:** every path that deletes through `RelationMembershipWrite::EntityDelete` (REST, `graph_delete`, a review row,
  the data exchange). Only sets made after the release. A single fact deleted for good stays `hard_delete`.
- **Texts:** the confirm dialogs that say an entity delete can't be undone change with it. `graph_delete`'s schema and
  description stay byte-identical.

## 2. Newest first (P3; answer 1)

- **The rule:** when two facts of one entity rank the same, the newer one comes first (`created_at`, then id). In
  `ObservationRankingService` (both modes), `GraphSearch::Snippets` and the entity panel. Relevance, trust and confidence
  still decide first, so no fact moves past a better match.
- **Unranked reads keep their order:** `get_entities` with no query, limit or `include_ranked` lists facts by id.
- **Close pairs in relevance mode** rarely tie. The kickoff measures how often the older one still comes first there. A
  second rule (move the newer of a pair within 0.15 in front of the older) is built only if that is more than a quarter
  of the pairs.
- **Measured before and after:** a synthetic graph with a fixed set of queries in a spec, and, read-only, the 47 pairs in
  production, each with a query made of the words its two facts share. **Bar:** ranked by trust, the newer comes first
  in the 45 pairs where its trust isn't lower (10 today); ranked by relevance, in at least three quarters of the 47.
  Every query of the set returns the same facts as before, only reordered.
- **As built (2026-12-23):** 41 pairs are left in production, after that day's corrections. The older came first in 30 of
  them by relevance, so the second rule is built, with two limits the measurement asked for: the newer may be at most 0.05
  less relevant (the 41 pairs differ by 0.045 at most; with no limit, pairs the query isn't about passed matches 0.47
  better), and it needs no less trust. Pairs written less than a day apart are left alone, as in the count above.

  | The newer first | Before | After | Bar |
  |---|---|---|---|
  | By trust, the 40 pairs where its trust isn't lower | 8 | 40 | 40 |
  | By relevance, all 41 | 11 | 40 | 31 |

  On 115 other queries the first ten facts were the same ten, in another order for 2 of them.

## 3. Recording use (P4; answer 1; one migration)

- **Table `entity_reads`:** `memory_entity_id`, `read_on` (a date), `returned`, `opened`; unique on the first two, deleted
  with the entity. Daily totals, no client, no query, no text.
- **`returned`** counts an entity in a `search` result. **`opened`** counts one an agent asked for by id
  (`get_entities`, `traverse_graph`'s start, `find_shortest_path`'s ends): the stronger sign that it was useful.
- **The write:** one upsert after the tool has answered, beside `ToolTelemetry.record`, and like it never able to fail a
  call. The operator's own pages and the REST API don't count. The Dream State plan wanted use computed at night from the
  tool-invocation log, with no write on a read path; that log has no ids, and each call already writes its row there, so
  answer 1 changes that rule for this one table.
- **Kept 400 days**, removed by the daily cleanup, so a year can be compared with the one before.
- **Shown** as "Opened by agents: 12 times in 90 days" in the entity panel, and nowhere else yet.
- **As built (2026-12-24):** the write takes 0.6 ms for one entity and 1.6 ms for 100 (median; the telemetry row beside it
  0.9 ms). It never waits for a lock, so a read can't hang on an import or a merge; the entity goes uncounted then. A
  search counts the page it returned. `rank_observations`, not in the list above, doesn't count (9 calls in 60 days).
- **What it is for:** about three months after the release, a read-only look decides whether relation weights or an
  unused-entity list are worth a plan. Nothing ranks by these counts before that.

## 4. Retention for progress rows (P2; answer 3)

- **Setting `operation_progress_retention_days`**, default 90, beside the telemetry one; 0 keeps everything.
- The daily garbage collection deletes completed rows older than that, and failed ones older than twice that. Active rows
  (pending, running, paused: `OperationProgress.active`) are never deleted.
- **Two rows always stay, whatever their age:** per operation type, and per project where the row names one, the newest row
  and the newest completed one. Pages and jobs read them: a project's last scan and import (`ProjectsOverview`), the last
  scheduled run (`ScheduledRunCatchUpJob`), and `MemoryEntity.last_scan_root`, from which the Cloud switch records a
  project's folder. So a project not scanned for a year keeps its folder, and the cloud gate reads what it reads today.
- **`compaction_runs.operation_progress_id`** has a foreign key that refuses the delete. The cleanup sets it to NULL for the
  rows it is about to delete, in the same transaction; no migration. The run itself stays.
- An export's or import's file has its own cleanup already; its page answers as it does today for an unknown id.

## 5. Clean `graph.css`, then dark mode (P5)

- **First the 57 classes** named nowhere in views, helpers, JavaScript, `lib/graph_mem` or controllers. Each is checked by
  hand for names built from strings (`"graph-btn--#{…}"`) before it goes.
- **The raw colours left** in `graph.css` and the Tailwind files become tokens.
- **Dark mode:** a second set of values for the 16 tokens. It follows the system by default, with a switch in the sidebar:
  System, Light, Dark, kept in `localStorage`. A small script with the page's CSP nonce sets it before the first paint, so
  no page flashes white.
- **Explore's canvas** reads the same tokens. The MCP Apps views keep the host's theme, as now.
- **Checked** with screenshots of every page in both themes, and a contrast of at least 4.5:1 for text on each surface.

**As built:**
- `graph.css` is gone, not only cleaned: what was left (the canvas's menus and tooltip) moved to `explore.css`. 58 of the
  78 classes had no use, one more than counted.
- Each token holds both values, `light-dark(light, dark)`, and `color-scheme` picks one. Following the system needs no
  script, and native controls and scrollbars follow too. The script in the page's head only sets a chosen theme.
- Three tokens are new: the text on a filled button (`on-fill`), the shadow and the dialogs' backdrop.
- **The canvas in the light theme changes too:** its white labels on light blue or orange were about 2:1. Explore takes its
  fills from the tokens; the MCP Apps view shares the rest of the canvas's styles and keeps its own colors.
- `spec/assets/theme_tokens_spec.rb` holds each text and surface pair to 4.5:1 in both themes, and allows no raw color
  outside the tokens.

## 6. Saved searches and the command palette (P6; answer 4; one migration)

- **Table `saved_searches`:** `name` (unique), `params` (the Search page's own filters, validated the same way), at most
  50. **Save this search** on the Search page; listed there and on Home, with rename and delete. For the operator; a guest
  sees the list and can't change it.
- **Command palette:** Ctrl+K (Cmd+K) opens a `<dialog>` with one field: pages of the sidebar, saved searches, then
  entities by name through the Search page's own endpoint, from two characters on. Arrows and Enter; Esc closes it. It
  opens pages and never changes anything. The "?" help lists it.
- **Not saved:** the last queries typed.

**As built (2026-12-24):**
- A search is checked when it is saved, by the code that runs it (`GraphSearch::Page.check`), so the two can't disagree. A
  project deleted later isn't noticed until the search is opened; the page then names the invalid filter.
- The palette reads its pages from the sidebar on the page, so a guest is offered only what a guest can open, and there is
  no second list to keep up to date.
- Entities come from `GET /search.json`, a second format of the same action, so the guest's search limits cover it. It uses
  Text mode: no call to the embedding service while someone types.
- On Home the saved searches are right under the health strip. Renaming and deleting are on the Search page only, as Home
  changes nothing.

## Approval items

| Item | What | Where |
|---|---|---|
| A1 | The order of facts in ranked reads changes (MCP and REST output; no schema or text change) | item 2 |
| A2 | Migration: `entity_reads`, and a write after each read tool call | item 3 |
| A3 | Migration: `saved_searches` | item 6 |
| A4 | A daily job deletes old progress rows by default | item 4 |

No new gem. The tool budget stays 12 / 9 / 22 and the `tools/list` snapshots byte-identical. Nothing touches the MCP
lockdown, the anonymizer or the cloud gate.

## Order and versions

| PR | Content | Release |
|---|---|---|
| P1 | `bundle update`, three small fixes, the `mcp` version in the docs (#266) | with 1.103.0 |
| P2 | Undo for a deleted entity; retention for progress rows (#269) | 1.103.0 |
| P3 | Newest first (#270) | 1.103.0 |
| P4 | Recording use (#271) | 1.103.0 |
| P5 | `graph.css` cleaned, dark mode (#273) | 1.104.0 |
| P6 | Saved searches, command palette (#274) | 1.104.0 |

P2 comes first because a wrong delete is the only change here that costs data. Each PR starts from a `bundle update`, as
the ideas file asks.

## Checks

- Every PR: specs with synthetic data that fail on the old code, the full suite, rubocop, brakeman, the MCP snapshots.
- P2: an undo spec for each delete path, with children, labels, links and a refused case each; undo, then redo.
- P2, the cleanup: a spec with a compaction run on an expired row, one with a paused row, and one where a project's only
  scan is a year old and `last_scan_root` still answers.
- P4: a read tool's call answers the same with the write failing; the cost of the write measured, at most 5 ms.
- P5 and P6: system specs with no CSP error in the console.
- After each release: a read-only production check of what the release was for.

## Answers (Steve, 2026-12-23)

1. **Ranking:** "Newest first, and record use". No relation weights and no unused-entity list in this plan.
2. **Undo for deleted entities:** yes, with the same button and the same 30 days.
3. **Progress rows:** 90 days; failed ones twice as long.
4. **Saved searches:** in the database.

## What stays out

- **Relation weight and confidence, and an unused-entity list:** until item 3 has about three months of counts.
- **Ranking by use:** the counts are only shown.
- **Undo for deletes made before the release,** and for a single fact deleted for good.
- **The rest of the ideas file:** `tree_walk`'s list and rewind, the progress totals, the Activity filter lists, the two
  JSON endpoints with no caller, and the docs on progress.
