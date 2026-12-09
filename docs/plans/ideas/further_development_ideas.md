# GraphMem main future development ideas

Open and unscheduled. Planned work lives in the plans next to this file; what is already scheduled is listed
under "Scheduled" and nowhere else.

## Scheduled
Planned after 1.99.0, under `[Unreleased]`, for the next version (answers 23 and 33 of `docs/plans/relation-discovery-plan.md`):
- A number typed on the Search page opens that entity id (the rest of the old "smart search" idea shipped: names, aliases and descriptions rank in `search`). Independent operator-UI PR.
- Activity feed filters (kind, actor, tool) and an app-wide "?" keyboard help overlay (from UI-8). Same PR.
- A graph stats page on one shared stats service, replacing the copies in `GetGraphStatsTool`, `Api::V1::MaintenanceController#stats` and `MaintenanceDashboardSnapshot#graph_stats`. Independent PR.
- The `FactKeywordsJob` overlap with a scheduled run (`perform_now` skips `limits_concurrency`, so the step can ask the LLM about the same pending facts twice): a database advisory lock in `FactKeywordsJob#perform`, in R3-3.

## Management UI
- UI-8 polish still open and unscheduled: a command palette, saved searches, and dark mode (the light/dark theme switch). See `docs/plans/done/ui-dashboard-plan.md` §6 UI-8 and §7.
- About 57 `graph.css` classes look unused (`graph-btn*`, `graph-modal*`, `graph-nav*`, `obs-card*`, `search-form__*`, `search-results-*`, `node-action-menu*`, `ctx-*` and others), left in place when the `dm-*` rules were removed in 1.99.0. Verify each by hand (views, helpers, Stimulus controllers, classes built from strings), then remove.
- The JSON endpoints `GET /data_exchange/duplicate_relations` and `DELETE /data_exchange/delete_duplicate_relations` have no UI caller left (nothing in `app/views` or `app/javascript`), only `spec/requests/data_exchange_spec.rb`; System › Background jobs has "Repair relation duplicates". Decide whether to remove them with their specs.

## Background jobs
- `tree_walk` rebuilds its entity list on every batch (one relation query and an in-memory walk since the `tree_walk` fix): N × O(N + E) per phase, about 1 s at 607 entities but about 2.8 h at 50,000. Reuse the list across a slice's batches (R3-0), rebuilding only after a batch that merged something.
- `DreamStateCompactor#cursor_start_index` falls back to `bsearch_index` when the cursor entity is gone, which assumes a list sorted by id. `tree_walk`'s list isn't, and `tree_walk` is the phase that merges, so after a merge removes the cursor entity the resume point is arbitrary.
- Compaction phase totals (from the realtime progress TODO): the progress total counts the entities once per entity phase, so if `relationship_discovery` visits a different set than the entity count read at the start, the bar can jump. Cosmetic.
- A retention policy for old `OperationProgress` rows (completed exports, imports, scans, runs), with a cleanup job. Needs Steve's per-type policy first (what to keep and for how long).

## Documentation
- User docs on the progress semantics: the operation stream (`OperationProgressChannel`), what the counters and totals mean per operation type, and the fixed denominator. Today only the code and its specs describe them.
