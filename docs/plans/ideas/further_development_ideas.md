# GraphMem main future development ideas

Open and unscheduled. Planned work lives in the plans next to this file; what is already scheduled is listed
under "Scheduled" and nowhere else.

## Scheduled
Planned in the R3 train (answers 23 and 30 of `docs/plans/relation-discovery-plan.md`, 1.99.0):
- A number typed on the Search page opens that entity id (the rest of the old "smart search" idea shipped: names, aliases and descriptions rank in `search`). Independent operator-UI PR.
- Activity feed filters (kind, actor, tool) and an app-wide "?" keyboard help overlay (from UI-8). Same PR.
- A graph stats page on one shared stats service, replacing the copies in `GetGraphStatsTool`, `Api::V1::MaintenanceController#stats` and `MaintenanceDashboardSnapshot#graph_stats`. Independent PR.
- The `tree_walk` phase rebuilds its whole entity list for every batch, with one query per entity (`CompactionTraversal#tree_walk_ids`, called from `DreamStateCompactor` for each batch), so a run's cost grows with the square of the graph size. Found while measuring R3-0; after a scan of graph_mem it took 190 s instead of 4.56 s. A small PR right after R3-1 (answer 30).
- The `FactKeywordsJob` overlap with a scheduled run (`perform_now` skips `limits_concurrency`, so the step can ask the LLM about the same pending facts twice): a database advisory lock in `FactKeywordsJob#perform`, in R3-3.

## Management UI
- UI-8 polish still open and unscheduled: a command palette, saved searches, and dark mode (the light/dark theme switch). See `docs/plans/done/ui-dashboard-plan.md` §6 UI-8 and §7.
- About 57 `graph.css` classes look unused (`graph-btn*`, `graph-modal*`, `graph-nav*`, `obs-card*`, `search-form__*`, `search-results-*`, `node-action-menu*`, `ctx-*` and others), left in place when the `dm-*` rules were removed in 1.99.0. Verify each by hand (views, helpers, Stimulus controllers, classes built from strings), then remove.
- The JSON endpoints `GET /data_exchange/duplicate_relations` and `DELETE /data_exchange/delete_duplicate_relations` have no UI caller left (nothing in `app/views` or `app/javascript`), only `spec/requests/data_exchange_spec.rb`; System › Background jobs has "Repair relation duplicates". Decide whether to remove them with their specs.

## Background jobs
- Compaction phase totals (from the realtime progress TODO): the progress total counts the entities once per entity phase, so if `relationship_discovery` visits a different set than the entity count read at the start, the bar can jump. Cosmetic.
- A retention policy for old `OperationProgress` rows (completed exports, imports, scans, runs), with a cleanup job. Needs Steve's per-type policy first (what to keep and for how long).

## Documentation
- User docs on the progress semantics: the operation stream (`OperationProgressChannel`), what the counters and totals mean per operation type, and the fixed denominator. Today only the code and its specs describe them.
