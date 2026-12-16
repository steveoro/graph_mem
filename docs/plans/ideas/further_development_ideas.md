# GraphMem main future development ideas

Open and unscheduled. Planned work lives in the plans next to this file.

## Core engine principles
1. Keep always Ruby MCP SDK up-to-date as often as possible as top priority (this idea should always stay here as a reminder rule).
2. Keep the rest of the app stack on the latest and compatible versions available, including Rails and the Ruby interpreter too: at the start of every PR, run a `bundle update removing as many versions pins as possible. Use a version pin only as last resort when it's the only way to keep the build green and stable.

## Management UI
- UI-8 polish still open and unscheduled: a command palette, saved searches, and dark mode (the light/dark theme switch). See `docs/plans/done/ui-dashboard-plan.md` §6 UI-8 and §7.
- About 57 `graph.css` classes look unused (`graph-btn*`, `graph-modal*`, `graph-nav*`, `obs-card*`, `search-form__*`, `search-results-*`, `node-action-menu*`, `ctx-*` and others), left in place when the `dm-*` rules were removed in 1.99.0. Verify each by hand (views, helpers, Stimulus controllers, classes built from strings), then remove.
- System › Activity builds its three filter lists on every load (`ChangeSet.kind_options`, `tool_options`, `actor_family_options`). `tool_name` has no index, and the actor family is a `GROUP BY` on `SUBSTRING_INDEX`, which no index serves. That's fine at today's size. If `change_sets` grows, cache the lists for a minute or build them from a recent window, and add `(tool_name, created_at)` for the tool filter.
- The JSON endpoints `GET /data_exchange/duplicate_relations` and `DELETE /data_exchange/delete_duplicate_relations` have no UI caller left (nothing in `app/views` or `app/javascript`), only `spec/requests/data_exchange_spec.rb`; System › Background jobs has "Repair relation duplicates". Decide whether to remove them with their specs.

## Background jobs
- `tree_walk` rebuilds its entity list on every batch (one relation query and an in-memory walk since the `tree_walk` fix): N × O(N + E) per phase, about 1 s at 607 entities but about 2.8 h at 50,000. Reuse the list across a slice's batches (R3-0), rebuilding only after a batch that merged something.
- `tree_walk`'s rewind after an auto-merge (1.100.1) repeats the entities processed after the moved children's new place, once per merge (Graphy's probe on #244: 3 merges, 180 repeats, 335 visits for 155 entities). To bound it, keep the rebuilt list's entries before the old position that the phase hasn't processed (normally the merged entity's former children) in the run's `stats`, as `relation_types` keeps `relation_cursor_id`, walk them first in the next batch, and leave the cursor where it was. Storing the whole processed set instead would also cover another actor reshaping the tree between batches while the cursor entity still exists, which today can still skip entities.
- Compaction phase totals (from the realtime progress TODO): the progress total counts the entities once per entity phase, so if `relationship_discovery` visits a different set than the entity count read at the start, the bar can jump. Cosmetic.
- A retention policy for old `OperationProgress` rows (completed exports, imports, scans, runs), with a cleanup job. Needs Steve's per-type policy first (what to keep and for how long).

## Documentation
- User docs on the progress semantics: the operation stream (`OperationProgressChannel`), what the counters and totals mean per operation type, and the fixed denominator. Today only the code and its specs describe them.
