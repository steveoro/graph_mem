# Real-Time Operation Progress TODO

Retired in 1.99.0: its three open items were carried to `docs/plans/ideas/further_development_ideas.md`. This checklist tracked the implementation across separate runs; keep completed items checked and record failures/blockers beside the relevant item.

## Run 1 — persistence and transport

- [x] Add `OperationProgress` persistence with immutable operation ID, baseline total, counters, lifecycle state, and error fields.
- [x] Add compaction-run association and operation ID to compaction status snapshots.
- [x] Add shared ActionCable broadcaster and `OperationProgressChannel`.
- [x] Add Stimulus subscriber that updates every matching operation target on the page.
- [x] Apply the two operation-progress migrations in the current test database; repeat for development/staging/production deployment databases.
- [x] Confirm production Solid Cable delivery for job-originated broadcasts.

## Run 2 — operation instrumentation

- [x] Instrument export while preserving the existing export channel contract.
- [x] Instrument synchronous import execution with a flattened import-node baseline.
- [x] Instrument garbage collection phases with precomputed diagnostic totals.
- [x] Instrument compaction entity batches and phase lifecycle events.
- [ ] Refine compaction phase totals if relationship discovery uses a traversal set different from the initial entity count. *Open, carried to `further_development_ideas.md` (cosmetic: the bar can jump).*
- [x] Pass operation IDs through import review/execution navigation if progress must be visible before the final report page. *Stale: the JSON import review was retired in 1.94.0; Projects › Imports takes SQL scripts only.*

## Run 3 — UI and compatibility

- [x] Add live progress targets to the compactor, garbage collector, and import report cards.
- [x] Add a reusable styled partial/component instead of duplicated HAML markup if the visual design is finalized. (1.84.0: `system/jobs/_progress`, Background jobs cards only)
- [x] Add live export progress target to the maintenance page and wire the async response operation ID into it. *Done differently: the Projects › Exports detail page follows a running export over `OperationProgressChannel`.*
- [x] Add reconnect/fallback snapshot endpoint if Turbo navigation exposes stale operation markup. (1.84.0: Background jobs polls `GET /system/jobs/cards`)
- [x] Add authorization and validation rules for operation IDs if channels become externally reachable. *Done: the cable connection requires an operator session (`ApplicationCable::Connection`), and the channel rejects unknown ids (`spec/channels/operation_progress_channel_spec.rb`).*

## Run 4 — verification and cleanup

- [x] Add model specs for monotonic current/total values, completion, and snapshot serialization; add pause/failure coverage in the next verification pass.
- [x] Add tracker/strategy specs proving deletion does not reduce a captured denominator. *Mostly done: `spec/models/operation_progress_spec.rb` (total never regresses) and `spec/services/compaction_runner_spec.rb` (fixed overall denominator) cover it.*
- [x] Add channel/broadcaster specs for operation-ID stream names and initial snapshots.
- [x] Update existing export specs to assert persisted operation lifecycle in addition to legacy broadcasts. *Done: `spec/jobs/export_job_spec.rb`.*
- [x] Run focused Rails specs, request specs, RuboCop, syntax checks, and `git diff --check`; full-suite verification remains for the next run.
- [ ] Decide retention policy and add cleanup for old completed operation rows. *Open, carried to `further_development_ideas.md` (needs Steve's per-type policy first).*
- [ ] Update user-facing documentation with operation stream and progress counter semantics. *Open, carried to `further_development_ideas.md`.*

## Run 5 — SolidCable production troubleshooting

- [x] Diagnose real-time updates not working in a local production container (page refresh shows correct counts, but no live UI updates).
- [x] Fix missing `ActionCable.server` mount in `config/routes.rb` (WebSocket endpoint `/cable` was not exposed).
- [x] Verify `db:prepare` + `db:support:initialize` correctly create the `solid_cable_messages` table in `storage/production_cable.sqlite3`.
- [x] Rebuild the production Docker image and restart the container to pick up the route change.
- [x] Verify live updates by starting a compaction/export/import and watching the dashboard progress target update without refreshes.
- [x] If running the container on plain HTTP (`http://localhost:3030`), set `-e RAILS_FORCE_SSL=false` so the WebSocket handshake is not redirected to HTTPS.
