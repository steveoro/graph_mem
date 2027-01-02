# Done plans

Design records and step lists for work that has shipped. They are kept for their decisions and
rationale; the code, the specs and `CHANGELOG.md` are the source of truth for what was built. File:line
references inside them point at the commits they were written from and are not kept up to date.

Active plans and the backlog live in [`docs/plans/`](../).

| File | What it records | Shipped |
|---|---|---|
| [`mcp-update-plan.md`](mcp-update-plan.md) | MCP hardening and the move from fast-mcp to the official `mcp` gem; the `D-nn` decisions other plans and code comments cite | 1.54.0–1.55.2 |
| [`agent-rules-plan.md`](agent-rules-plan.md) | Agent-facing text: rules, skill, prompts, tool descriptions, server instructions (AR-D4 done in 1.99.0; AR-E and AR-F dropped as stale, the adoption eval in `auto-adoption-tests.md` replaced them) | 1.53.0 |
| [`claude-mcp-client-check.md`](claude-mcp-client-check.md) | The manual Claude Code client check that `script/mcp_compat/claude_client_check.rb` automates | 1.54.1–1.55.0 |
| [`ui-dashboard-plan.md`](ui-dashboard-plan.md) | The operator UI master plan: sections, roles, guardrails, change sets, release order | 1.53.0–1.73.0 |
| [`ui-1-plan.md`](ui-1-plan.md) | UI-1: app shell, design system, guest role, CSP enforced | 1.56.0 |
| [`ui-4a-plan.md`](ui-4a-plan.md) | UI-4a: change sets, merge snapshots, undo | 1.57.0 |
| [`ui-5-plan.md`](ui-5-plan.md) | UI-5: Review & Fix | 1.58.0 |
| [`ui-2-plan.md`](ui-2-plan.md) | UI-2: editable MCP allowlists, `bin/up` LAN detection, Home | 1.58.3, 1.59.0 |
| [`ui-3-plan.md`](ui-3-plan.md) | UI-3: Search | 1.60.0 |
| [`ui-4b-plan.md`](ui-4b-plan.md) | UI-4b: Explore | 1.61.0 |
| [`ui-6-plan.md`](ui-6-plan.md) | UI-6: Projects & Data | 1.62.0 |
| [`ui-7-plan.md`](ui-7-plan.md) | UI-7: System | 1.63.0 |
| [`mcp-sdk-1.8.2-plan.md`](mcp-sdk-1.8.2-plan.md) | `mcp` 1.8.2, CORS from the allowlist, scan hardening | 1.58.1–1.58.3 |
| [`fact-supersede-plan.md`](fact-supersede-plan.md) | Fact supersede | 1.64.0 |
| [`d6-cleanup-plan.md`](d6-cleanup-plan.md) | D-6 transition-shim removal and the MCP audit actor | 1.65.0 |
| [`f3-scan-chunking-plan.md`](f3-scan-chunking-plan.md) | Project scan input split to fit the context window | 1.66.0 |
| [`agent-cli-backend-plan.md`](agent-cli-backend-plan.md) | The opt-in agent-CLI LLM backend: router, anonymizer, cloud gate, host bridge | 1.67.0–1.71.0 |
| [`mcp-sdk-1.9.0-plan.md`](mcp-sdk-1.9.0-plan.md) | `mcp` 1.9.0, tool titles, the query cap | 1.72.0 |
| [`f3b-scan-profiling-plan.md`](f3b-scan-profiling-plan.md) | Scan profiling and tuning | 1.73.0 |
| [`f2a-scheduled-run-design.md`](f2a-scheduled-run-design.md) | Run every scheduled job now | 1.81.0 |
| [`f2b-same-fact-design.md`](f2b-same-fact-design.md) | The same-fact ladder | 1.82.0 |
| [`f2c-llm-keywords-design.md`](f2c-llm-keywords-design.md) | LLM words for facts that name no entity | 1.83.0 |
| [`cleanup-live-jobs-plan.md`](cleanup-live-jobs-plan.md) | Live Background jobs page, step progress bar, F2c minors | 1.84.0 |
| [`review-queue-noise-plan.md`](review-queue-noise-plan.md) | A quieter Review queue: evidence rules, `still_qualifies`, the per-run cap | 1.85.0 |
| [`catch-up-and-lifecycle-plan.md`](catch-up-and-lifecycle-plan.md) | Scheduled-run catch-up after boot, Repair for `lifecycle_corruption` | 1.86.0 |
| [`mcp-sdk-1.10.0-plan.md`](mcp-sdk-1.10.0-plan.md) | `mcp` 1.10.0, compat baseline on the reference servers v2.4.0 | 1.86.1 |
| [`review-refresh-and-orphan-apply-plan.md`](review-refresh-and-orphan-apply-plan.md) | Review queue refresh after actions, live policy runs, orphan default parent | 1.86.2 |
| [`mcp-apps-plan.md`](mcp-apps-plan.md) | MCP Apps views: the generic resource layer, the Apps capability, Graph and Search modes | 1.87.0–1.89.0 |
| [`auto-adoption-plan.md`](auto-adoption-plan.md) | Agents reach for graph_mem in other repos: server instructions, skill trigger, user rule, hook, print-only installer; Skills over MCP behind a setting | 1.90.0–1.91.0 |
| [`auto-adoption-tests.md`](auto-adoption-tests.md) | The decision tests for the plan above, the eval scripts, and the result (the instructions alone suffice) | closed with 1.92.0 |
| [`contradiction-auto-resolve-plan.md`](contradiction-auto-resolve-plan.md) | Value changes and value-flip contradictions resolved on their own: the value-change pairing, the auto-resolve policy, the false-merge guards | 1.92.0 |
| [`part-of-membership-plan.md`](part-of-membership-plan.md) | Every `part_of` writer keeps an entity's project in step: entity delete, merge, relation repair, scans, imports, rake tasks, dream state, the integrity sweep, and the spec suite's drift guard | 1.93.1–1.93.2 |
| [`mcp-sdk-1.11.0-plan.md`](mcp-sdk-1.11.0-plan.md) | `mcp` 1.11.0 (the `resources/read` uri check and ids beyond 128 bits), compat baseline on the reference servers v2.5.0 | 1.93.4 |
| [`sql-exchange-plan.md`](sql-exchange-plan.md) | graph_mem-sql: a self-contained SQL script that syncs a project between machines (export, validated import in one transaction, follow-up job, Projects › Exports and Imports, the sync endpoint's `format`), with its "As built" | 1.94.0 |
| [`first-run-setup-plan.md`](first-run-setup-plan.md) | First-run setup: a fresh clone boots without a shared master key or a hand-made `database.yml` | 1.95.0 |
| [`review-guidance-and-fact-placement-plan.md`](review-guidance-and-fact-placement-plan.md) | Review guidance and fact placement: a caption under each Review button, the guard hint, words-unrelated pairs skipped, where agents put source facts, with its "As built" and "Checked (2026-12-15)" notes | 1.96.1 |
| [`relation-lifecycle-plan.md`](relation-lifecycle-plan.md) | Dream State R2: a lifecycle for relations (ended, dated, linked to their replacement), over MCP, REST and the operator UI, graph_mem-sql v2, the `relation_review` apply and its policy, write provenance, with its "As built" notes | 1.97.0 |
| [`mariadb-vector-search-plan.md`](mariadb-vector-search-plan.md) | MariaDB vector search: zero-vector guards and the bench (A, B), the exact search's binary literal and the recall check, with the ANN path deferred (C), no vector on default loads (E), `suggest_merges` batches, budget and `ann` mode (D), per-channel search weights (G), FULLTEXT channels for names (H) and facts (I), with its "As built" notes and "Deferred" list | 1.93.5, 1.98.0 |
| [`agent-cli-followups-plan.md`](agent-cli-followups-plan.md) | Agent-CLI follow-ups: the feature-locked gate, every chain entry tried, the Projects › Cloud switch, the host setup script, with its "As built" | 1.98.0 (#223), then #226 and #227 |
| [`relation-discovery-plan.md`](relation-discovery-plan.md) | Dream State R3, relations from mentions: compaction in time slices (R3-0), a scan that leaves knowledge alone and refreshes stale keyword paths (R3-1), counting and learning the verbs with learned relation types (R3-2), writing the edges and suspending verbs by their reverts (R3-3a), the idle trigger that replaced the night schedule (R3-3b), with its answers 1-33 and "As built (R3-3b)" | 1.99.0 |
| [`knowledge-consolidation-plan.md`](knowledge-consolidation-plan.md) | Dream State R4, knowledge consolidation: the measuring runs (R4-0), topic labels on facts and entities from one shared vocabulary (R4-1a, R4-1b), labels in exports (R4-1c), pairing by a shared theme and "fixed by" links (R4-2), retrieval by topic with summaries (R4-3a), labels on write and label aliases (R4-3b, R4-3d), the agent wording and its adoption-eval check (R4-3c), with its answers | 1.101.0–1.102.0 |
| [`ranking-undo-and-ui-plan.md`](ranking-undo-and-ui-plan.md) | Undo for a deleted entity, retention for progress rows, the newest fact first, daily read counts per entity, dark mode, saved searches and the command palette | 1.103.0, 1.104.0 |
| [`changed-paths-and-schema-summary-plan.md`](changed-paths-and-schema-summary-plan.md) | Changed-paths notes and a Rails schema summary: both tracks closed by measurement, nothing built | closed 2026-12-26, no release |
| [`entity_search_improvements.md`](entity_search_improvements.md) | The old design of the entity search behind the removed `SearchEntitiesTool` (tokens, fields, relevance scoring); the `search` tool replaced it | tool removed in 1.55.0 |
| [`realtime_operation_progress_todo.md`](realtime_operation_progress_todo.md) | The checklist for live operation progress (`OperationProgress`, `OperationProgressChannel`, the Stimulus subscriber), with a note on each item; three items carried to the backlog | 1.84.0 and earlier |

Removed as noise (still in git history): the chores D-1–D-3 step list (1.55.3) and the F2a, F2b and F2c
task-by-task implementation plans (their designs above keep the decisions).
