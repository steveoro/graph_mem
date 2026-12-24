# Changelog

All notable changes to GraphMem will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.104.0] - 2026-12-24

**Dark mode, saved searches and a command palette** ([plan](docs/plans/done/ranking-undo-and-ui-plan.md)). The operator pages follow the system's light or dark setting, a search can be kept under a name, and Ctrl+K goes to any page, saved search or entity. This is the last release of that plan. The MCP tools, their schemas and the agent texts are unchanged.

**Upgrade.**
- Rebuild and restart with `bin/up --build`. There is one migration, a new table (`saved_searches`), which the container runs at boot (`db:prepare`).
- Nothing to copy for the agents: in the skill only the version changed.
- On a computer set to dark, the pages are dark from now on. To keep them light, choose **Light** at the bottom of the sidebar, once per browser.
- The pages need a browser that knows the CSS function `light-dark()`: Chrome or Edge 123, Firefox 120, Safari 17.5 (spring 2024) or newer.
- An SQL export made on this version needs it on the target machine too, so upgrade that one first. Exports made before (v2, v3) still import.

### Added
- **Dark mode.** The operator pages follow the system's light or dark setting, and a switch at the bottom of the sidebar (System, Light, Dark) keeps one of them in this browser. Explore's canvas follows too. Each color token holds both values (`light-dark()` in `app/assets/tailwind/application.css`), and a spec holds every text and surface pair to a contrast of 4.5:1. The MCP Apps views keep the host's theme, and Mission Control and the API docs their own. See [the app shell](docs/guides/ui-guide.md#the-app-shell).
- **Saved searches.** **Save this search** on the Search page keeps the query, mode and filters under a name (`SavedSearch`, table `saved_searches`, at most 50), with rename and delete. They are listed there, on Home and in the command palette. A guest can open them and change none.
- **Command palette** (Ctrl+K, or ⌘K): one field to go to a page of the sidebar, a saved search, or an entity by name, alias or id. It only opens pages. Entities come from the Search page's own endpoint, now also as JSON (`GET /search.json`), with the same limits for a guest.

### Changed
- **Explore's nodes have darker fills in the light theme**, so their labels can be read: white on light blue or orange was about 2:1. Projects are still orange, tasks blue and issues red.
- Placeholders in the fields are darker (3.1:1 before), and progress bars have the app's blue instead of the browser's green.
- `bundle update`: net-ssh 8.3.1.

### Removed
- `app/assets/stylesheets/graph.css`: 58 of its 78 classes were used nowhere. The canvas's menus and tooltip moved to `explore.css`, and their colors are tokens.

## [1.103.0] - 2026-12-24

**A deleted entity can be undone, the newest fact comes first, and graph_mem counts what agents read** ([plan](docs/plans/done/ranking-undo-and-ui-plan.md)). Undo now covers the one common change it left out. Wherever facts are ranked, the newer of two that rank the same comes first, and so does the newer of two about the same thing. The entity panel shows how often agents opened an entity; nothing ranks by that. The MCP tools, their schemas and the agent texts are unchanged.

**Upgrade.**
- Rebuild and restart with `bin/up --build`. There is one migration, a new table (`entity_reads`), which the container runs at boot (`db:prepare`).
- Nothing to copy for the agents: in the skill only the version changed.
- Undo for a deleted entity covers deletes made from this version on.
- The first daily garbage collection deletes the progress rows that finished more than 90 days ago (failed ones, 180). To keep them, set "Progress rows retention (days)" to 0 before it runs (System › Settings › Telemetry & retention).
- An SQL export made on this version needs it on the target machine too, so upgrade that one first. Exports made before (v2, v3) still import.

### Added
- **Undo for a deleted entity** (`ChangeSetUndo::EntityRestore`, `EntityDeleteSnapshot`), for 30 days, wherever Undo is offered: after a delete from an agent, REST, a review row or the data exchange. The entity comes back with its facts, relations, children, topic labels and "fixed by" links, all with their ids. If its name was taken since, a child was moved, or a relation's other end is gone, nothing changes and the message says why. A project comes back with Cloud off. Deletes from before this release still can't be undone, and neither can one fact deleted for good.
- **Setting "Progress rows retention (days)"** (`operation_progress_retention_days`, default 90): the daily garbage collection deletes what finished scans, imports, exports and scheduled runs reported, failed ones after twice as long. The last row of each kind and project always stays; 0 keeps them all.
- **How often agents read an entity** (`EntityRead`, table `entity_reads`): one row per entity and day, with how many `search` calls listed it and how many calls asked for it by id or name (`get_entities`, `traverse_graph`'s start, `find_shortest_path`'s ends). No client, query or text is stored, the operator's pages and REST don't count, and the write can't fail or delay a call. The entity panel shows "Opened by agents: 12 times in 90 days"; nothing ranks by it. Kept 400 days. See [which entities agents read](docs/operator/telemetry.md#which-entities-agents-read).
- The data exchange's `delete_node` is recorded as a change set (`maintenance.delete_node`).

### Fixed
- **Two changes that touch the same record can be undone one after the other**, the latest first. The undo of the earlier one was refused as "changed since", although the later one had been undone.
- **Undoing a change with many relations takes seconds less:** trust scores are recomputed once per entity instead of once per relation (a synthetic entity with 210 facts and 121 relations: 1.6 seconds instead of 16.5).
- **An operator who undoes a delete doesn't confirm the source facts that come back:** a fact an agent marked stays propose-only.
- **One fact the anonymizer refuses no longer keeps a topic without its summary** (`KnowledgeConsolidation::Summarizer`). A summary's prompt holds all the topic's facts, so a fact that quotes one of the anonymizer's masks had the whole prompt refused at every pass, and the topic stayed under "still to write". The prompt is now asked again without such facts; the next pass writes the missing summaries.
- **A work log is never superseded by "Auto-resolve value changes"** (`ReviewPolicies::AutoApplyContradiction`), whichever side of the pair it is on. No new row pairs one since 1.101.1, but a row queued before its fact was known as a work log was still applied. Only with knowledge consolidation on, as in the other checks.
- **`max_tokens` counts the commas between the items it packs** (`TokenBudget.fit`). A result of many short items could go slightly over the budget.
- **A migration writes `db/structure.sql` again with a recent MariaDB client** (`StructureDumpCleaner`). The 11.8.9 client puts a trigger's terminator on a line of its own, so the guard took every dump for one without the vector indexes and refused it.
- **Explore and the MCP graph view outline the node under the pointer.** The style used a selector Cytoscape doesn't have, so every node always had the border, in white, and hovering changed nothing.

### Changed
- **The newest fact first** (`ObservationRecency`), wherever facts are ranked: `get_entities` with a query, `include_ranked` or a limit, `traverse_graph`, `rank_observations`, `summarize`, Search's snippets, REST and the entity panel. Relevance, trust and confidence still decide first. Between equals the newer now comes first, where it was the older; and by relevance the newer of two facts about the same thing comes first when it matches almost as well. A read with a limit can therefore return the newer fact where it returned the older. `get_entities` with none of these lists facts by id, as before. See [the order of a fact list](docs/architecture.md#order-of-a-fact-list-appservicesobservation_ranking_servicerb-appservicesobservation_recencyrb).
- `bundle update`: nokogiri 1.19.8, nio4r 2.8.1, rspec-rails 8.1.1 and rack-mini-profiler 6.0.0 (development and tests only), sqlite3 2.11.0, puma 8.2.1, bootsnap 1.27.1, json 3.3.2, tailwindcss-rails 4.7.1, thruster 0.1.30, drb 2.3.2, rbs 4.4.0 and rdoc 8.2.0; no code change but a test setting (`executor_around_test_case` off: rspec-rails 8.1.1 would run every example with the query cache on).
- The docs name no fixed `mcp` version where the gem isn't pinned any more, and [docs/protocol_compat.md](docs/protocol_compat.md) says what `mcp` 1.14.0 changed.

## [1.102.0] - 2026-12-23

**Agents load a project's memory by topic, and label what they write** (Dream State R4-3, [plan](docs/plans/done/knowledge-consolidation-plan.md)). Where knowledge consolidation has labelled a project, `get_entities` and `search` load only the facts about the topic at hand, in one project or across all of them, and a long fact list comes with an outline of its topics. `graph_write` stores an agent's labels with a new fact, and the issues it fixes. The server instructions, the workflow prompts and the skill now tell agents to do both. The idle pass finds other names of a label itself, and stores only a cloud model's answers. A graph with no labels, kinds and links answers as before. The tool counts stay 12 / 9 / 22; the schemas and descriptions of `get_entities` and `search`, and `graph_write`'s schema, change in the `tools/list` snapshots (the readonly profile has no `graph_write`).

**Upgrade.**
- Rebuild and restart with `bin/up --build`. There is one migration, a new table (`topic_summaries`), which the container runs at boot (`db:prepare`).
- The skill's text changed: copy it again where it is installed ([docs/quick_setup.md](docs/quick_setup.md) §5; `bin/agent-install` prints the commands). Agents read the new server instructions at their next session.
- With knowledge consolidation on, the passes write a summary per topic of each entity with more than 20 facts, one LLM call each inside the pass's 60 calls, so the first round can take several passes. They also ask once about each new theme, at most one call per project and pass.
- The next pass, or an agent's first label, adds the 46 built-in aliases to the vocabulary: a theme the pass or an agent made with one of these names ("docker") becomes the alias, and its facts read as the label ("container"); one you decided on stays.
- If the `judge` chain names only `ollama` and the `consolidation` chain a cloud provider, the pass makes no more "fixed by" links: add a cloud provider to `judge`, or turn on "Let Ollama answer the consolidation pass".

### Added
- **`graph_write`: `topics`** on `create_observation` labels the fact, at most 2 aspects and 3 themes, by the pass's own rules: a known name, a variant or a near form is stored as the existing label (`topics_mapped`), any other name is a new theme, at most 2 per call. A topic that can't be stored is listed with its reason (`topics_dropped`) and the fact is written anyway. See [labels and fixes on write](docs/mcp_tools.md#labels-and-fixes-on-write).
- **`graph_write`: `fixes`**, up to 5 ids of the facts the new one resolves, in the same project or global: each gets a "fixed by" link (`fixes_linked`). A wrong id refuses the whole call. With knowledge consolidation off both fields are listed as dropped (`fixes_dropped`).
- **Label aliases:** 46 built-in names read as their label wherever one is named, "docs" as documentation, "auth" as authentication. On System › Background jobs › Topic vocabulary, **Add alias…** gives any theme or aspect another name, and each label shows its other names.
- **The consolidation pass finds aliases itself** (`KnowledgeConsolidation::Aliases`, R4-3d). It asks a cloud model once whether a new theme means the same topic as an existing label, one call per project after the labelling, and stores a yes as an alias. The digest names them and the Topic vocabulary page marks them; **Restore** takes one back for good.
- **`get_entities`: `topics` and `kinds`** load only the facts with one of these labels (their own or their entity's) or of these kinds. An entity with labels lists them in `topics`; one with more than 20 active facts has a `topic_outline`: the facts per label, the 15 biggest in full (with a summary once a pass wrote it, and over 40 facts a breakdown, an aspect by theme and a theme by aspect), the others by name and count. See [topic labels on read](docs/mcp_tools.md#topic-labels-on-read).
- **`search`: `topics`, `kinds` and `subtree_entity_id`** filter before ranking, in every project unless `project_id` is given. With no `query` they list the entities with the most matching facts first (`mode: "topics"`).
- **`search`: `list_topics`** finds the labels in use, by name or by meaning, or lists the most used (`mode: "topic_list"`).
- **`get_context`: `topics`**, the active project's ten most used aspects and themes, with their facts and entities; absent when it has none.
- **`kind`, `fixed_by` and `fixes` on returned facts**, when known: what kind of fact it is, which facts resolved an issue, and which issues a fix resolved.
- **Topic summaries** (`KnowledgeConsolidation::Summarizer`, table `topic_summaries`): the pass's new step, after the "fixed by" links. A summary is written again when its facts change, and deleted when fewer than 5 are left.
- **Setting "Load long entities outline-first over (facts)"** (`topic_outline_only_over`, 0 to 1000, default 0, off): above it, `get_entities` returns an entity's outline and only its unlabelled facts, until the agent asks for topics.

- **Adoption eval: the `topics` suite** (`script/adoption_eval/run_eval.sh --suite topics --server URL`): whether sessions load by topic, label what they write and link a fix to its issue, on a scratch graph that `topic_fixture.rb` builds, never on your own server. See [the topic tasks](docs/plans/done/auto-adoption-tests.md#8-the-topic-tasks-t5-and-t6-on-a-scratch-graph).

### Changed
- **The agent texts name topics.** The server instructions, the `orient`, `recall` and `persist` prompts, the skill and `get_context`'s `next_move` tell agents to load the topics a task needs, and to give a new rule the ones that fit. For a project with no labels nothing changes: the sentences apply only when topics are listed.
- The pass's last step also embeds the vocabulary's labels that have no cached vector, for the lookup.
- **A local model's answers aren't stored by the consolidation pass** unless "Let Ollama answer the consolidation pass" (`knowledge_consolidation_local_llm`, before "Label projects only Ollama may answer") is on. The pass skips `ollama` in the `consolidation` and `judge` chains, and what no cloud model answered waits for a later pass. A `judge` chain with no cloud provider leaves the "fixed by" links out, and the digest says so. A server with the setting on works as before.
- **A theme can be merged into an aspect** on the Topic vocabulary page. A theme in a pass's answer that reads as an aspect takes one of the fact's 2 aspects, or is dropped when both are given.
- graph_mem-sql v2 and v3 scripts accept a target at the new schema version. Summaries don't travel: they are derived, and the target's passes write their own.

### Fixed
- **One fact could hold up its project's labels and "fixed by" links for good:** a text that looks like one of the anonymizer's masks refuses its whole batch, at every pass. The batch is now split until that fact, or entity, is alone, and it is set aside after 3 passes.
- **Label counts per project were lost in a vocabulary with 9 or more variants**, since 1.101.1: the common theme limit for pairing then never applied, so facts were compared on a theme nearly all of them have.
- **Pending review rows about work logs are dismissed.** Since 1.101.1 no "Outdated by a fact" or contradiction row is made about a work log, but one queued before its facts had a kind stayed pending. With knowledge consolidation on, the no-shared-subject policy dismisses it too ("a work log is never outdated or contradicted"; `ReviewPolicies::WorkLogCheck`).
- **An answer packed under `max_tokens` could pass it by a few tokens:** the room kept for the closing `next_move` was a fixed 96 characters, and `search`'s hint had grown to 153. It is now the longest hint itself (`TokenBudget::WRAPPER_RESERVE`).

## [1.101.1] - 2026-12-22

**Facts are compared when they share a theme, a fix is linked to the issue it resolves, and labels travel in exports** (Dream State R4-1c and R4-2, [plan](docs/plans/done/knowledge-consolidation-plan.md)). With knowledge consolidation on, "Outdated by a fact" and contradiction checks no longer compare two facts about different topics; the judge is told what kind of facts it compares; and the idle pass records that an issue was fixed, instead of calling it outdated. A transfer used to leave behind the labels the operator and the agents gave, and the pass's labels of a project the target doesn't label: graph_mem-sql format v3 carries them, with the "fixed by" links. With knowledge consolidation off, pairing, the judge and the review policies are as in 1.101.0. No migration, and no MCP parameter, output or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged).

**Upgrade.**
- Rebuild and restart with `bin/up --build`. No migration, nothing to run.
- graph_mem-sql: exports are now v3, and **a v3 script needs this version on the target**: upgrade the target machine first, since an older graph_mem refuses it ("graph_mem-sql v3 is not known to this graph_mem (it reads v1, v2)"). v2 scripts (1.97.0 to 1.101.0) still import here as before, with no labels.
- With knowledge consolidation on, the next review policy run dismisses the pending "Outdated by a fact" and contradiction rows whose facts share no theme ("the facts share no theme"; Undo on System › Activity), and the next passes link the backlog of fixes, one `judge` call per 8 issues, inside the pass's 60 calls.
- New setting, nothing to change: **Common theme limit for pairing (%)** (`pairing_theme_max_percent`, 35) in System › Settings › Review policies.

### Added
- **Pairing by a shared theme** (R4-2, `TopicLabels::Pairing`). Two facts that both have themes of their own are checked against each other only when they share one, or are within 0.10 of each other; a fact with no theme is checked as before. It holds for "Outdated by a fact" candidates (a `replaces:` term or the operator's search still reaches across themes), contradictions (a `Key: value` change excepted), the pairs the stale scan hands to the judge, and auto-apply.
- **A limit on themes that are too common** (`pairing_theme_max_percent`, 35, 10 to 100, 100 is off): a theme on more than this share of a project's labelled facts doesn't count for pairing there. It stays on its facts. No limit under 20 labelled facts.
- **The judge knows the kinds and the shared labels** (`FactSupersede::JudgeHints`), sent as data under the cloud rule for labels, and has a fourth verdict, `resolves`, for a fix and an older issue: both facts stay active and no review row is written. For any other pair that answer leaves the candidate unjudged. A batch with no known kind and no shared label gets the prompt of 1.101.0, byte for byte.
- **"Fixed by" links from the idle pass** (`KnowledgeConsolidation::Resolutions`): after the labelling, each fix not checked yet is judged against its older issues, and `resolves` writes one `fact_resolutions` row in the pass's change set, so the pass's Undo removes it. A fix is checked once, until its text changes or it is relabelled. The digest counts the fixes linked and those still to check.
- **Format v3 carries topic labels** (`SqlExport::LabelRows`, staging tables `gm_stage_labels` and `gm_stage_label_assignments`): every label on an exported entity or fact, with its origin (`pass`, `operator`, `agent`) and time. A variant travels as its canonical label, an ignored label not at all, and a label given twice once, with its strongest origin. The labelling pass's state and the vocabulary's counts, statuses and decisions stay behind.
- **The import maps them onto the vocabulary here** (`v3/06_labels.sql`), by key and group, through variants. An unknown theme is added as a `counting` label; an unknown aspect, a label ignored here, and a pass label on a fact or an entity the pass here has already answered are skipped, each counted with its reason. On a label that sits here already the stronger origin keeps it (operator, agent, pass): a replaced row is listed with both origins and has a `delete` and a `create` audit row. For a script with labels, the vocabulary's seed is written and the label keys recomputed before the merge; a [hand run](docs/data_exchange.md#hand-runs) skips both steps.
- **"Fixed by" links** (`fact_resolutions`, staging table `gm_stage_fact_resolutions`) travel when both facts are in the export, and merge by the same rule.
- **Guards** for the staged labels, assignments and links: group, form, key and origin, keys that name no staged row, a link from a fact to itself, a `created_at` more than a day ahead.
- **Projects › Imports** names the new tables ("Topic labels", "Label assignments", "Fixed-by links") and their actions in the preview and the report when the script carries some; the script's `counts:` line gains `labels`, `label_assignments` and `fact_resolutions`.
- **`bin/parallel_specs`** runs the whole suite in parallel parts, each `rspec` process with its own test database: about 3 minutes instead of 8 on 16 cores. It exits 1 when a part fails, drops its databases at the end, and balances the parts by the times of the last run. CI still runs `bundle exec rspec`. See [docs/development.md](docs/development.md#the-suite-in-parallel-parts).

### Changed
- **Work logs are never outdated** (with knowledge consolidation on): an experience fact, or one the pass called a work log, is kept by the legacy guard (it was "context" before) and never makes a contradiction.
- **The no-shared-subject policy** also dismisses pending rows whose facts share no theme (`ReviewPolicies::ThemeCheck`), and runs with fact keywords off while knowledge consolidation is on.
- `KnowledgeConsolidationJob` takes the one cloud slot when the `consolidation` or the `judge` chain names a cloud provider.
- The export form's hint names topic labels and "fixed by" links.
- A new graph_mem-sql format version now also comes when a script starts carrying another table; `max_schema` moves in every version that still imports (v2 and v3), and `template_spec` checks both, with a digest of the released v1, v2 and v3 files.
- `SqlImport::Validator` reads staging table names with underscores; a table must still be one of the script's own format version.

### Documentation
- [docs/contradiction_detection.md](docs/contradiction_detection.md#pairing-by-a-shared-theme) (pairing by a shared theme, what the judge is told), [docs/dream_state.md](docs/dream_state.md#knowledge-consolidation) (the "fixed by" step), [docs/app_settings_reference.md](docs/app_settings_reference.md).
- [docs/data_exchange.md](docs/data_exchange.md) (format v3: what travels, the staging tables, the merge rules, the guards, the record, versions, hand runs, known limits), [docs/architecture.md](docs/architecture.md), [docs/guides/ui-guide.md](docs/guides/ui-guide.md) and [docs/troubleshooting.md](docs/troubleshooting.md).

## [1.101.0] - 2026-12-21

**Topic labels on facts and entities, switched off** (Dream State R4-1a and R4-1b, [plan](docs/plans/done/knowledge-consolidation-plan.md)). A new scheduled step, `KnowledgeConsolidationJob`, gives each fact of a project a kind and topic labels (aspects from a closed list of 16, themes from one shared vocabulary) and each member entity its aspects, through a new LLM task, `consolidation`. Labels sit in tables of their own beside the graph. The vocabulary grows by count (a theme used often enough across projects is adopted, a near spelling folded into it), the operator curates it on the new Topic vocabulary page, and Explore shows each entity's own and inherited labels, lets the operator add and remove them, and highlights or filters the graph by a label. Off until `knowledge_consolidation_enabled` is turned on. No MCP parameter, output or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged): agents read labels from R4-3. One migration, four settings, a chain and its two budgets.

**Upgrade.**
- Rebuild and restart with `bin/up --build`. There is one migration (from R4-1a), which the container runs at boot (`db:prepare`): it adds five tables (`topic_labels`, `topic_assignments`, `consolidation_facts`, `consolidation_entities`, `fact_resolutions`) and changes no graph table.
- The feature stays off until `knowledge_consolidation_enabled` (System › Settings › Feature flags) is switched on; with it off, nothing is asked and the new page and panel sections are empty.
- Restart the host bridge service after upgrading: its task list gains `consolidation`, and an old bridge refuses the task.
- `llm_chain_consolidation` (System › Settings › Summaries) defaults to `ollama`: set it like the judge's chain (`llm_chain_judge`) to label cloud-allowed projects with the same providers.
- graph_mem-sql: v2's `max_schema` moves to `20261221120000` (the new tables are no graph table, v2 carries no label), so a script exported on 1.100.2 still imports here.

### Added
- **The knowledge consolidation pass** (`KnowledgeConsolidation::Pass`, run by `KnowledgeConsolidationJob`, a stoppable step of the scheduled run after the keyword paths; development also at 4:30). One project at a time: fact batches of 20 grouped by entity (5 at a time for facts with an attempt behind them), then entity batches (aspects only, with up to 5 same-project neighbours as a hint). Scan and code-map facts, Project roots and global entities aren't labelled. An experience fact is a `work_log`; the fix side of an agent's or operator's "fixed by" link is a `fix`. The pass replaces only its own labels, stops on Stop, after 60 calls and after 3 batches with no usable answer, and never runs during a compaction run.
- **The topic vocabulary** (`topic_labels`): `TopicLabelSeed` writes 16 aspects and 32 seed themes at the start of each pass and never over an operator's decision; `TopicLabelMatch` maps an answer's theme by key (through variants), else by embedding within 0.05 of an adopted theme, else adds a `counting` learned label (at most 2 new ones per batch; a theme naming a project entity is dropped unless it is a seed).
- **The cloud rule for labels.** A project is labelled only when its prompts can reach a cloud entry (its Cloud switch on and the `consolidation` chain naming a cloud provider), unless `knowledge_consolidation_local_llm` is on; a skipped project is named in the pass's report. A cloud-capable prompt lists only seeds, its own project's labels and labels a cloud-allowed project used in its own words, never one holding a name the anonymizer would mask; a theme maps or folds there only onto such a label.
- **Undo and Relabel.** Each pass is one `dream.consolidation` change set (System › Activity, 30 days): its Undo removes the labels it wrote and restores those it replaced, skipping one removed or given again since. `bin/rails graph_mem:knowledge_consolidation:relabel ENTITY_ID=<id>` asks an entity and its facts again at the next pass (a Project root: the whole project), keeping the operator's and agents' labels. Counts go to an internal `knowledge_consolidation_run` report.
- **Settings:** `knowledge_consolidation_enabled` (off), `knowledge_consolidation_projects` (blank: all), `knowledge_consolidation_local_llm` (off) and `knowledge_consolidation_timeout` (420 seconds, 30-600, passed to the provider as the call's timeout) in Feature flags; `llm_chain_consolidation` (`ollama`) and its daily budgets (0, no limit) in Summaries.
- **The "fixed by" link's table** (`fact_resolutions`, issue fact → fix fact, `source` `pass`, `agent` or `operator`), with its rules, audit rows and Undo; nothing writes it until R4-2.
- **The vocabulary grows** (R4-1b, `TopicLabelCount`, the pass's last step, skipped after a Stop). Each label's uses, holders and projects are recounted without an audit row or a change set, a variant's with its canonical label's. A counting theme is adopted at 10 uses, 3 holders and 2 projects, unless it holds a name the anonymizer would mask in a project it is the own words of (the pass's or an agent's, never the operator's); two near counting themes (within 0.05) are counted together and the most used is adopted; a counting theme within 0.05 of an adopted one, and nearer to it than to the next by 0.03, is folded into it as a variant (only the label's row changes). A label the operator decided on is never folded. The pass's digest names the adoptions and folds.
- **The Topic vocabulary page** (System › Background jobs › Topic vocabulary, `/system/jobs/topic_labels`, operator only; `TopicLabelDecision`). The aspects with their counts, read-only; the themes by status, with **Rename…** (read through by every assignment at once; the old form stays as a variant, so an answer, a read or a lookup naming it lands on the renamed label; another label's name is refused with a Merge offer; renaming back swaps the two), **Merge into…** (same group only, never into its own variant; a merged label's variants read as the end of the chain), **Ignore** and **Restore** (a decided label, never folded again). No change set; no assignment is touched. A **Topic vocabulary** card counts the labels per group and status and shows the last count.
- **Inheritance** (R4-1b, `TopicLabels::Effective`): an entity carries its own labels and its `part_of` ancestors', each from the nearest carrier, computed on read down active `part_of` edges only (a cycle stops the walk); a fact carries its own and its entity's; variants fold, ignored labels drop.
- **Labels on Explore** (R4-1b). The entity panel lists the entity's own labels (with who gave them) and inherited ones (with where they come from), and each fact's own. The operator adds a label to the entity or to an active fact (a vocabulary name, found by key through variants, or a new theme, adopted at once as his), removes his own, and presses **Relabel** (the next pass asks again; only the pass's labels change). Each add or remove is an undoable `explore.topic_label` change set; an add over the pass's or an agent's label replaces that row in the same set, and its Undo puts it back. A guest reads the labels only. The toolbar's **Topic** select (labels in use, by group) highlights the entities carrying a label (solid ring: own; dashed: inherited; dotted: on a fact only) or, with **Filter**, keeps only them and their ancestors in the view.
- **`GET /api/v1/graph_data`** gains `topic` (a label's id or name, read as its canonical label; unknown or ignored is a 422) and `topic_mode` (`highlight`, the default, or `filter`): each node carrying the label gets `topic_match` (`own`, `inherited` or `facts`), and the body adds `topic` (`id`, `label`, `group`, `mode`, `matched`). Swagger updated.

### Changed
- **The Dream State card** shows the newest labelling pass's digest ("Last topic labels pass <time>: …", `KnowledgeConsolidationDigest`), with a link to System › Activity for its Undo (R4-1b).
- **The Projects page's Cloud line** and its confirm name topic labels beside summaries and judge calls ("Summaries, judge calls and topic labels: cloud."). Wording only: the gate is unchanged (R4-1b).
- `Llm::Router::TASKS` and `Llm::JsonShape::TASKS` gain `:consolidation` (one JSON object keyed by id); `ChangeSetUndo::AuditInverse` undoes `TopicAssignment` and `FactResolution` rows; the host bridge (`script/llm_bridge/bridge.py`) accepts the `consolidation` task.

### Documentation
- [docs/dream_state.md](docs/dream_state.md#knowledge-consolidation) (the pass, the cloud rule, the vocabulary and how it grows, the Topic vocabulary page, inheritance, Undo and Relabel, labels on Explore), [docs/guides/ui-guide.md](docs/guides/ui-guide.md) (the Topic vocabulary card and page, Explore's Topic select, the panel's labels), [docs/architecture.md](docs/architecture.md), [docs/app_settings_reference.md](docs/app_settings_reference.md), [docs/agent_cli_backends.md](docs/agent_cli_backends.md), [script/llm_bridge/README.md](script/llm_bridge/README.md) (the fourth task) and [docs/data_exchange.md](docs/data_exchange.md) (v2's `max_schema`).

### Dependencies
- `bundle update` (already on main): debug 1.13.3, kamal 2.13.0, net-ssh 8.3.0, net-imap 0.7.0, rubyzip 3.9.0, and patch-level gems (date 3.7.1, msgpack 1.8.8, uri 1.1.4; openssl 4.1.0 added as a dependency); no code change, and the MCP snapshots and handshakes are unchanged.

## [1.100.2] - 2026-12-16

**UI review polish.** A confirmed or suspended relation verb can be taken back with Ignore, Change… reads each direction by role with an example, every Review & Fix row shows its id (and the search finds it), and a "show in graph" link opens Explore on a fact or an entity wherever the UI names one. The `mcp` gem is 1.14.0. No MCP parameter, output or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged); no migration, no setting.

**Upgrade.**
- Rebuild and restart with `bin/up --build`. No migration, nothing to run.
- graph_mem-sql: the format and its `max_schema` are as in 1.100.0, so a script exported on 1.100.1 still imports here.

### Added
- **Ignore for a confirmed or suspended verb** (System › Background jobs › Relation vocabulary), when it isn't a seed verb: a seed verb keeps Suspend only (`RelationVerbDecision.ignore` answers `:seed_verb`). Dream state keeps counting it and writes no more edges for it. Its `relation_type` and `direction` are cleared: only confirmed and suspended rows carry a mapping, and `RelationTypeDecision.remove` refuses a learned type while any verb row maps to it, so a kept mapping would pin a type nothing applies. Nothing already written changes: the edges it wrote stay, and so does a learned type created for it (removable from Mappings once no verb maps to it). The confirm says so.
- **Review & Fix row ids.** Every suggestion shows its id (`#939`), small, muted and selectable (`ReviewHelper#review_row_id`): on its line (outside the open link), in the detail pane's meta line, on the row and group confirm cards (the ids a group card takes, then those it leaves out), on the "Done" line after an action and in Resolved. The search box finds a pending row by `#939` or `939`: that row first, then the rows whose text matches, as before.
- **"Show in graph" links** (`GraphLinksHelper`): `entity_graph_link(entity_or_id, name:, icon:)` opens Explore centred on the entity and its neighbours, `fact_graph_link(observation_or_id, entity:, text:)` also opens the entity's panel at the fact. They leave any Turbo Frame, and a gone entity or fact renders its text alone (nothing for an icon link), never an error; a list reads its ids in two queries (`graph_link_preload`). Used on Review & Fix (the fact cards of Outdated by a fact, contradictions, lifecycle repairs and relation reviews; the scan review kinds; a stale-memory row's entity and facts; each row line: its fact, else its anchor entity; Resolved), Find & supersede (the entity and the fact), Search's snippets, the audit log (a fact's row) and the Relation vocabulary (a candidate's example facts, Change…'s example, the last pass's edges and facts). System › Activity names no fact (a change set's summary is text), so it has none.
- **Explore opens at a fact** (`/explore?observation_id=41`): the fact's entity's neighbourhood, with the panel at the fact, on its page (`EntityPanel`'s `focus`; obsolete facts shown when it is one), marked and focused, which scrolls it into view (Turbo's frame autofocus: no JavaScript change). With an `entity_id`, only a fact of that entity counts. After loading, the URL keeps the entity only.

### Changed
- **Change… reads each direction by role**: "the fact's entity → the entity it names" and "the entity it names → the fact's entity", in both forms (one `_direction` partial), so the two choices differ even when both ends of the shape have the same class (knowledge → knowledge). The verb's type pair when it has only one ("Step → Service"), else its shape, stays as a hint, and one of its example facts under Direction names the fact's entity and the entity it names (`RelationDiscoveryRun.example_for`, from the newest finished run's candidate edges).
- **An ignored verb has Change…** (it was read-only): it is confirmed with the new mapping, stamped, and its `resumed_at` set now, so the edges and removals of its earlier mapping don't count against it (as after Resume). Change… on a confirmed or suspended verb is as before.
- Every ad-hoc link to `explore_path(entity_id:)` uses the helper (Search's and the entity panel's Open in Explore, the audit log, Graph stats, the Relation vocabulary's unmapped examples and sweep report, an SQL import's rows), so a gone entity is plain text there instead of a link into Explore.

### Documentation
- The [UI guide](docs/guides/ui-guide.md) (Search, Explore's show in graph, Review & Fix's row ids and links, Find & supersede, the audit log, the Relation vocabulary's Ignore and Change…) and [docs/dream_state.md](docs/dream_state.md#relation-vocabulary-card).

### Dependencies
- `bundle update`: `mcp` 1.13.1 → 1.14.0, and the Gemfile no longer pins `mcp` (it was an exact pin), `dry-schema` or `addressable`. Also bigdecimal 4.1.4, bootsnap 1.27.0, crass 1.0.10, date 3.7.0, erb 6.1.0, json 3.3.1, net-imap 0.6.9, rbs 4.3.0, reline 0.8.0, selenium-webdriver 4.55.0, thruster 0.1.29 and a few more; no code change, and the MCP snapshots and handshakes are unchanged.

## [1.100.1] - 2026-12-15

**Housekeeping.** A resumed `tree_walk` no longer skips entities after an auto-merge, the adoption eval's Claude Code sessions can't write to graph_mem any more, and `bin/agent-install` prints the shared `~/.agents/skills` layout and a Devin section. No MCP parameter, output or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged); no migration, no setting.

**Upgrade.**
- Rebuild and restart with `bin/up --build`. No migration, nothing to run.
- A compaction run left in `tree_walk` whose cursor entity is gone (merged away before this release, or deleted) starts that phase over once: it repeats entities, never skips one.
- graph_mem-sql: the format and its `max_schema` are as in 1.100.0, so a script exported on 1.100.0 still imports here.
- Optional: move the skills to the shared layout with `bin/agent-install` ([docs/quick_setup.md](docs/quick_setup.md) §5). The skill's text is unchanged.

### Fixed
- **A resumed `tree_walk` never skips an entity after a merge.** `DreamStateCompactor#cursor_start_index` resumes a phase after `cursor_entity_id`, and when that entity was gone it fell back to the first id above it, which assumes a list in id order. `tree_walk`'s list is breadth-first, and it is the phase that auto-merges, so after a merge removed the cursor entity the next batch could start anywhere (a new spec's walk skipped four of the five entities left after the merge). Now, after an auto-merge in a phase whose list isn't in id order, the compactor builds the list again, moves the cursor to the entity just before the first one the phase hasn't processed (a merged entity's children move under the survivor, which can come earlier in the list) or clears it when that one opens the list, and ends the batch. That repeats the entities processed after the moved children's new place, once per merge; auto-merges are rare, and bounding the repeats is an open idea. A cursor entity missing when a batch starts (deleted between batches) starts such a phase over. `orphans` and `relationship_discovery`, whose lists are in id order (`CompactionTraversal::ID_SORTED_PHASES`, checked by a spec against the lists), resume as before.
- **The adoption eval's write tools are denied for real.** `script/adoption_eval/run_eval.sh`'s Claude Code sessions passed `--allowedTools` with the read tools only, but that flag only adds permissions: a user-level allow rule such as `mcp__graph_mem__*` let `graph_write` through to the real server. The sessions now also pass `--disallowedTools` for `graph_write`, `graph_edit` and `graph_delete` (`WRITE_TOOLS`, next to `READ_TOOLS`); a deny rule beats any allow rule. The Cursor sessions already denied them.
- **`persist_attempts` counts every write-tool call** (`script/adoption_eval/summarize.rb`), denied or not, once per call id. It counted denials only, so a write that went through counted 0. Same column.

### Changed
- **`bin/agent-install`: the shared skills layout and a Devin section.** A shared step, printed before the host blocks, removes older copies and links the skills into `~/.agents/skills`, the one user-level skills folder, from this checkout, so a `git pull` updates them (`cp -r` where the checkout won't stay). Claude Code, which reads only `~/.claude/skills`, gets one link per skill there and the rule as a link to `docs/rules/graph_mem_user_rule.md`. Cursor reads the shared folder, so there is no `~/.cursor/skills` copy any more. The rule paste and both hooks are unchanged. The new `== Devin ==` block (`--devin`; the default prints Claude Code, Cursor, then Devin) copies the rule into `~/.codeium/windsurf/memories/global_rules.md` (the Devin CLI and Devin Desktop) and `~/.codeium/windsurf-next/memories/global_rules.md` (Devin Desktop Next) when the file is missing or empty, appended when it holds other rules, with no hook, and checks with `devin rules list` and `devin skills list`. Still print-only.

### Documentation
- The review guidance and fact placement plan (shipped 1.96.1) moves to [docs/plans/done/](docs/plans/done/review-guidance-and-fact-placement-plan.md), with a "Checked (2026-12-15)" section of counts, and the agent-CLI follow-ups plan (1.98.0) to [docs/plans/done/](docs/plans/done/agent-cli-followups-plan.md).
- [docs/protocol_compat.md](docs/protocol_compat.md#server-instructions-reach-the-model): graph_mem's server instructions reach the model in Claude Code and the Cursor CLI 2026.11.19, not in the Devin CLI 3000.17.16 (probes of 2026-12-15).
- [docs/dream_state.md](docs/dream_state.md#batch-processing-and-cursor) (the cursor when its entity is gone, and the repeats after an auto-merge), [docs/quick_setup.md](docs/quick_setup.md) §5, [docs/rules/README.md](docs/rules/README.md), the README, and [auto-adoption-tests.md](docs/plans/done/auto-adoption-tests.md) (`--disallowedTools` in the run command).

## [1.100.0] - 2026-12-09

**Three UI additions and one stats service.** Search opens an entity by its id, System › Activity filters its feed and every page has a "?" keyboard help (#239), and System › Graph stats shows what the graph holds, read from one stats service that the `get_graph_stats` tool, the REST stats endpoint and Background jobs' totals line share now (output unchanged). No MCP parameter, output or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged); no migration, no setting.

**Upgrade.**
- Rebuild and restart with `bin/up --build`. No migration, nothing to run.
- graph_mem-sql: the format and its `max_schema` are as in 1.99.0, so a script exported on 1.99.0 still imports here.

### Added
- **Search opens an entity id.** A query that is one number (`42`, `#42`) also shows that entity above the results as "Entity #42" and opens its panel beside them (page 1, any mode, the type, project and perspective filters ignored for the id); "No entity #42" says when there is none. The ordinary search still runs for the same text, so its rows and paging are exactly what they were, and `GraphSearch::Page` takes the opt-in (`id_lookup: true`) only from the Search page: Explore and its merge picker are unchanged. One primary-key lookup, no embedding call; guests get it too, and Home's quick search through `/search`.
- **System › Activity filters.** `kind`, `actor` (a family such as `mcp`, or one exact actor such as `compaction:12`) and `tool` params, a filter card in the Audit log's style, "N of M change sets", and page links that keep the filters (`ChangeSet.filtered`). No migration: the kind and actor filters use the existing indexes, and the tool filter scans the feed.
- **A "?" keyboard help on every page.** One dialog in the layout, rendered from the locale, with an "Everywhere" section and the page's own (Home, Search, Explore, Review); Esc or Close closes it and focus goes back. It ignores keys typed in a field and any modifier but Shift, and while it (or any modal) is open, Review's keys don't act on the page behind it. No other shortcut is new.
- **System › Graph stats** (`/system/stats`), operator only, after Background jobs in the sidebar and linked from Background jobs' totals line: the totals as chips, the fact status mix, the graph per project (entities, active facts, and the active relations touching it, which count in both projects for a cross-project relation, plus a Global row), the entity types, the relation types (active and ended), the most connected entities, the god nodes (an empty state says when there are none), the recently updated entities and the latest maintenance reports, every entity linked to Explore.

### Changed
- **One stats service.** `GraphStats` now sits behind the `get_graph_stats` tool, `GET /api/v1/maintenance/stats`, Background jobs' totals line and the new page: three copies of the same queries became one, with the output unchanged (an exact-JSON spec pins both answers). `GetGraphStatsTool::GOD_NODE_DEGREE_THRESHOLD` stays as an alias of `GraphStats::GOD_NODE_DEGREE_THRESHOLD`.
- Review's own "?" help (built in its Stimulus controller) is gone: its keys are now Review's section of the shared overlay.

## [1.99.0] - 2026-12-09

**Dream State R3: relations from mentions, and maintenance when the machine is idle.** The [R3 plan](docs/plans/done/relation-discovery-plan.md)'s train: compaction runs in time slices (R3-0 #230); a project scan leaves knowledge entities alone and refreshes the keyword paths it makes stale (R3-1 #233), and `tree_walk` stops querying once per entity (#235); every dream-state run counts the verbs its facts use to name the project's other entities and learns them, one confirmation per verb, with learned relation types (R3-2 #236); with **Write relation links** on, it writes the confirmed verbs' edges in one undoable change set and suspends a verb its reverts reject (R3-3a #237); and production's night schedule gives way to an idle trigger that starts the maintenance run after an idle hour, yields when someone comes back and resumes later (R3-3b). The housekeeping PR (#231), the `mcp` 1.13.1 bump (#234) and the LLM failure reasons (#229) ship in this release too. No MCP parameter, output or tool count changes (12 / 9 / 22); an agent sees only the plan's approved MCP entries: the new edges (`properties.source` `relation_discovery`), `relationship_proposal` rows with `rule: "mention"`, a `scan_project` that leaves them alone, and compaction that runs while it is away. Three migrations (R3-2's two, R3-3b's `activity_marks`).

**Upgrade.**
- Rebuild and restart with `bin/up --build`, never a plain `docker compose up`, which leaves the MCP host and IP allowlists empty. The container runs the migrations (`db:prepare`) at boot: two new tables (`relation_verbs`, `activity_marks`) and a `description` column on `relation_type_mappings`.
- **The night entries are gone.** Production's `config/recurring.yml` keeps the backups, garbage collection and the export cleanup; compaction and the other maintenance jobs now run as **Run all scheduled jobs now**, which starts by itself after an idle hour (Settings › Feature Flags: **Start the scheduled jobs when the machine is idle**, **Idle minutes before the scheduled jobs start**, **Minimum hours between two starts**). Nothing runs at 3:00 any more. If you turned **Start the scheduled jobs when the machine is idle** off, maintenance now runs only from the button: before 1.99.0 the night entries still ran with it off; from 1.99.0 only the backups, garbage collection and the export cleanup run by themselves.
- **Write relation links** (`relation_links_auto_apply`, Settings › Review policies) is off: nothing writes an edge until you turn it on.
- After the first maintenance run, confirm the candidate verbs it found on System › Background jobs › **Relation vocabulary** (the 48 seed verbs arrive confirmed with that run); only confirmed verbs write edges.
- graph_mem-sql: a v2 script exported on 1.98.0 still imports here; a script exported on 1.99.0 needs a target on 1.99.0 (upgrade the target first).
- The host bridge needs one restart, for its busy-profile wait (#229, under Changed): `systemctl --user restart llm-bridge`; no new gate run is needed. Nothing else in this release touches it.
- Docs: [docs/dream_state.md](docs/dream_state.md) (time slices, the mention rule, counting and learning the verbs, writing the edges, the idle trigger), [docs/architecture.md](docs/architecture.md), the [UI guide](docs/guides/ui-guide.md) (the Relation vocabulary page, the links digest, the scheduled run's idle trigger, the inbox line), the [app settings reference](docs/app_settings_reference.md), [docs/data_exchange.md](docs/data_exchange.md) (v2's `max_schema`).

**Dream State R3-0: compaction in time slices** (the first PR of the [R3 plan](docs/plans/done/relation-discovery-plan.md)'s train, for 1.99.0). A dream-state run took one Solid Queue job per entity of each phase: about 1,030 jobs a day on production's graph of 509 entities, and about two per entity as the graph grows. A job now runs batches for a slice of about 2 seconds, then enqueues one follow-up while work remains. Every batch is the unit of work a job ran before, under the same locks, so no lock or transaction lasts longer. No MCP parameter, output or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged); no setting, no migration.

**Dream State R3-1: a project scan leaves knowledge alone, and refreshes the keyword paths it makes stale** (the third PR of the R3 train, for 1.99.0). The source files are the truth for code, not for a task's history: a scan's validation no longer questions the manual facts and the relations of a Task, an Issue, a Step or another knowledge type, nor a usage relation into one. On a scanned copy of graph_mem's own project, 216 of the scan's 263 review rows were of that kind, and one more was a `delete_entity` on a factless Issue, which a scan no longer queues either: the same scan now queues 46 rows, all on code entities. After a scan that created entities, the project's older facts get fresh keyword paths, so a Step saying "Added SynthService …" mentions the new `SynthService`. No MCP parameter, output or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged); what changes for an agent is which `scan_review` rows `scan_project` queues (the plan's approved MCP entry 5). One new setting, no migration. The [R3 plan](docs/plans/done/relation-discovery-plan.md) records the kickoff measurements and Steve's answers 27-30.

**Dream State R3-2: counting and learning the verbs** (the fifth PR of the R3 train, for 1.99.0). Every dream-state run now reads how facts name the other entities of their project that nothing links them to ("Added SynthService …" on a Step is `add`, knowledge → code) and counts each verb per shape. A verb used often and consistently waits on the new **Relation vocabulary** page for one confirmation that says which relation it means; 48 seed verbs (Steve's answers 13 and 29) start confirmed. Counting writes no edge and queues no review row: R3-3 writes the edges of confirmed verbs. No MCP parameter, output or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged); what an agent can see is a learned relation type, accepted where an accepted type is (the plan's approved MCP entries 2 and 3). Three settings, two migrations, no graph table touched. On a scanned copy of graph_mem's own project, a run counted 193 qualifying uses (90 with a verb, 56 distinct verbs) in about 4 s for 606 entities; the seed covers 27% of the uses with a verb, and two verbs reach the bar (`test`, `part of`).

**Dream State R3-3a: writing the edges** (the sixth PR of the R3 train, for 1.99.0 with R3-3b, answer 32). With the new **Write relation links** setting on (off by default), each dream-state run writes the edges of the confirmed verbs it counted (SynthService `implements` SynthStep from "Added SynthService …") in one undoable change set, and corrects itself: an edge a person or an agent removes, or a run undone, keeps its pair unlinked for good and counts against its verb, which is suspended once 20% of its edges are removed. What an agent can see: the edges (`properties.source` `relation_discovery`), the `relationship_proposal` rows with `rule: "mention"`, and a `scan_project` that leaves those rows alone (the plan's approved MCP entries 1, 4 and entry 5's last clause). No MCP parameter, output or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged); three settings, no migration. On a scanned copy of graph_mem's own project, with the seed and `test` (as `tested_by`) confirmed, a run wrote 21 edges (15 `modifies`, 5 `implements`, 1 `tested_by`) from 82 counted uses and queued 2 exception rows; no cap and no write-time check stopped one. Undoing that run suppressed the 21 pairs and the next run wrote none; no verb was suspended, the most removed one (`refactor`, 9 of 9) being under the minimum of 10.

**Dream State R3-3b: maintenance runs when the machine is idle** (the seventh PR of the R3 train, with 1.99.0's release, answers 21 to 26 and 33). Production's night entries are gone (the 3:00 compaction and the 4:00-5:30 jobs; the host is off at night): **Run all scheduled jobs now** starts by itself after an idle hour, when nothing used graph_mem (an MCP tool call, a page of this app, a REST request), once per idle period and at least 6 hours after the last start. When someone comes back the run stops between steps, "Paused for activity", and resumes at its step after the next idle period; while no run has finished for 24 hours, 15 idle minutes are enough. A run you pause stays paused, and one you resume runs to its end. The only thing an agent can notice is the plan's approved MCP entry 6: a compaction that runs while it is away, not while it works. No MCP parameter, output or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged); one migration (`activity_marks`), two settings.

### Added
- **The idle trigger** (`ScheduledRunCatchUpJob`, the 1.86.0 boot catch-up evolved, production, every 5 minutes; item 8 of the [R3 plan](docs/plans/done/relation-discovery-plan.md)). It starts the scheduled run (trigger `idle`) when nothing used graph_mem for `scheduled_run_idle_minutes` (60), counted from the latest activity, Solid Queue's start or a wake from sleep, whichever is latest (a tick enqueued more than 15 minutes after the previous one is a wake, measured between the ticks' enqueue times so a tick busy workers perform late isn't one; a wake counts as a boot and is never activity), with no scheduled run started since that activity and none within `scheduled_run_min_gap_hours` (6) of the last start; compaction runs started from the card don't count (answer 24). Activity it started then makes it ask the run to stop between steps (`ScheduledRunJob.stop!(for_activity: true)`; compaction pauses through its own pause); the run says "Paused for activity at: <step>" and resumes at that step after the next idle period. While no scheduled run has completed for 24 hours, 15 idle minutes suffice. A run the operator paused is never resumed by itself and blocks new starts; the operator's Resume makes a run run to its end. A yielding run cut off by a shutdown is paused for activity; any other is resumed at once, as before. Its 20-minute boot grace stays, for starts, resumes and cut-off runs; a going run yields at once, even right after a boot or a wake. The Background jobs card says when the idle trigger started a run and when one is paused for activity ([docs/dream_state.md](docs/dream_state.md#when-it-runs-the-idle-trigger-r3-3b)).
- **Activity stamps** (`activity_marks`, `ActivityMark`): one row per source (`ui`, `api`) with the latest time a signed-in operator-UI page or an authenticated REST request came in, written by a `before_action` at most once a minute per process. The live polls (the Background jobs cards, the Review rail, a scan's progress over REST) don't stamp, nor does ActionCable. MCP tool calls count through `tool_invocations`, as before. The table also keeps the idle trigger's own two marks, its last tick (`starter`) and the last wake it detected (`wake`), which are never activity.
- Settings › Feature Flags: `scheduled_run_idle_minutes` (60, 15 to 720) and `scheduled_run_min_gap_hours` (6, 1 to 24); `scheduled_run_catch_up_enabled` is now **Start the scheduled jobs when the machine is idle** (on) ([docs/app_settings_reference.md](docs/app_settings_reference.md)).
- **Relation links** (`RelationLinkWriter`, in `RelationDiscoveryFinishJob` after the counting, outside the run's row lock, no network call). With `relation_links_auto_apply` on, one pass over the run's counted uses whose verb is confirmed in its shape writes one edge per pair, the mapping's way, with `properties: { source: "relation_discovery", verb:, shape:, observation_id:, run_id: }`, in one `dream.relation_links` change set (actor `compaction:<run id>`, audit undo) whose summary is the digest ("3 relation links: add 2, fix 1"). At write time it checks again (both entities and the fact still there, no edge between the two either way, the pair not suppressed; a verb mapped to `part_of` or `relates_to` is skipped, answer 31) and caps at 25 per verb and shape, 10 per named entity and `relation_links_per_run` (100) in all; the report counts each skip and cap. A pair whose facts give two different confirmed edges gets none, but one `relationship_proposal` row with `rule: "mention"`, keyed by the pair (`relation_link|<lower>|<higher>`), both mappings in `evidence.mappings` and offered first by the card's type list; Dangling retires it once any edge links the pair, `AutoApplyRelationships` never applies it, and a project scan leaves it alone.
- **Reverts** (`RelationLinkReverts`, every run, switch on or off). A rule edge of the last 90 days that is gone by an Undo of its run, or by a delete by a person or an agent (Remove, `graph_delete` `delete_relation`, REST `DELETE`, a person's `delete_relation` review row; an ended edge deleted later too), is a revert; an end never is, nor are graph_mem's own deletes (an entity delete or merge, a retype through review, a `relation_integrity` duplicate, the scan's and the policies' deletes), told apart by the delete's change set, its sibling audit rows and its reason ([dream_state.md](docs/dream_state.md#writing-the-edges-and-correcting-itself-r3-3a)). Each revert suppresses its pair for good (suppression source `reverted`) and refreshes the verb's `applied_count` and `reverted_count` (after its `resumed_at`); a confirmed verb is suspended at `relation_verb_max_revert_rate` (20%) with at least 10 applied, both inclusive.
- **The digest**: the Relation vocabulary page's **Last pass that wrote links (<time>)** list (the pass's edges still there, each with its verb, its two entities, its fact and **Remove**, a revert), the summary line on the Dream State card ("Last links written <time>: …"; a run that writes nothing leaves the older pass shown), and why a verb was suspended ("6 of 30 removed") on the page and Home.
- Settings › Review policies: `relation_links_auto_apply` (off), `relation_links_per_run` (100, 1 to 1000), `relation_verb_max_revert_rate` (20, 1 to 100), read uncached ([docs/app_settings_reference.md](docs/app_settings_reference.md)).
- **The mention rule, counting only** (`RelationshipDiscoveryStrategy::MentionLinks`, phase 5's third rule). For each fact naming another entity of the project, with a knowledge-type end and no relation between the two (active or ended, either direction), not one `part_of` chain, not a suppressed pair, a name-shaped term (not a single plain word) and not a removal fact, `MentionWording` reads the verb key before the name (fillers and lists skipped, base forms, a particle kept: `cause by`, `depend on`; a passive counts as its verb; another subject counts as `other_subject`; a negator before the name, such as `not`, `never`, `without`, `instead of` or a word ending in `n't`, counts as `negated`, never under the verb, so "Never touched SynthService" can't become an edge). Per (verb, shape) a run counts uses, pairs, holders, passive uses, the type pairs and three example facts, plus a count per failed check, into an internal `relation_discovery_run` report (not in `get_maintenance_reports`' enum), then into the new `relation_verbs` table right after the phase ends, by a job of its own (`RelationDiscoveryFinishJob`, enqueued once the phase's last batch commits) that runs outside the compaction run's row lock, so its embedding calls never make an agent's write wait; a failure there is logged and rolled back, and the run, already completed, isn't affected. `dream_state_status` is unchanged.
- **Verb candidates and suggestions** (`RelationVerbAdoption`, `RelationVerbSuggestion`). A verb whose main shape has 3 uses from 3 holders and 70% of its uses (`relation_verb_min_count`, `relation_verb_min_holders`, `relation_verb_min_consistency`, Settings › Review policies; bounds inclusive) becomes a candidate; one at least 0.85 similar to a confirmed verb of its shape is one from 3 uses and 2 holders. The suggested relation comes from embedding similarity of short role-word phrases ("add code", "fix an issue"; never a name or a fact, cached by model and text) against the confirmed verbs, then against one-sentence glosses of the types; without embeddings, the spelling-nearest type. The phrase frame was measured on `nomic-embed-text` before building: with the holder's role in it ("a work item added code") enable/disable reached 0.90; the verb with the mentioned role only keeps every antonym pair under 0.81.
- **The seed** (`RelationVerbSeed`): 48 confirmed `relation_verbs` rows, written at the end of the first run's counting (the page only reads, and says the seed comes with the next run until then): the build keys map to `implements`, the fix keys to `solves`, the cause keys to `caused_by`, the need keys to `depends_on`, and `refactor`, `update`, `touch`, `change` to **`modifies`**, the first learned type, created with its gloss.
- **Learned relation types** (`RelationVocabulary`). A new type is an accepted row of `relation_type_mappings` with its gloss in the new `description` column; `RelationVocabulary.types` (the code vocabulary plus these) is what the type mapping, the review applier (`apply_maintenance_review`), Explore's add-relation and type lists, the Relation vocabulary page and the review card's select accept. `graph_write`'s schema examples stay the code vocabulary. A new name is refused when it folds to a known type, to `part_of` or `relates_to` or a variant of either, or comes without a gloss.
- **The Relation vocabulary page** (System › Background jobs, the former unmapped relation types page): the verbs first (candidates with Confirm, Change… and Ignore; confirmed with Suspend and Change…; suspended with Resume; counting and ignored folded, read-only), then the unmapped types. Change… lists the types whose gloss is nearest first, or creates a new type, after which the unmapped types spelled near it are listed with **Map here**. No verb maps to `part_of` or `relates_to`, nor to a variant of either (answer 31): Confirm and Change… refuse them, Change… doesn't offer them, and no suggestion names them, so ownership stays with agents, scans and the orphan phase. The Background jobs card is renamed and counts the verbs to confirm and the suspended ones; Home's digest shows one line when a verb waits or was suspended. Operator only; nothing on the page writes an edge.
- **Knowledge entity types** (`discovery_knowledge_types`, Settings › Review policies, right after the dependency-like types; default `Task, Issue, PossibleSolution, Step, Feature, BestPractice, TaskList, Workflow, ProjectPlan, Error, Documentation`): comma-separated and matched as `dependency_like_types` is (`DiscoveryKnowledgeTypes` reuses its list handling): by canonical type, case-insensitively, so `bug` and `todo` count, and never a Project. Saved normalized, audited, read uncached. Blank: scan validation checks every entity, as before ([docs/app_settings_reference.md](docs/app_settings_reference.md)).
- **Why an LLM call failed, on the usage card and in the `[llm]` line.** A line whose outcome isn't `ok` now has `failure_class`, a code from a fixed list (`bridge_unreachable`, `bridge_busy`, `agent_cli_timeout`, `agent_cli_quota`, `provider_unavailable`, the refusal reasons, ...; anything else is `other`), never the error message. The **LLM usage** card (Settings › Summaries) counts them per day, task and provider: a non-zero Errors or Refused cell has an info button with the breakdown ("Bridge not reachable `bridge_unreachable` 2"), reachable by keyboard and read by screen readers. No migration; the counters live in the cache like the others (at most 5 increments per call, was 4). No MCP or REST change.

### Changed
- **Production's night entries are gone** (answer 21): `config/recurring.yml` keeps the backups at 13:00 and 17:00 GMT, garbage collection at 14:00 GMT, the hourly export cleanup and the idle trigger; compaction, the embedding backfill, the keyword paths, the stale scan, the review policies and the two clean-ups run only as steps of the scheduled run. Development's hourly entries stay.
- **The scheduled run's steps are `ScheduledRun::ORDER`** in every environment (answer 26), each behind its own setting, with its `config/recurring.yml` schedule shown while it has one; development's run gains the backup and garbage collection.
- **`FactKeywordsJob` takes a database advisory lock** (`GET_LOCK` without waiting, before any transaction; answer 23): the scheduled run's `perform_now` skips `limits_concurrency`, so the step and a queued run could compute the same pending facts, LLM words included. The run without the lock skips. It is the job's own lock, never a compaction lock nor taken inside one.
- **Review's inbox-zero line shows the last maintenance run** (answer 25): "Last maintenance run <when>, <done> of <total> steps done", from the latest completed scheduled run (a newer one running, or paused by the visit itself, doesn't hide it), instead of the next compaction time, which no longer exists.
- **A learned type's accepted row can't be removed while a verb maps to it** (R3-3a, carried over from #236's review): Remove on the Relation vocabulary page's Mappings says which type and to change the verb first.
- **graph_mem-sql v2's `max_schema` moves to `20261209120000`** (R3-2's two migrations and R3-3b's `activity_marks`, no graph table): a v2 script exported before still imports; one exported now needs a target on 1.99.0. A learned relation type travels as its plain type string; mappings, glosses and verbs don't travel ([docs/data_exchange.md](docs/data_exchange.md)).
- **To accept a relationship proposal**, `docs/dream_state.md` now says to apply its row (Review page or `apply_maintenance_review`) instead of creating the relation by hand.
- **Scan validation leaves knowledge entities alone** (`ProjectScanValidator::Scope`). An entity of a knowledge type gets no `scan_review` row for its manual facts (no `move_observation`, no `delete_observation`) and none for its relations; the facts an earlier scan wrote on it are checked as before, and so are code entities. No relation whose `properties.source` is `relation_discovery` is questioned, nor any usage relation into a knowledge entity, whatever its source (an agent's `SynthService implements SynthTask` too); a code-to-code usage relation whose target the scanned files no longer name is still queued. **Beyond the plan's approved MCP entry 5, confirmed by Steve on this PR:** a complete scan's missing-entity pass no longer queues `delete_entity` for a knowledge entity it didn't find, unless it has just obsoleted that entity's last scan-written facts, or an earlier scan wrote one of its active outgoing relations (on the copy, one such row, on a factless Issue). Documented in [architecture.md](docs/architecture.md) ("Project scans") and the skill's maintenance reference.
- **Fresh keyword paths after a scan** (`ProjectScanner::KeywordRefresh`). After its reconcile commits, a scan that created entities, or whose Rails code map added aliases, marks its project's other active facts' keyword paths pending and requests `FactKeywordsJob`; the facts the scan wrote keep the paths it computed. A dry run, or fact keywords turned off, marks nothing. Before, those facts kept their old paths until `graph_mem:fact_keywords:refresh`.
- **`DreamStateCompactionJob` loops over batches for `SLICE_SECONDS`** (2 by default; `DREAM_STATE_SLICE_SECONDS`, whole seconds, 0 to 30). Each batch is as before: the membership lock when its phase needs it (`orphans`, `tree_walk`), `run.with_lock`, one `DreamStateCompactor#process_batch!`, with the phase read afresh for each, so a run that moves into a membership phase mid-slice takes the lock from its next batch. The locks are released between batches, so a pause request (the MCP write valve, the operator's Pause, Stop on the scheduled run) still gets the run row after the batch under way, and a paused run ends the slice with no follow-up job. The preflight sweep, the retry after a busy membership lock, a failure marking the run failed, the review policies on completion and the progress broadcasts are unchanged, and the scheduled run still sees a live compaction job the same way. **Rollback without a code change:** `DREAM_STATE_SLICE_SECONDS=0` runs one batch per job, as before; `docker-compose.yml` now passes it and `DREAM_STATE_BATCH_SIZE` to the app with their defaults, so `.env` plus `bin/up` applies them, and a blank or non-numeric value means the default, not 0. Measured on the test database with a synthetic graph of 509 entities, 714 relations and 3,566 facts: a full run took 1,043 jobs before (and at slice 0) and 36 at the default slice, with the same 74 s of batch work, run inline; the jobs' own queue overhead, not measured there, is what the slice saves. Documented in [dream_state.md](docs/dream_state.md#batch-processing-and-cursor).
- **The host bridge waits briefly for a busy profile instead of answering `bridge_busy` at once.** A call that finds its profile's lock taken (a background judge call holding it, say) waits up to 10 s, as long as at least 5 s of its own timeout would be left for the run; the wait comes off the CLI's timeout, so wait plus run never exceeds what the app allowed. At most one call waits per profile (a second one still gets `bridge_busy` immediately), and the bridge's log line has a numeric `wait_ms`. Lockdown, gate and per-run checks are unchanged, and `bridge.py` is not part of the gate's wrapper digest, so **after updating, restart the bridge with `systemctl --user restart llm-bridge`; no new gate run is needed**. No app change.
- **The app's log survives `bin/up --build`.** The app service's log driver is now `${GRAPH_MEM_LOG_DRIVER:-json-file}` (with a `tag` option, the one option json-file and journald share); `bin/up` sets it to `journald` on a Linux host whose journald socket exists when the Docker daemon is that host's own engine (`docker info` answers with the host's name and isn't Docker Desktop), and keeps json-file elsewhere (macOS, Docker Desktop, a `DOCKER_HOST` or context on another machine, a Linux host without journald), or what you put in the environment or `.env`; an explicit value skips the daemon check, and `bin/up` gives the `docker info` query at most 10 s (plain bash, no `timeout(1)` needed). A json-file log is deleted with its container, so a rebuild used to wipe the `[llm]` lines. `bin/up --print` shows the choice. The database service is unchanged (a rebuild doesn't recreate it, and changing it would). New troubleshooting section: [Why did an LLM call fall back?](docs/troubleshooting.md#why-did-an-llm-call-fall-back). Rebuild with `bin/up --build` to apply it.
- **CI builds the stylesheet.** The rspec job runs `RAILS_ENV=test bin/rails tailwindcss:build` before the suite, so the system specs that measure layout run on CI instead of skipping (the Settings tooltip's placement example did). No app change.
- **Housekeeping** (the second PR of the R3 train, no behaviour change). A spec caps every tool description at 2,048 characters (the longest, `detect_contradictions`, is 1,484). The unused `dm-*` rules are removed from `graph.css` and the empty minitest `test/` skeleton is deleted. README's Environment Variables table and `.env.example` now list every variable `docker-compose.yml` reads (the dream-state pair, `GRAPH_MEM_LOG_DRIVER`, the MCP host and origin allowlists, the scan and bridge variables, the operator login), with a spec that keeps them in step. Docs: `docs/operator/embeddings.md` names the `search` tool, the README says where memories live, the old entity-search design and the realtime progress checklist moved to `docs/plans/done/`, and the ideas backlog was pruned. No MCP, REST or UI change (tool counts stay 12 / 9 / 22, the `tools/list` snapshots unchanged); no migration.
- **`tree_walk` builds its entity list from one relation query instead of one per entity** (`CompactionTraversal#tree_walk_ids`). `DreamStateCompactor` asks for the list on every batch, and a batch is one entity by default, so the per-entity queries made a run's query count grow with the square of the graph (190 s instead of 4.56 s after the R3-1 scan added 520 entities, answer 30 of the [R3 plan](docs/plans/done/relation-discovery-plan.md)). The child edges are now read once per build and grouped by parent in memory. The list is still rebuilt on every batch, so a phase still does N builds of O(N + E) work each, with a far smaller constant: about 0.2 s a build at 50,000 entities. The order is unchanged, entity for entity, so a running compaction's `cursor_entity_id` still points at the same entity; edges are read whatever their status, as before. On the scan copy (607 entities, 596 child edges) building the list took 381 ms in 596 queries before and 1.7 ms in 3 after (median of 5), the same 607 ids in the same order: a full `tree_walk` phase of one-entity batches spends about 1 s on it instead of about 231 s. Documented in [dream_state.md](docs/dream_state.md#phase-4-tree_walk).

### Dependencies
- `mcp` 1.12.0 → 1.13.1 (exact pin, #234).
- `bundle update` (R3-3b): action_text-trix 2.1.19 → 2.1.20, crass 1.0.8 → 1.0.9, drb 2.2.3 → 2.3.0, globalid 1.4.0 → 1.5.0, net-sftp 4.2.0 → 4.2.1, puma 8.1.4 → 8.2.0, rack-mini-profiler 5.0.0 → 5.0.1, tailwindcss-ruby 4.3.4 → 4.3.5, websocket-driver 0.9.1 → 0.9.2; no code change.

## [1.98.0] - 2026-12-04

**The MariaDB vector search train, and search ranking you can tune.** Six PRs of the [vector search plan](docs/plans/done/mariadb-vector-search-plan.md): the exact vector search is faster and loads no vector it doesn't read (C #218, E #220), `suggest_merges` scans in batches under a time budget with an optional index mode (D #222), the hybrid search's channels get a weight each (G #224), and two FULLTEXT channels, for entity names (H #225) and for facts (I), join the ranking, each off by default behind its own switch. With the defaults, search returns what 1.97.0 returned, in the same order (golden specs pin it); the index (ANN) search path was measured and deferred. Tool counts stay 12 / 9 / 22 and the `tools/list` snapshots are unchanged; the MCP-visible changes are the `matched_fields` labels `"fulltext"` and `"observation_fulltext"`, each only while its switch is on. One migration (I's index). The Agent-CLI follow-ups (#223), the host bridge's `bin/up` advice and docs (#226) and its working Check now button (#227) ship in this release too.

**Upgrade.**
- Rebuild and restart with `bin/up --build` (or `bin/up app` to only recreate), never a plain `docker compose up`, which leaves the MCP host and IP allowlists empty.
- Run the migration (the container runs `db:prepare` at boot): it adds a FULLTEXT index on the facts' text. InnoDB rebuilds the table to add it, VECTOR KEY included: about a second for a few thousand facts, about 30 s at 50,000 on a development machine.
- graph_mem-sql: a v2 script exported on 1.97.0 still imports here; a script exported on 1.98.0 needs a target on 1.98.0 (upgrade the target first).
- The two FULLTEXT switches (Settings › Search) are off. Before turning on FULLTEXT matching of facts for a large graph, check that the `memory_observations` table fits in InnoDB's buffer pool ([why](docs/app_settings_reference.md#fulltext-matching-of-facts)).
- After upgrading, run the agent-CLI host setup command once if you use the host bridge (below).

**Vector search, step 2: a faster exact search, and a recall check for the index** (PR C of the [MariaDB vector search plan](docs/plans/done/mariadb-vector-search-plan.md), for 1.98.0). Searches return what they returned in 1.97.0, in the same order, only faster; no MCP parameter, output or tool count changes (12 / 9 / 22), no setting, no migration. The index (ANN) search path the plan proposed was measured and is deferred (Steve, 2026-12-02): on a live graph the observation channel missed too much, and at today's sizes the exact search is fast enough.

**Vector search, step 4: entities and observations load without their vector** (PR E of the same plan, for 1.98.0). Every load of an entity or an observation used to carry its 768-d vector, 3 KB a row, which almost nothing read; now only the code that asks for it reads it. A pure performance change: no MCP parameter, output or tool count changes (12 / 9 / 22), and the REST API and the UI answer as before; no setting, no migration.

**Vector search, step 3: `suggest_merges` in batches, under a time budget, with an optional index mode** (PR D of the same plan, for 1.98.0). `suggest_merges` (the MCP tool and its REST copy) walks the embedded entities in id batches and stops when a time budget runs out (a new setting, default 30 s), saying so in its `next_move`; in its default `exact` mode it finds the pairs 1.97.0 found. A second setting, `exact` by default, lets it use the HNSW index; the operator checks first how much that would miss on their graph (`graph_mem:vector_recall MERGE=1`). The scoped similarity checks send their anchor's vector once instead of a subquery per row, with the same results. No MCP parameter, output field or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged); no migration. **The REST endpoint changes:** `GET /api/v1/maintenance/suggest_merges` now pairs only entities of the same type, like the MCP tool, and says when the budget stopped it (below).

**Agent-CLI follow-ups: a gate that survives CLI updates, every chain entry tried, a clearer Cloud switch, one host setup command** ([plan](docs/plans/done/agent-cli-followups-plan.md); Steve's answers 2026-12-03). No MCP parameter, output or tool count changes (12 / 9 / 22), no migration; an Ollama-only install (the default) behaves as before. **After upgrading, run the host setup command once** (Settings › Summaries › Host setup): the profiles changed, so every existing gate is stale until it runs again.

**Vector search, step 6a: per-channel weights for the hybrid search's ranking** (PR G of the same plan, for 1.98.0). Four new settings, one per channel of the search's reciprocal rank fusion (text, entity meaning, fact meaning, dates), 0 to 3, default 1.0, in a new Settings › Search tab, each with an info tooltip. With every weight at 1.0 a search returns the same results, in the same order, at the same scores as in 1.97.0 (a golden spec pins it); no MCP parameter, output field or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged); no migration.

**Vector search, step 6b: a FULLTEXT channel for entity names and aliases, off by default** (PR H of the same plan, for 1.98.0). A new switch in Settings › Search, off by default (Steve, 2026-12-03), adds MariaDB FULLTEXT word and word-prefix matching of entity names and aliases to search, fused with the existing matching, on the index that was already there (no migration). **While it is off, search (summary and subgraph modes) and `summarize`'s entity lookup return exactly what 1.97.0 returned** (a golden captured from the previous code pins it); no MCP parameter or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged). **The one output change, only while the switch is on:** a result FULLTEXT found carries the new value `"fulltext"` in its `matched_fields`, which MCP clients see in the `search` tool's output and its results view (Steve approved it, 2026-12-03). Its weight, `search_weight_fulltext`, defaults to 0.25 (Steve, 2026-12-03). Measured on a synthetic set (lexical channels only): subgraph mode's recall@10 goes from 0.37 to 0.80; ranked search finds the hyphen and punctuation cases it missed (recall@10 0.93 to 1.00 at 0.25, MRR about 0.92, still above off's 0.917), while at weight 1.0 it ranked CamelCase and `_`-joined names, which FULLTEXT can't see, lower (MRR 0.841); see [app_settings_reference.md](docs/app_settings_reference.md#fulltext-matching).

**Vector search, step 6c: a FULLTEXT channel for facts, off by default** (PR I of the same plan, for 1.98.0). A second switch in Settings › Search, its own and off by default (Steve, 2026-12-03), adds MariaDB FULLTEXT word and word-prefix matching of the text of active facts to search, through a new FULLTEXT index on `memory_observations.content` (one migration, index only). **While it is off, search (summary and subgraph modes), `summarize` and everything else return exactly what they returned before** (PR H's golden, extended with calls aimed at facts and captured from the previous code, pins it); no MCP parameter or tool count changes (12 / 9 / 22, the `tools/list` snapshots unchanged). **The one output change, only while the switch is on:** a result this channel found carries the new value `"observation_fulltext"` in its `matched_fields` (Steve approved it, 2026-12-04). Its weight, `search_weight_observation_fulltext`, defaults to 0.05 (from the gate; Steve, 2026-12-04). Measured on a synthetic set (lexical channels only): the 11 queries whose answer only a fact holds go from 1 to 10 in the top 10 in ranked search and from 1 to 9 in subgraph mode, while the name queries keep their ranks at 0.05 (higher weights push some down); see [app_settings_reference.md](docs/app_settings_reference.md#fulltext-matching-of-facts), which also says why a large graph should check its InnoDB buffer pool first.

### Changed
- **`suggest_merges` scans in id batches and stops on a time budget** (`SuggestMergesScan`, for the MCP tool and `GET /api/v1/maintenance/suggest_merges`): it reads 500 entities at a time (ids, names and types; never the vector, never the whole table at once), each entity's vector on its own, and its 3 nearest higher-id entities through one exact query, as before. When `suggest_merges_time_budget_seconds` runs out the scan stops, and the MCP answer's `next_move` starts with "Scan stopped after the time budget: N of M entities checked." (no new MCP field; the REST answer gains three keys, below). It still stops at `limit` first. On the synthetic bench a call past every pair checked all 9,481 entities in 20.6 s at 10k, and stopped after 30 s with 57 of 47,514 checked at 50k, where 1.97.0 would have run for about 2.6 hours.
- **REST: `GET /api/v1/maintenance/suggest_merges` pairs only entities of the same type** (Steve, 2026-12-03), as the MCP tool always has; it paired an entity with its nearest entities of any type before, so a client may get fewer pairs, and no cross-type ones. When the time budget stops the scan, its JSON adds `"stopped_by_budget": true`, `"entities_checked": N` and `"entities_total": M`; a scan that finished answers with the three keys it always had. Swagger and the [REST reference](docs/api/rest_api_reference.md#suggest-merges) document both.
- **The scoped similarity checks read their anchor's vector once** (merge evidence, `detect_contradictions`, fact supersede candidates, the summarizer's contradiction marks): the vector goes in as a binary literal instead of a subquery per row (or, for merge evidence, a `VEC_FromText` text), and the threshold moved from a `HAVING` to an outer query, through one helper, `VectorQuery.nearest`, which also builds the index shape and reads no setting. They stay exact: a spec runs the 1.97.0 queries next to the new ones on the clustered fixture and gets the same rows, in the same order, at the same distances. Merge evidence's distance query reads ids only.
- **Default loads leave the 3 KB vector out** (`EmbeddingColumn`, in `MemoryEntity` and `MemoryObservation`: `embedding` is in `ignored_columns`). `find`, `where(...).to_a`, associations and preloads select every other column, so the server sends and Ruby holds far less: on the synthetic bench, loading every embedded entity (`suggest_merges`' scan) took 56 ms instead of 75 ms at 10k rows, with 1.2 MB sent by MariaDB instead of 29 MB and 0.3 MB malloc'd in Ruby instead of 28 MB (50k rows: 428 ms instead of 609 ms, 5.9 MB sent instead of 145 MB, 1.5 MB malloc'd instead of 141 MB). The vector is read explicitly where it is needed: merge evidence reads its source's vector from the row (`MemoryEntity.stored_vector`); the distance queries never needed it in Ruby. A reader that forgets fails loudly (`NoMethodError`, or `ActiveModel::MissingAttributeError` for `record[:embedding]`) instead of reading nil. A new row still gets the zero-vector placeholder: the INSERT leaves the column out, and the column's zero-vector default fills it, or, on an install whose column has no default, the BEFORE INSERT trigger does (it used to replace the NULL the INSERT sent).
- **The query vector is a binary literal** in both semantic search channels (`VectorSearchStrategy`, `VectorQuery.literal`): a `VEC_FromText('<text>')` that no `HAVING` references was parsed again for every row read. The observation search, which had no `HAVING`, got 10 to 70 times faster on the synthetic bench (10k observations: 1.2 s to 16 ms; 50k: 6.8 s to 0.68 s); the entity search is unchanged in speed. A spec checks that both return the 1.97.0 rows, in their order, at their distances.
- **MariaDB is pinned to 11.8.10** in `docker-compose.yml` (it was the floating `mariadb:11.8` tag, so a re-pull could change the patch unnoticed) and in CI (`cimg/mariadb:11.8.10`, was 11.8.6), so production, CI and development run one patch. An existing install moves when its `db` container is pulled and restarted (`docker compose pull db && docker compose up -d db`); the data volume carries over within 11.8. Dependabot proposes 11.8.x patch bumps for `docker-compose.yml` weekly (majors and minors ignored); it can't see the CircleCI image, so each bump PR moves `cimg/mariadb` in `.circleci/config.yml` to the same patch by hand.
- **The lockdown gate locks on features, not on the CLI version** (`script/llm_bridge/`). The CLIs update themselves almost daily, and each update made the bridge refuse the profile (`gate_stale`) until the gate ran again. Now the gate record must match the CLI's launcher path, the wrapper digest and the runs dir; a new build is served while its `--help` still lists every flag the lockdown relies on (`agent_cli.required_flags`: the profile's own flags, minus `help_unlisted_flags` such as claude's `--max-turns`). A build that drops one answers 503 `features_missing` (`bridge_features_missing`, which moves on to the next chain entry) and fails the gate before any model call. `bridge.py check --profile <name> --models <list>` says offline whether the bridge would serve those models. Check now and `llm:bridge_probe` show each CLI's version next to the one its gate passed with, and why a profile isn't usable.
- **Every chain entry gets a try, in requests too.** With **Requests that may use the host bridge** = `summary`, a summary now tries each profile of its chain once, in order (primary model only), each attempt capped at `llm_inline_cloud_timeout`, then Ollama: `devin,claude,ollama` is three tries. It used to stop after the first cloud attempt. A summary can now wait one cap per profile plus Ollama's own timeout (about 75 s with the defaults and two profiles, against about 55 s). An unusable cloud answer (invalid JSON after the one retry, a failed round trip) now moves on to the next profile instead of skipping every other cloud attempt; backup models stay background-only.
- **Projects › Cloud is an on/off switch** (`role="switch"`, no JS) with a line saying what may leave the machine: with it off, nothing (calls use Ollama when their chain lists it); with it on, summaries and judge calls, and scans only from the recorded folder (local while there is none). It replaces "scans stay local", which read as if nothing went out. **Allow scans from <folder>** records the last completed scan's folder while Cloud is on, in its own change set. The note under the table names the chains that use a cloud provider now.
- **graph_mem-sql v2's `max_schema` moves to `20261204120000`** (PR I's migration, the facts' FULLTEXT index: index only, so no new format version, as [docs/data_exchange.md](docs/data_exchange.md#format-and-schema-versions) has said since 1.97.0). A v2 script exported on 1.97.0 still imports on 1.98.0; one exported on 1.98.0 needs a target on 1.98.0 or later, as after any migration.

### Added
- **`search_fulltext_observations_enabled`** (Settings › Search, "FULLTEXT matching of facts"; default off, its own switch) **and `search_weight_observation_fulltext`** (0 to 3, default 0.05, the search weights' validator; it doesn't apply to subgraph mode), each with an info tooltip, **and the index `index_memory_observations_fulltext (content)`** (migration `20261204120000`). On, `ObservationFulltextSearchStrategy` matches the search text's words and word beginnings in the text of active facts, with the perspective and filter the fact-meaning channel uses, and gives each entity its best fact's relevance: in ranked search as a sixth RRF channel after the fact-meaning one, any word matching, its results labelled `"observation_fulltext"` in `matched_fields` (a new value MCP clients see, only with the switch on); in subgraph mode as extra candidates with one active fact holding every word, next to the whole-phrase `LIKE` on facts. It can't split CamelCase or `_`-joined words or see 1-2 letter words and stopwords, which the `LIKE` matching still finds. Its boolean string comes from `FulltextQuery`, the names' channel's sanitizer, now shared. Off, it isn't run and its weight is ignored; the all-zero check counts its weight only while its switch is on. Both switches and the six weights are read in one settings query per search, as before. The search eval gains facts and 15 fact queries.
- **`search_fulltext_enabled`** (Settings › Search, "FULLTEXT matching of names and aliases"; default off) **and `search_weight_fulltext`** (0 to 3, default 0.25, the search weights' validator; lower than the other weights because at 1.0 it lowered the synthetic set's summary-mode MRR from 0.917 to 0.841; it doesn't apply to subgraph mode), each with an info tooltip. On, `FulltextSearchStrategy` runs a boolean-mode prefix match on `index_memory_entities_fulltext (name, aliases)`: in ranked search (summary mode, its REST copy, the Search page's Auto and Text modes, `summarize`'s entity lookup) as a fifth RRF channel after the text one, any word matching, its results labelled `"fulltext"` in `matched_fields` (a new value MCP clients see, only with the switch on); in subgraph mode as extra candidates holding every word of the query, next to the whole-phrase `LIKE` (any-word matching was measured and buried the answers). It finds words in any order, word prefixes and words split by hyphens or punctuation; it can't split CamelCase or `_`-joined names or see 1-2 letter words and stopwords, which the `LIKE` matching still finds. It runs only when both name and aliases are searched. The boolean string keeps only the search text's word characters (3-84 characters, at most 8 words, each `word*`), so no boolean operator gets through, and is bound into one fixed SQL text; a search with no such word runs no FULLTEXT query. Off, the channel isn't run and its weight is ignored; the all-zero check counts that weight only while the switch is on. `spec/fixtures/search/eval_query_set.yml` and `SearchEval` (`SEARCH_EVAL_REPORT=1 bundle exec rspec spec/services/search_eval_spec.rb`) are the fixed synthetic query set the FULLTEXT PRs measure their before/after on.
- **`search_weight_text`, `search_weight_entity_vector`, `search_weight_observation_vector`, `search_weight_temporal`** (Settings › Search; floats from 0 to 3, default 1.0): how much each channel counts in `HybridSearchStrategy`'s ranking (the `search` tool's summary mode, its REST copy, the Search page, and the entity lookup `summarize` does first). Each channel's contribution (the text channel's own score term, the other channels' `1 / (60 + rank + 1)`) is multiplied by its weight; a channel at 0 counts for nothing but isn't switched off (Steve, 2026-12-03): it still runs and finds its candidates, adds nothing to their score, so those results rank by the other boosts (name match, relations, context) and after the results other channels found, in the channel's own order when `limit` truncates (a query that is only a date still lists what has facts in that time while the temporal weight is 0). The Search tab saves only a plain number from 0 to 3 (blank, `abc`, `NaN`, `0x2` or `0,5` is refused with a 422, not stored as 0) and refuses a save that would leave all four weights at 0. Read once per search, uncached and clamped to 0-3, in one settings query with the FULLTEXT switch below (`AppSettings.search_settings`). Subgraph mode (`include` values) ranks with `SearchRelevanceBooster`, not RRF, and ignores them; merge suggestions never read them. See [app_settings_reference.md](docs/app_settings_reference.md#search).
- **`suggest_merges_mode`** (Settings › Embeddings, "Merge suggestions: vector lookup mode"; `exact` or `ann`, default `exact`): **merge suggestions only**. `ann` asks the HNSW index for each entity's nearest rows (at least 100, plus the unembedded ones, at most 1,000) and filters them afterwards: faster on a big graph, but it can miss a close pair. Without the VECTOR KEYs it runs `exact`. Search never reads it. Before switching, run `bin/rails graph_mem:vector_recall MERGE=1` and keep `exact` unless it shows an average of at least 0.8 with no probe below 0.5 ([operator/embeddings.md](docs/operator/embeddings.md#merge-suggestions-exact-or-ann)).
- **`suggest_merges_time_budget_seconds`** (Settings › Embeddings, "Merge suggestions: time budget (seconds)"; default 30, 1-600): the most seconds one `suggest_merges` call scans. Both settings are read on each call, so every process sees a change at once. See [app_settings_reference.md](docs/app_settings_reference.md#embeddings).
- **Info tooltips on the Settings page**: a field with a `system.settings.fields.<key>.tooltip` text gets an "i" button after its label (keyboard focusable, never submits) whose tip says what it controls; shown on hover and focus, pinned by a click or tap, hidden by Escape. The two `suggest_merges_*` settings are the first to have one, so they can't be mistaken for search settings.
- **`graph_mem:vector_recall MERGE=1`**: the same read-only, counts-only check, for `suggest_merges`' `ann` path: per probe entity (random embedded entities that have an exact candidate), the share of the exact path's candidates (same type, higher id, under `THRESHOLD`, default 0.3) the `ann` path finds, at the app's inner `K` or a `K` list.
- **The vector bench's `suggest_merges` section**: both paths per entity and per call (the default limit, and every entity under the 30 s budget) and the `ann` candidates' share of the exact ones, on synthetic data.
- **`bin/rails graph_mem:vector_recall`**: a read-only check of how well the HNSW index finds the database's own nearest neighbours, for deciding on an ANN search mode with real data. It compares the exact top 10 of random embedded rows (`PROBES`, default 50; `SEED`) with the index's inner `LIMIT K` (`K`, default 100, a list allowed), per table and for the entity channel of observations, and prints counts only: rows, the index M, and per channel and K the average and lowest recall, the probes below 0.5 and the perfect probes. It runs inside `ActiveRecord::Base.while_preventing_writes` and refuses without the VECTOR KEYs. See [operator/embeddings.md](docs/operator/embeddings.md#check-the-indexs-recall).
- **The vector bench** (`graph_mem:vector_bench`) times the deferred ANN path (`GraphMem::VectorAnn`, tooling only) next to the exact search, reports its recall against exact, and takes `INDEX_M=` to rebuild the VECTOR KEYs at another M.
- **The vector bench's Row loading section** (PR E, `GraphMem::VectorBench::RowLoad`): one project's entities, the same with their observations, the entity with the most observations and every embedded entity, each loaded with every column, as 1.97.0 did, and with the default select: p50/p95, the objects and bytes one load allocates and the bytes MariaDB sends. See [development.md](docs/development.md#vector-index-bench).
- **`script/llm_bridge/setup.sh`** sets up the host side for the profiles and models you name, skipping what is already done: preflight (each CLI found, every lockdown flag listed), `bridge.token`, `claude.token` (pasted, not echoed), the lockdown gate only where `bridge.py check` says it is needed (minutes, with model calls), the `llm-bridge` systemd user unit (pinning each CLI's launcher path, since a user manager's `PATH` may not hold it), and the two `.env` lines (`--write-env` appends the missing ones, never changing a line). `--dry-run` runs the checks only. Settings › Summaries › **Host setup** (`Llm::HostSetup`, a closed accordion) shows the command for the current chains with a copy button, the `.env` lines, and what still keeps calls off the bridge (a profile with no model, summaries not opted in, no project with Cloud on, no `LLM_BRIDGE_URL`). `docker-compose.yml` passes `LLM_BRIDGE_URL` and `LLM_BRIDGE_TOKEN_FILE` to the app. See [agent_cli_backends.md](docs/agent_cli_backends.md#2-setup-per-profile-claude-devin).

### Fixed
- **Settings: an info tooltip opens above its button when it doesn't fit below inside the window** (`settings_tip_controller.js`). The long tips on the Search tab's last fields ran past the end of the page, where they couldn't be scrolled to; a tip that fits below still opens below.
- **Settings › Summaries › Host bridge › Check now works in the browser** (Steve, 2026-12-04). Turbo submits the button's form with `fetch` and refuses a 200 page in answer ("Form responses must redirect to another location" in the console), so the probe ran but its answer never showed; it had been that way since the probe was added (1.70.0, agent-CLI PR4). The action now answers Turbo with a stream that replaces the Host bridge block in place (`System::SettingsController::BRIDGE_PROBE_ID`); a plain form post still gets the Summaries page. A browser spec clicks the button.
- **The host setup advice recreates graph_mem with `bin/up app`** (`script/llm_bridge/setup.sh` step 7, which now prints its full path, Settings › Summaries › Host setup, `docs/agent_cli_backends.md`, `script/llm_bridge/README.md`; also `docs/container_scan_mounts.md` for a mount change). They said `docker compose up -d app` or "restart", and plain compose falls back to the built-in MCP allowlists, so LAN clients that connect by host name got "Invalid Host header" until the next `bin/up`.
- **The host bridge's variables and settings are documented where an operator looks for them.** `.env.example` has a commented-out section for `LLM_BRIDGE_URL` and `LLM_BRIDGE_TOKEN_FILE` (whose file must sit under the mounted home folder, `GRAPH_MEM_SCAN_HOME` or `HOME`, or be mounted as a copy), and `docs/app_settings_reference.md` lists the chain, profile, model, request and budget settings (Summaries › Provider chains and the host bridge); before, only the agent-CLI guide and the summarization guide had them. The `SUMMARY_*` variables are now documented as native-only (`.env.example`, `docker-compose.yml`, `docs/summarization.md`, the settings reference): the container doesn't get them, on purpose, so there Settings › Summaries applies, then the built-in defaults (the values `.env.example` shows), and the summary URL falls back to `OLLAMA_URL` (Steve, 2026-12-04).
- **The bridge's docs say how to check that it runs, and that it needs lingering to start at boot** (Steve, 2026-12-04). `llm-bridge` is a systemd user unit, which runs only while the user's own systemd instance does: without lingering it stops at logout and doesn't start at boot, so bridge entries fall back until the next login. `setup.sh` step 5 now reports the user's `Linger` setting (`loginctl show-user`) and says how to turn it on, without changing it. `script/llm_bridge/README.md` gains an "Is it running?" section (`systemctl --user status`, `journalctl --user`, lingering, the health route with the token passed on stdin, Check now), and `docs/agent_cli_backends.md` §2 a lingering note.
- **The fact-supersede judge accepts a single verdict object.** A model that answered a one-statement batch with the verdict object itself instead of an array left the candidate `unjudged`; an id outside the batch is still ignored.

## [1.97.0] - 2026-12-01

**Dream State R2: a lifecycle for relations.** A relation that stopped being true is now kept as history instead of being deleted or left standing: it is ended, with when graph_mem learned it, why, when it held in the world and the relation that replaced it, and every reader that answers "what is connected now" leaves it out. Agents end one with `graph_delete` `end_relation` and see ended ones with `include_ended`; the operator ends and reactivates relations from the entity panel, draws them dashed in Explore, ends one from its removal fact on the Review card, and can let a new policy, off by default, end the clear cases. Four PRs: the schema and graph_mem-sql v2 (#212), the `mcp` 1.12.0 bump (#213, #214, with #215's compat follow-ups), the MCP surface (#216, whose MCP-visible changes Steve approved in its review) and the operator's side (part 3, below). Plan: [relation-lifecycle-plan.md](docs/plans/done/relation-lifecycle-plan.md), with its As built notes. Tool counts stay 12 / 9 / 22; one migration.

**Dream State R2, part 1: a lifecycle for relations, in the schema.** A relation that stopped being true can now be kept as history: `status` (`active` or `ended`), when graph_mem learned that it ended and why, when it held in the world (`valid_from`, `valid_until`), and the relation that replaced it. Nothing ends a relation yet and no reader changes (that is the next part), so every existing relation stays active, and the MCP tools and resources, the REST API and the operator UI answer as before. The graph_mem-sql format moves to v2, which carries the lifecycle, and a script's `max_schema` ceiling is now the importing graph_mem's.

**Dream State R2, part 2: relations end, over MCP.** An agent ends a relation that stopped being true with `graph_delete` `end_relation` (a `part_of` never ends), and a `relation_review` row now has an apply that ends its relation with the removal fact as the reason. An ended relation is history: `traverse_graph` and `get_entities` hide it unless `include_ended: true`, and every other reader that answers "what is connected now" hides it. These are MCP-visible changes, the list in the plan's §6 that Steve approves in this PR's review; tool counts stay 12 / 9 / 22 and the `tools/list` snapshots are re-recorded once. The operator UI, REST and the policy come with part 3.

**Dream State R2, part 3: the operator's side.** The Review card's **End the relation…**, the entity panel's ended relations with **End…** and **Reactivate**, Explore's **Show ended relations** and the add-relation dialog's days, the MCP tool and request id on System › Activity and the audit log, the REST API (a `status` filter, the dates, a `PATCH` of `status`, `include_ended`), the `relation_types` sweep's and the relation repair's rules for ended relations, and the `auto_apply_relation_review` policy, off by default. Its one MCP-visible effect is the one part 2's review approved (the plan's §6, entry 9): with the policy on, `list_maintenance_review` shows `relation_review` rows approved by `policy:auto_apply_relation_review`; each `review_policy_run` report lists the policy (`disabled: true` while it is off), as it lists every policy.

**Upgrade.**
- Run the migration (the container runs `db:prepare` at boot): it adds the columns, and every existing relation becomes active.
- The `auto_apply_relation_review` policy is off by default: a relation ends only when you or an agent end it, or apply its review row. Before turning it on, read the pending relation review rows (Review & Fix › By kind › Relation review); the policy takes only the `depends_on` ones its four rules agree on.
- Export again after upgrading both machines: a v1 script (graph_mem 1.94.0 to 1.96.x) is refused here by its own guard ("upgrade graph_mem on the source machine and export again"), and a v2 script is refused by an older graph_mem (upgrade the target first). See [docs/data_exchange.md](docs/data_exchange.md#format-and-schema-versions).

### Added
- **The relation lifecycle columns** (`AddLifecycleToMemoryRelations`): on `memory_relations`, `status` (`active` or `ended`, default `active`), `ended_at`, `ended_reason`, `valid_from`, `valid_until` and `superseded_by_id` (deleting the replacement clears the link); on `change_sets` and `audit_logs`, `tool_name` and `request_id`, for the write provenance the next part records (internal only). `MemoryRelation` gains the `active` and `ended` scopes (no default scope) and validations: `ended_at` exactly when ended, `valid_until` on or after `valid_from`, a `part_of` is never ended, and the replacement link only on an ended relation, naming another relation of the same `from` entity and type that is active when the link is written (an undo writes a link back as it was, or empty when that relation is gone). Its JSON (`as_json`, the REST API and the MCP resources) leaves the new keys out of an active relation without dates, so such a relation reads as before, byte for byte.
- **Ending a relation over MCP:** `graph_delete` `end_relation` (`relation_id`, `reason`, optional `valid_until`), counted as `summary.relations_ended`; a `part_of` is refused as a validation error whose `next_move` says how to move the entity, an ended relation answers "already ended" with nothing written. `delete_relation` stays the operation for a wrong edge. `RelationLifecycle` is the one writer of a relation's status; ending and reactivating are audited updates, undoable from System › Activity.
- **`include_ended`** (default false) on `traverse_graph` (returns and walks ended relations) and `get_entities`; the relation payload adds `status`, `ended_at` and `ended_reason` to an ended relation, `superseded_by_id` when its replacement is known, and `valid_from` / `valid_until` when set. An active relation with no dates reads as before. `get_graph_stats`' totals add `ended_relations`.
- **Relation dates on create:** `graph_write` `create_relation` takes `valid_from` and `valid_until`. Every relation date, over MCP (`create_relation`, its reactivation, `end_relation`) and REST, is a date alone (`2026-06-15`, midnight UTC) or an ISO 8601 date-time; any other value is refused as invalid arguments (or a `422`), never stored as no date; re-adding an ended relation reactivates it (one row per edge) and the result says which end it undid (`reactivated`, `summary.relations_reactivated`).
- **The `relation_review` apply** (`apply_maintenance_review`, one row at a time): a `depends_on` ends with the reason `removal fact #<id> on '<entity>': <excerpt>`, `valid_until` from the fact's `valid_from`, and `superseded_by_id` when the fact names a replacement the Project has an active `depends_on` to (`RemovalEvidence::ObjectParse`, deterministic); a library's `part_of` is swapped and ended in one change set. `dry_run` previews it. The Review card keeps Dismiss and Snooze until part 3.
- **Write provenance:** change sets and audit rows record the MCP tool (`tool_name`) and the request id (an HTTP request's `X-Request-Id` or generated id, a fresh one per stdio call; cut to 255 characters). Internal only: nothing a tool returns changes.
- **Review policy `auto_apply_relation_review`** (part 3; off by default, `enable_auto_apply_relation_review`, Settings › Review policies, "Auto-end removed dependencies"): ends a Project's `depends_on` from its `relation_review` row, as the row's apply does, at most 100 per run, never a `part_of` row. A row is applied only when four rules agree, else it is left for the operator: the fact names the entity as what was removed (`RemovalEvidence::ObjectParse`: "removed SynthLib", "dropped the SynthLib gem"; not "migrated away from OldLib to SynthLib", "SynthLib was removed" or "removed SynthLib's wrapper"); it doesn't also name the entity right after "replaced … with/by", "switched to", "migrated to", "moved to", "upgraded to" or "in favour of"; no newer fact of the project (by `valid_from` when both have one, else `created_at`) names it with a use phrase and no removal phrase, a read capped at 200 facts counting as one; and no audit row of the last 90 days reactivated the relation, by any actor (an Undo, Reactivate, an agent's re-add), so a revert sticks. A busy membership lock ends the step. Each run is an undoable change set whose Undo makes its relations active again.
- **End the relation…** on the Review card of a `relation_review` row (part 3): the confirm card says what ends, the relation that replaced it when the fact names one, and for a library's `part_of` the swap that comes first; captioned like every Review action (`ui.review.actions.relation_review.*`). The card also says what ending does, and labels an ended relation; the `relation_retype` and `delete_relation` cards add "(ended)" too.
- **The entity panel's relation lifecycle** (part 3): active relations by type with their dates ("from 2025-06-01 · until 2026-03-31"), then **Ended relations (N)** with when and why each ended; the operator gets **End…** (a reason, an optional valid until; never on a `part_of`) and **Reactivate**, each an undoable `explore.relation_end` / `explore.relation_reactivate` change set.
- **Explore's Show ended relations** (part 3): the canvas leaves ended relations out; the toolbar's checkbox draws them dashed and faded (a neighbourhood walks through them), kept in the URL as `ended=1`. The add-relation dialog takes optional valid from / until days, and adding an ended relation again reactivates it.
- **Write provenance on screen** (part 3): System › Activity and the audit log page show the MCP **Tool** and the **Request** id (cut, whole in the title), which links to the audit log filtered by the change set the call's rows share (a new `change_set_id` filter). Internal only, as before.
- **The relation lifecycle over REST** (part 3): `GET /api/v1/memory_relations` takes `status` (`active` or `ended`); `POST /api/v1/memory_relations` and `POST /api/v1/bulk` take `valid_from` / `valid_until` and reactivate an ended relation added again (with `reactivated: true`); `PATCH` takes the dates on any relation, and a `status` change goes through the lifecycle (`ended` needs `ended_reason`, never a `part_of`, not together with `relation_type`; re-ending an ended relation writes no new end, and with a new `ended_reason` is refused). `POST /api/v1/search/subgraph_by_ids`, `GET /api/v1/graph/traverse` and `GET /api/v1/graph_data` take `include_ended`; `GET /api/v1/maintenance/stats` adds `totals.ended_relations`. Swagger documents them (edited by hand, as the file is kept).
- **graph_mem-sql v2** (`lib/graph_mem/sql_exchange/v2/`): v1 plus the relation lifecycle. The staged relations carry `status`, `ended_at`, `ended_reason`, `valid_from`, `valid_until` and the replacement as a staging key; the guards refuse a status other than `active` or `ended`, an `ended_at` missing on an ended relation, set on an active one or more than a day ahead, a `valid_until` before `valid_from`, and an ended `part_of` (the import also refuses an ended type that maps to `part_of`, such as `child_of`); the merge applies them under newer wins (a newer end ends the target's edge, a newer reactivation reactivates it, an older one is kept local); and the replacement link is mapped in a second pass, where a link the model would refuse is dropped and listed as a `dropped_link`, as an observation's `outdated_by` is.

### Changed
- **Ended relations are hidden** (part 2) from `find_shortest_path`, `search` (subgraph relations and the structural boost), `summarize`, `detect_contradictions`'s one-hop pool, the three MCP resources, the trust score's structural boost, the review priority's degree, the stale scan's "addressed", dream state's removal pass, and the code-map, Graphify and scan-validation gone edges. The MCP Apps graph view draws an ended relation dashed.
- **`get_entities` returns at most 100 relations per requested entity** (active first): an entity past the cap carries `relations_truncated` and `relations_total`, the `next_move` points to `traverse_graph`, and the MCP Apps view says when an entity's relations were cut.
- **`graph_delete`'s busy membership lock is retriable** (`retriable: true`), as its "retry shortly" always said.
- **`relation_review` rows are a destructive kind** (applied one by one, never in bulk); the Dangling policy dismisses one whose relation is ended. A `relation_retype` swap keeps an ended `Project depends_on library` ended and says so; the `auto_apply_relation_retype` policy leaves such a row, and a `retype` row on an ended relation is refused.
- **Ended relations on the REST API** (part 3): lists, shows and `GET /api/v1/memory_entities/:id` carry every relation, an ended one with `status`, `ended_at` and `ended_reason` and a dated one with its dates; `GET /api/v1/search/subgraph` leaves ended ones out.
- **The `relation_types` sweep and ended relations** (part 3): ended relations are canonicalized too; one whose canonical type is `part_of` is never queued (new count `skipped_ended`, "Skipped (ended)" on the Relation types card); a merge keeps the surviving edge active when either row was (an ended twin of an active variant is reactivated, with its dates), and an ended variant always leaves a `merged_from` entry with its end. A `relation_retype` row kept as `relates_to` merges the same way. **Repair relation duplicates** keeps a reverse pair's active edge over an ended one (else the older, as before).
- **`relation_review` leaves `ReviewRowClassifier::INFORMATIONAL_KINDS`**, which goes (part 3): group apply skips the kind as destructive. `update_maintenance_review`'s refusal for such a row now says "apply or dismiss them" (it said "dismiss or snooze them", from before the rows could be applied).
- **A script's `max_schema` ceiling is the importing graph_mem's** (v2 on). The import always ran this app's own template, with its own ceiling; the validator now also leaves the ceiling written in the script out of its byte-for-byte comparison (one schema version, the same wherever it appears). So a later migration that only moves `max_schema` (one that touches no graph table, or adds only an index to one) leaves the scripts exported before it valid. v1 keeps its byte-for-byte comparison.
- **v1 scripts are refused from here on**, before anything is written, by v1's own guard: upgrade graph_mem on the source machine and export again. The app keeps `v1/` so the message says so.
- **A review group with no anchor entity is named from its rows** on Review & Fix and in Home's digest (the fact's entity for "Outdated by a fact", else the entity the payload names), instead of `#—`; `bin/rails review:backfill` and the nightly policy run give an active row its anchor when its payload names the entity.
- **The MCP Apps graph view starts its force layout from a grid**, so two connected nodes no longer settle side by side with overlapping labels (view content only; its tool calls don't change).
- **The official MCP Ruby SDK moves to 1.12.0, and the compat harness to the MCP reference servers release v2.6.0** (Memory 2.2.2, Everything 2.4.0; TS SDK still 2.4.0). No change to any MCP tool, prompt, resource, parameter or schema (tool counts stay 12 / 9 / 22, `tools/list`, `prompts/list`, `resources/list` and the handshake answer as before). The only answers that change are to malformed requests: `tools/call` or `prompts/get` with missing or non-object `params`, or non-object `arguments`, is refused as invalid params (-32602) before anything runs; it was an internal error (-32603), or for `tools/call` arguments an `isError` result (mcp 1.12.0). Sessions are no longer reaped while a request of theirs is running (the gem's idle timeout, 30 minutes, counted from the start of the request). `bin/inspector` runs MCP Inspector 2.17.0 (it was unpinned; 2.17.0 fixes GHSA-v2gx-m79c-pvxj).
- Docs (part 3): the [UI guide](docs/guides/ui-guide.md) (Explore, the panel, the Review card, the policy, Activity and the audit log), [docs/dream_state.md](docs/dream_state.md) (the policy's rules, the sweep's), [docs/app_settings_reference.md](docs/app_settings_reference.md), [docs/architecture.md](docs/architecture.md), [docs/api/rest_api_reference.md](docs/api/rest_api_reference.md), [docs/mcp_tools.md](docs/mcp_tools.md) (the policy may approve a `relation_review` row), and the plan, moved to `docs/plans/done/` with its "As built (R2-3)".
- Docs (part 2): [docs/mcp_tools.md](docs/mcp_tools.md) (the relation lifecycle, `end_relation`, `include_ended`, the cap, reactivation, `relation_review`'s apply), [docs/dream_state.md](docs/dream_state.md), [docs/architecture.md](docs/architecture.md) (Relation lifecycle, write provenance), the skill's tools reference (one line), and the plan's "As built (R2-2)".
- Docs: [docs/data_exchange.md](docs/data_exchange.md) (format v2, the staging columns, the lifecycle's merge rule and its dropped links, the ceiling, the v1 refusal, and that an index-only migration on a graph table adds no format version), [docs/troubleshooting.md](docs/troubleshooting.md) (the v1 refusal, the new guards), the relation lifecycle plan (production measured on 2026-12-01, and its "As built (R2-1)" note), the Dream State plan (R1b's production "Done when" is met), and the first-run setup plan moved to `docs/plans/done/`.

### Fixed
- Two locally flaky system specs. `sign_in_through_form` (specs) clears the browser's cookies and visits the login page until it stays there, then waits for the form: a Home frame request still in flight when the previous example left Home set the session cookie again after the teardown cleared it, so the login page redirected to Home ("Unable to find field username"). And the MCP Apps graph view's layout fix above ("root entities with one relation between two of them").

### Dependencies
- `mcp` 1.11.0 → 1.12.0 (exact pin). A generic `bundle update` first: puma 8.1.4, rubocop 1.93.0, rubyzip 3.7.1, tilt 2.10.0 and six more, no code change.
- Compat harness (`script/mcp_compat/refservers/`): `@modelcontextprotocol/server-memory` 2.2.1 → 2.2.2 (a security fix) and `server-everything` 2.3.1 → 2.4.0; the SDK `server` and `core` overrides stay at 2.4.0.
- Compat harness: the Ruby SDK client and the `rsdk_server.rb` stand-in default to `mcp` 1.12.0, and `clients.sh` runs the Ruby SDK 1.11.0 and 1.12.0 clients (12 rows; 1.10.0 leaves the matrix). `compare.rb` and `clients.sh` pass as before.
- Compat harness (`script/mcp_compat/tsclient/`): cross-spawn 7.0.6 → 7.1.2 in the lockfile (GHSA-ghv9-86vm-4v8m, Windows only); `package.json` unchanged. README and `docs/protocol_compat.md`: MCP Inspector 2.17.0 checked in CLI mode (12 tools on `/mcp`), with the bearer token passed as an `Authorization` header.

## [1.96.1] - 2026-11-27

**Review guidance and fact placement.** Every action on Review & Fix now says, in one line under its button, what it really does, and an "Outdated by a fact" card whose legacy guard fired says what the guard means. Fact supersede no longer judges or proposes two facts on one entity that name no entity and share no LLM word (none of 67 such rows in production was right), and the `no_shared_subject` policy dismisses the rows already queued. The skill and the `persist` prompt now put a source fact on the entity the changed statement is about, keeping the Project entity for statements about the whole project, the root of the row that started this. Plan: [review-guidance-and-fact-placement-plan.md](docs/plans/done/review-guidance-and-fact-placement-plan.md) (with its As built note). No change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22), no migration and no new setting. The one MCP-visible text change is the `persist` prompt's step 4 (Steve, 2026-11-27); its description, which `prompts/list` returns, is unchanged. Two behaviours change with it, in the same shapes as before: `detect_contradictions` in `outdated_by_fact` mode no longer proposes such words-unrelated pairs, and with Skills over MCP turned on (off by default) the served SKILL.md carries the new Persist text.

**Upgrade.**
- Nothing to run. The next nightly policy run dismisses the pending words-unrelated "Outdated by a fact" rows; `bin/rails graph_mem:fact_keywords:review_report` counts them first, read-only ("share no LLM word").
- Copy the skill again where it is installed ([docs/quick_setup.md](docs/quick_setup.md) §5; `bin/agent-install` prints the commands), so agents read the new Persist section.

### Added
- **A caption under every Review & Fix action** (`ReviewHelper#review_action`, tied to its button by `aria-describedby`): the detail card's Apply…, Dismiss (or "Both are right"), Snooze 30 days, Restore and Save; the kind cards' Supersede… and Retire…, Keep this (each side) and Move / Keep; the confirm card's write (Apply, Repair, Supersede or Retire) and Cancel; and the group confirm card's write. The list rows and the group cards (Apply high-confidence, Review, Dismiss all, Snooze 30 days) stay compact and carry the same text as a `title`. The text comes from `ui.review.actions.<kind>.<action>`, else a default per action, written from what each service does: Dismiss suppresses the suggestion for good (Restore brings it back), Snooze hides it for 30 days until the next policy run reopens it, Restore doesn't revert an applied change, Apply… writes nothing, and a `delete_entity` confirm can't be undone.
- **A guard hint on "Outdated by a fact"** (`ReviewHelper#review_guard_hint`): when the legacy guard says `context`, a line under the Guard badge and above the confirm card's replacement text (with a short note in front of the card's suggested replacement) says the observation names a version or an environment the source fact doesn't, or is a work-log entry, so old isn't wrong and Dismiss is right unless the fact really replaces it. It names the newer observation on a contradiction-fallback row.
- `ReviewPolicies::SubjectCheck::REASON_NO_SHARED_WORD`, "the facts' LLM words share nothing (one entity, no mentions)": the dismissal reason of those rows (Review & Fix only: `resolution_reason` isn't MCP output), counted on the fact_supersede line of `graph_mem:fact_keywords:review_report`.

### Changed
- **Words-unrelated pairs are skipped by fact supersede, on any one entity** (`FactKeywords::Relatedness::Comparison#words_unrelated?`). Two facts on one entity that mention no entity and share no LLM word are neither judged nor proposed unless a search term matched (`FactSupersede::Candidates` used to read the words' answer as unknown and send the pair to the judge), and `no_shared_subject` dismisses such a pending row, judged or not. A words-related pair and every contradiction row are unchanged.
- **Where agents write facts** (`skills/graph-mem-mcp-toolset/SKILL.md` "Persist", and the `persist` prompt's step 4, which said nothing about source facts before): a source fact on the entity the changed statement is about (search for it, and create it `part_of` the Project if it doesn't exist), the Project entity only for a statement about the whole project; every other fact on the most specific existing entity it is about, conventions on `<Project> Conventions`; a shallow tree, Project → Component or Feature → Task or Issue, an Issue `part_of` its component and its fix a PossibleSolution that `solves` it; search before creating. `AGENTS.md` and `docs/rules/` are unchanged.
- Docs: the UI guide (the captions, the guard hint, the skipped pairs), [docs/architecture.md](docs/architecture.md) (LLM words, Proposals, the `no_shared_subject` policy), [docs/app_settings_reference.md](docs/app_settings_reference.md), [docs/mcp_tools.md](docs/mcp_tools.md) (where facts go, and the `outdated_by_fact` skip), and the plan's As built note.

## [1.96.0] - 2026-11-27

**Dream State R1b and R1c: libraries become dependencies, and a removal fact is flagged.** A framework, gem, tool or other library type stored `part_of` a project that only uses it moves to the project's `depends_on` it, through a review row, and leaves the project's scope (its own children with it): a search filtered by the project no longer returns its libraries (one boosted by the context still finds them by name), a traversal from the Project still reaches them, and a library two projects use is one global node. Dream state queues those rows, an orphan library gets a `depends_on` suggestion instead of a parent, the orphan rule counts a Project's `depends_on`, and a project scan links a global library instead of making a project copy. A Project's graph_mem-sql script follows its `depends_on` one hop, so it still carries its libraries as rows after the swap, and the export picker lists a global library as a root. When a fact of a project says that a library the Project still depends on, or still holds as a part, was removed, replaced or dropped, dream state queues an informational review row. Plan: [dream-state-semantics-plan.md](docs/plans/dream-state-semantics-plan.md) (R1b with its Kickoff and As built notes, R1c). No change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22), no migration, and the graph_mem-sql format stays v1. What the review tools return does change: `list_maintenance_review` and `get_maintenance_reports` can return `relation_retype` rows with the operations `swap` and `add` and a new `evidence` object (for `swap`, up to three project facts, each truncated to 200 characters), and `apply_maintenance_review` can apply a `swap`, which moves a library and its subtree to the global scope. They can also return rows of the new kind `relation_review` (keys `relation_id`, `relation_type`, `from_entity_id`, `from_name`, `to_entity_id`, `to_name`, `evidence` with `observation_id`, `entity_id`, `entity_name` and `excerpt`, and `reason`), which `apply_maintenance_review` answers with a validation error ([docs/mcp_tools.md](docs/mcp_tools.md)).

**Upgrade.**
- Nothing to run.
- The `auto_apply_relation_retype` policy is off by default, so a library leaves a project's scope only when its `swap` row is applied, by an operator or by that policy once turned on.
- The default dependency-like types are `Framework, Gem, Tool, SoftwareLibrary, TestFramework` (Settings › Review policies); check them before turning the policy on.
- Before importing a script exported after a swap, swap on the target machine too (let dream state queue the rows there and apply them): on a target that still holds the library as a project member, the import adds a global copy next to it, which the queued merges then fold back ([docs/data_exchange.md](docs/data_exchange.md#known-limits)).

### Added
- **Dependency-like entity types** (`dependency_like_types`, Settings › Review policies, default `Framework, Gem, Tool, SoftwareLibrary, TestFramework`): the entity types a project uses rather than owns, comma-separated. A type matches by its canonical type (`EntityTypeMapping`), case-insensitively, so `lib`, `library`, `rubygem` and `tools` match the default; a Project never does. Saved normalized, audited, read uncached; blank turns the steps below off ([docs/app_settings_reference.md](docs/app_settings_reference.md)).
- **`relation_retype` operations `swap` and `add`** (apply, `dry_run` preview, Review card, MCP payload). `swap`: under the membership lock, in one savepoint, the library's `part_of` the Project is deleted, `Project depends_on library` is created through the validating path and the library and its own `part_of` subtree become global (`project_id` NULL), still attached to it. When a global entity holds the library's name the row is refused and an `entity_merge` suggestion is queued (the global one into the project's, same type only), plus one for each pair of the same name and type across their `part_of` subtrees (the global one's member into the library's, to apply first), after which the swap applies; a child's name taken globally refuses it naming the child, with nothing queued. `add`: `Project depends_on` an orphan library, no membership change. The payload keys stay R1a's plus `evidence`: for `swap`, the stored `part_of` edge, `old_type` `part_of`, `new_type` `depends_on`, and the entity's type and up to three project facts that say it uses or used it; for `add`, null `relation_id` and `old_type`, the edge to create, and the orphan match (score and tokens). Stale rows answer like R1a's and the Dangling policy dismisses them; undo is the generic audit undo (the `part_of` and the project scope come back; redo makes them global again). The card shows the operation, both endpoints, the scope effect ("SynthLib and its 2 children leave SynthApp's scope (they become global)") and the evidence.
- **Review policy `auto_apply_relation_retype`** (off by default, `enable_auto_apply_relation_retype`): applies `swap` rows only, never `retype` or `add`, at most 100 per run, and only when the library is still of a dependency-like type and the project has no fact that names it (held by it, its keyword path holds it, or its text names it while the path is pending) with an ownership phrase: "part of this project", "our own", "maintained here", "vendored", "forked". A name collision counts as skipped, a busy membership lock as busy (the step ends). Each run is an undoable change set.
- **Dream-state phase `dependency_edges`**, after `relation_types` and before `orphans`: one `swap` row per `part_of` edge from a dependency-like entity to a Project, 200 edges per job, with its evidence (`DependencyEvidence`: by keyword path or name with a use phrase, bounded, no LLM). A pending, applied or dismissed row isn't queued again. It writes nothing else and takes no membership lock. New run stats `dependency_edges_checked`, `dependency_cursor_id`, `dependency_swaps_queued` and `dependency_adds_queued`; the card's stepper shows the phase and a **Dependency rows queued** chip. A second pass of the same phase queues R1c's rows (below).
- **Removal-style evidence (R1c), informational `relation_review` rows.** The second pass of phase `dependency_edges` (`DreamStateCompactor::RemovalEvidencePass`, after the swaps, same job) reads each Project root's `depends_on` and each `part_of` into a Project root from an entity of a dependency-like type (a library not swapped yet; an ordinary member's `part_of` is not read), and `RemovalEvidence` finds the project's active facts (root and members) that name the edge's entity, by keyword path or text, with a removal phrase: "removed", "replaced … by", "replaced … with" (up to three words for "…"), "dropped", "no longer uses", "no longer used", "no longer depends on", "no longer needs", "migrated away from", "migrated off", "switched away from", "got rid of", "ripped out", "uninstalled". Deterministic and bounded (200 edges per job, 200 candidate facts per edge), no LLM, no membership lock. One row per relation and fact, at most three new ones per relation and run, 100 per run; a pending, applied or dismissed pair isn't queued again. The row is informational: the Review card shows the relation and the fact with **Dismiss** and **Snooze** only; apply (the Review page or `apply_maintenance_review`) writes nothing and answers the validation error "ending a relation arrives with the relation lifecycle; remove the relation by hand if it is wrong" (over MCP `category: "validation"`, with a `next_move` to dismiss or snooze it, or to delete the relation with `graph_delete`); bulk and group apply and every policy skip it, it can't be edited, and the Dangling policy dismisses it once its relation or its fact is gone. Run stats `removal_edges_checked`, `removal_cursor_id`, `relation_reviews_queued` and `dependency_pass`; the compactor card shows a **Relation reviews queued** chip. The relation lifecycle (R2) will give it an apply.
- **Scans link a global library** (`ProjectScanner::GlobalDependencies`): an item of a dependency-like type whose name a global entity of a dependency-like type holds, when the project has no entity of that name, resolves to it: no project copy and no `part_of` (containment or model-emitted), the root's `depends_on` added when missing, and its facts written with the source `project_scan:<scan id>:dependency:<project id>`. The project's scan validation covers those facts only on that shared node (`ProjectScanValidator::Scope`; never another project's facts or the node's edges), and a complete scan that no longer names the library obsoletes them. Without such a namesake the scan behaves as before.

### Changed
- **The orphan rule:** an entity a Project `depends_on` is no orphan (dream state's `orphans` phase, Explore's orphan list, `GET /data_exchange/orphan_nodes`), and phase `orphans` queues an `add` row for a dependency-like orphan instead of parenting it or queuing an `orphan_parent` row. The `still_qualifies` policy dismisses an `orphan_parent` row whose entity a Project now `depends_on`, or whose type is dependency-like. `get_graph_stats`' `orphan_count` (no facts, no edges) is unchanged.
- **Dream state's actor:** the orphan auto-parent is a change set, `compaction.auto_parent` (actor `compaction:<run id>`, undoable from System › Activity), and the auto-parent, the auto-merge and the observation dedupe write their audit rows with that actor, so every edge a run creates or changes is countable by the `compaction:` prefix (before, only the relation type sweep's audit rows carried it).
- **A Project's graph_mem-sql script carries its libraries** (`SqlExport::Scope`): for each exported Project (the roots, and the nested Projects when they are exported), every target of its own `depends_on` that is global and not a Project travels as rows with its `part_of` subtree, in the global scope, where it used to travel as a reference by name only (after a swap its facts and children didn't travel, and a target without it skipped the edge). A `depends_on` to a Project or to another project's member stays a reference, and so do a library's own `depends_on` and a member's. Nothing in the script names another project through a library: no edge from outside the export into it or its children, none from them out to another project's member or to a Project, and none of the facts another project's scans wrote onto it. An export of the library alone carries it and its subtree, with the Projects that depend on it as references. The template is unchanged: the scripts stay v1.
- **The export picker's roots are `part_of` only** (`SqlExport::Roots`, Projects › Exports and `GET /data_exchange/root_nodes`): an outgoing `depends_on` no longer makes an entity a child, so a global library is listed as a root, also when it `depends_on` another library.
- **The export leaves an inert `source-fact` tag out:** an active fact whose entity is global and not a Project (a library after its swap, a global root's member) is written without that tag, which does nothing outside a project, which the model refuses on save, and for which the import refused the whole script. The source keeps it.
- Docs: [docs/dream_state.md](docs/dream_state.md) (the `dependency_edges` phase and its removal pass, the orphan rule, the `add` rows, the swap's apply, refusals and merges, the `relation_review` rows, the actor, the stats), [docs/mcp_tools.md](docs/mcp_tools.md) (the `relation_retype` operations and payload, the `relation_review` kind and its apply error), [docs/data_exchange.md](docs/data_exchange.md) (the export's scope and roots, the tag rule, the known limit of a target that hasn't swapped), [docs/architecture.md](docs/architecture.md) (libraries and the global scope, the export's hop, the policy, R1c, the change set kind), [docs/summarization.md](docs/summarization.md#project-scans) (scan resolution), [docs/app_settings_reference.md](docs/app_settings_reference.md) and the UI guide (the Review cards, the settings, the compactor card, the export roots). The Dream State plan has "As built" notes for R1b and R1c; the vector search plan's release table names 1.96.0 (1.95.0 went to the first-run setup, #206).

## [1.95.0] - 2026-11-27

**First-run setup without a master key or a hand-made `config/database.yml`** (#206). A fresh clone builds and boots the container as it comes. The image falls back to `config/database.example.yml`. Without `SECRET_KEY_BASE` and without a master key, graph_mem generates a `secret_key_base` on first boot and keeps it in the `storage` volume. A configuration error that a boot can't fix (a wrong master key, a master key without its credentials file, a missing `config/database.yml`) now stops the container with one line naming the fix, not a stack trace. No change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22), and no migration.

**Upgrade.**
- Nothing to run for an existing setup. A local `config/database.yml`, `config/master.key` and `RAILS_MASTER_KEY` keep working as before, with the same `secret_key_base` (from the credentials), so sessions stay valid and no key is generated.
- **`config/credentials.yml.enc` is no longer tracked**, and a pull that removes a tracked file deletes the working copy. On every checkout that uses the file, before pulling:
  1. `mkdir -p ~/graph_mem-keys && cp config/credentials.yml.enc config/master.key ~/graph_mem-keys/`
  2. `git pull`
  3. `cp ~/graph_mem-keys/credentials.yml.enc config/` (it is ignored now; `git status --short config/` prints nothing)
  4. `docker compose down && bin/up --build`

  A container built without the file says `RAILS_MASTER_KEY is set but config/credentials.yml.enc is missing`. If the pull stops on "Your local changes ... would be overwritten", move the file aside first, then run `git checkout -- config/credentials.yml.enc`, pull, and copy it back.
- A new setup needs neither a master key nor a manual `config/database.yml`; `SECRET_KEY_BASE` in `.env` is optional. To replace a generated key, delete it (`docker compose exec app rm storage/secret_key_base`, then `docker compose restart app`). That signs everyone out, nothing else (no column is encrypted). Don't use `docker compose down -v` for that: it also deletes the `graph_mem_db` volume, the whole database.
- Fixed: a fresh clone's container no longer restarts in a loop on the missing `cable` database (#206).

### Added
- **A generated `secret_key_base`.** `bin/docker-entrypoint` (server command only) creates `storage/secret_key_base` when `SECRET_KEY_BASE` and `RAILS_MASTER_KEY` are both empty and there is no `config/master.key`. The file holds 128 hex characters and has mode 0600: it is written with `umask 077` to a fresh temp file (a stale one is removed first), then renamed. It is created once; a file that isn't one line of 128 hex characters (empty, blank, truncated) is replaced. The entrypoint exports the key to the server and prints `secret_key_base: generated and kept in the storage volume (set SECRET_KEY_BASE in .env to choose your own)` only when it writes one. It never prints the key.
- `GraphMem::GeneratedSecretKey`, called first in `config/environments/production.rb`, applies the same rule in every process, so `docker compose exec app bin/rails ...` (which skips the entrypoint) uses the same key. It reads the file as the entrypoint does and ignores one that doesn't hold such a key. With `SECRET_KEY_BASE` or a master key set it never reads the file.
- **A boot preflight** in `bin/docker-entrypoint`, before `db:prepare`. It prints one line on stderr and exits 1 when:
  - `RAILS_MASTER_KEY` doesn't decrypt `config/credentials.yml.enc`, a key of the wrong length included. A short `bundle exec ruby` check decrypts the file without booting the app.
  - `RAILS_MASTER_KEY` is set but the credentials file is missing and `SECRET_KEY_BASE` is empty.
  - `config/database.yml` is missing.

  `restart: unless-stopped` stays, so every restart logs the fix.

### Changed
- The Dockerfile's build stage copies `config/database.example.yml` to `config/database.yml` when the build context has none; a local file is kept as it is. `bin/setup` makes the same copy for native development (its commented-out block named a `database.yml.sample` that doesn't exist).
- `docker-compose.yml` passes `SECRET_KEY_BASE: ${SECRET_KEY_BASE:-}`, and `RAILS_MASTER_KEY` becomes `${RAILS_MASTER_KEY:-}`. The value is unchanged; compose just no longer warns when `.env` has no key. An empty `SECRET_KEY_BASE` counts as unset, in the entrypoint and in Rails: Rails 8.1 would take `""` as an invalid key instead of reading the credentials.
- `config/credentials.yml.enc` is no longer tracked and is now in `.gitignore`, next to `config/master.key`. The tracked copy was a shared file that no new setup needs; each setup that wants Rails credentials makes its own.
- Docs. In `docs/quick_setup.md`, step 1 copies only `.env` (`SECRET_KEY_BASE` optional), and step 2 is now an optional route to your own Rails credentials. Its troubleshooting table covers the new messages, and the cable-error row stays for images built from an older checkout. `.env.example` has `SECRET_KEY_BASE=`, and `RAILS_MASTER_KEY` is marked optional. The README Quick Start and configuration table say the same. `docs/troubleshooting.md` notes that current images no longer hit the cable error, and `docs/development.md` notes that native development needs no key.

## [1.94.0] - 2026-11-26

**graph_mem-sql**, the new export and import format, which replaces the retired JSON export and upload: one self-contained SQL script that syncs a project from a source machine to a target machine. It adds what the target is missing, updates what is older (newer `updated_at` wins, a tie stays local), deletes nothing, and either commits everything or nothing. It keeps what the JSON export loses (observation status, perspective, supersede links, entity descriptions), is checked by a validator and by guards before anything is written, and is followed by a job that does what the raw SQL skipped (embeddings, trust scores, keywords, review rows). Projects › Exports writes it (every export is one, and the sync endpoint returns it), Projects › Imports takes it (and only it), and `graph_mem:export_sql` / `graph_mem:import_sql` run it from a shell. The reference is the new [docs/data_exchange.md](docs/data_exchange.md). No change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22), and no migration.

**Upgrade.**
- Nothing to run.
- **The JSON export and the JSON upload are retired** (no deprecation period). Projects › Exports writes graph_mem-sql scripts only, and Projects › Imports takes scripts only: a `.json` file is refused with a pointer to the SQL export (and to `bin/rails graphify:import` for a Graphify `graph.json`).
- **`GET /data_exchange/export` no longer defaults to JSON.** A script that calls it without `format` now gets the graph_mem-sql script (`application/sql`, an attachment named `graph_mem_export_<time>.sql`), not the GraphMem JSON tree, and `format=json` answers 400 with `{"error": "The JSON export was retired in 1.94.0: use the graph_mem-sql script (format=sql, the default)"}`. The script carries a Project with its members, or a global root: a root that is a member of a project answers 422 with the reason (export its Project instead), as `format=sql` did. Import the file on Projects › Imports or with `bin/rails graph_mem:import_sql FILE=…`. Authentication is unchanged.
- Nothing carries over from the JSON exchange: an old JSON export's download answers 410, and a JSON import review left open answers 404. Past exports and imports stay in their histories.
- **An SQL import has no one-click undo** (it writes no change set, only audit rows with the old and new values). Take a backup first (System › Backups); the import preview says so too.

### Added
- **graph_mem-sql, a self-contained SQL script that syncs a project between machines** (PR 1 of the SQL exchange plan: services and rake tasks, no UI yet). `bin/rails graph_mem:export_sql[SynthPrj] [OUT=path] [NESTED=0]` writes the project (its `part_of` members, nested Projects and their members by default), every observation (status, perspective and supersede/outdated links included, one per entity and content) and every relation with an end in it; the other end of a crossing edge travels as a reference by name. Ids travel only as staging keys; no embedding, keyword, trust score or cloud column is written, and the header names no host or path. `bin/rails graph_mem:import_sql FILE=path [DRY_RUN=1]` validates the file, then merges it in one transaction under the membership lock: what is missing is added, a row that differs is updated only when the incoming `updated_at` is later (a tie is kept local), aliases are always unioned, a newer `part_of` parent moves the existing edge, nothing is deleted. A project member with no match in its project claims a global namesake of the same type, as the JSON import does: when the global entity has no owned `part_of` parent (a reference stub's park edge doesn't own; the edge is moved to the incoming parent), it and its `part_of` subtree are stamped into the project, unless a name of that subtree is already taken there. A namesake with an owned parent, of another type, a Project, or a reference stub another project also declares is never claimed: a copy is inserted and the report says why. It prints the counts per table and action (claimed rows included) and every affected row, writes one `audit_logs` row per created or updated row (actor `sql_import`) and one completed `import` operation row; a dry run rolls all of it back. Relation types are canonicalized with the target's mappings, except that a variant of `part_of` that SQL doesn't read as `part_of` keeps its spelling (the next relation-type sweep queues it for review, as for any such row). The script stamps project membership itself and refuses, rolling everything back, a `part_of` cycle, a second parent, a member whose project doesn't match its parent, a Project/non-Project name clash, a target schema older than the script's or newer than its format supports, or a busy membership lock. New and changed rows keep `embedded_at` NULL for the embedding backfill; nothing embeds under the lock. The same file also runs by hand (`mariadb --table <database> < file.sql`) with the same result, without the relation-type canonicalization; run it so only on a file you exported yourself, and never with `--force`. No change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22), and no migration.
- The validator refuses, before anything runs, a file over 50 MB (before reading it), an unknown format version, a body that doesn't match its sha256, a fixed part that differs from this app's template (the pinned `sql_mode` line included; it never has `NO_BACKSLASH_ESCAPES`), and anything in the data part but `INSERT INTO gm_stage_<table>` statements of the template's columns made of `NULL`, numbers and quoted strings: an executable comment (`/*!`, `/*M!`), a comment of any kind, a raw line break or quote inside a string, or a backslash escape `connection.quote` doesn't write.
- The script itself refuses, before writing anything and naming the field and the row, a staged value the models would refuse (the SQL path skips their validations): a blank name, entity type, content or relation type (Unicode whitespace counts as blank, as in Rails), a Project root typed `Project` only case-insensitively, an observation status or perspective outside its list, a confidence outside 0..1, a negative weight, a `valid_until` before `valid_from`, tags that aren't an array of strings, properties that aren't an object, and, after the merge, a new or retagged source fact outside a project; and a `created_at` or `updated_at` more than a day ahead of the target's UTC clock, which would otherwise win every newer-wins compare until that date. An `outdated_by` link the model would refuse (to an observation that isn't a source fact of the same project, for one that lost its tag after outdating it, or on an active row) is dropped instead: the row keeps its status, `obsoleted_at` and reason, as the fact supersede fallback and GC leave such a row, and the report lists the link as a `dropped_link` with the reason.
- **The SQL import on Projects › Imports** (PR 2 of the SQL exchange plan). The import page takes a graph_mem-sql script (JSON files were retired, see Removed): the file is validated, refused with the validator's reason when it must not run (up to the validator's 50 MB cap), then dry-run. The preview shows the counts per table (new, claimed, updated, unchanged, kept local, skipped), the entities matched by alias or claimed from global (or inserted, and why), the skipped links and the `outdated_by` links the merge dropped (the model would refuse them), each with its reason, and every affected row, filterable by table and action, and recommends a backup first (System › Backups), since an SQL import has no one-click undo. Execute validates the stored file again before it runs it; a guard's refusal (a Project name clash, a busy membership lock) shows on the page and nothing is written. Once the run has committed the upload is removed, so a second Execute can't import it again, and an error after the commit opens the report saying the import was written and what didn't happen (never "nothing was written"); `graph_mem:import_sql` says the same and exits with an error. The report keeps the counts, the notes, the affected rows (entities link to Explore) and the follow-up's outcome; the history lists SQL imports with their counts.
- **`SqlImportFollowUpJob`**, queued after every SQL import the app or `graph_mem:import_sql` runs, once it committed and released the membership lock, for the rows it wrote (from its operation record, or its audit rows past the 5,000-row cap): the embedding backfill (after a connection check; while another backfill holds the embeddings lock it runs again, up to five times), trust scores, keyword paths and Outdated-by-a-fact for each new source fact or fact that gained the tag, as the model callbacks would have, then review rows (source `sql_import`): `entity_merge` for a written entity that shares a name or an alias with another entity of its type in its scope, scored with the merge evidence, and `delete_observation` for a new fact within the import duplicate distance of an active fact the entity had before the import, read from the stored embeddings (new facts are not compared with each other, so a fresh project import doesn't propose pairs the source may have reviewed). When the embedding service is down the report warns how many new facts that check couldn't compare; on an install without vector columns it says so as a hint. The review policies run when a row was seeded, and dream-state compaction starts (or resumes) only then. The stale scan's contradiction pass also scans the entities whose facts an SQL import added or changed, since those keep the source `updated_at`. Nothing in it embeds under the membership lock. When the job can't be queued (the queue database is down), the import still counts as done: its operation records the follow-up as failed with the error, and the report and `graph_mem:import_sql` show that and how to recover (the scheduled jobs embed the rows and fill their keyword paths; the trust scores and review rows need the follow-up queued again).
- **Run full maintenance now** on the SQL import preview and report (off by default), and `FULL=1` on `graph_mem:import_sql`: once the follow-up ends, "Run all scheduled jobs now" starts with trigger `sql_import` (System › Background jobs names it), instead of the follow-up's own compaction, and after a failed follow-up the report's button starts it at once; when a run is already going nothing new starts and the report says so.
- **Export as a graph_mem-sql script** (PR 3 of the SQL exchange plan). Projects › Exports writes a graph_mem-sql script (the JSON export was retired, see Removed), its format kept in the export's operation details (the existing `export` type); `ExportJob` writes `export_<uuid>.sql` through `SqlExport::Writer` (one progress step per staging table), and the download is an attachment named after the first root (`synthprj.sql`, `synthprj_plus_2.sql` for three roots) with content type `application/sql` (the registered type, RFC 6922; `text/plain` would be shown inline by some browsers instead of saved). A script exported here imports on Projects › Imports as is.
- `GET /data_exchange/export` returns the script (`graph_mem_export_<time>.sql`, `application/sql`), by default and with `format=sql` (see the upgrade note); an unknown format answers 400, and an unknown id or a member of a project 422 with the reason. Authentication is unchanged.

### Changed
- One trust-score recompute, `ObservationTrustRecompute`, serves the JSON import, the SQL import's follow-up and the relation hook (the JSON import and `MemoryRelation` each had a copy).
- The Cloud toggle on the Projects page saves without touching the project's `updated_at` (validations, callbacks and the audit row as before), so `updated_at` stays a content timestamp for the import's "newer wins"; a spec pins that the derived writers (embedding store, keyword path, LLM words, trust recompute, counter cache and its repair, membership backfill) leave it alone too.
- `GraphMem::SqlStatements` holds the DELIMITER-aware statement splitter that `ScanProfile::StructureLoader` used, now shared with the graph_mem-sql template.
- Docs: [docs/data_exchange.md](docs/data_exchange.md) is new: what graph_mem-sql is and what became of the JSON export, the source machine to target machine recipe, the format reference (header, staging tables, fixed sections, format and schema versions, the pinned `sql_mode`), the merge rules, the guards, hand runs, the known limits and the sync endpoint's `format`. The UI guide covers Projects › Exports and Projects › Imports (scripts only), the architecture page lists the SQL exchange components, and the troubleshooting guide explains an import refusal and the near-duplicate check's "could not run" notes. The SQL exchange plan is marked done and moved to `docs/plans/done/` with an "As built" section; the Dream State and vector search plans' order tables name 1.94.0 as shipped.

### Removed
- **The JSON export** (the GraphMem JSON format was a preliminary backup tool, and the graph_mem-sql script replaces it; no deprecation period). Projects › Exports has no format choice: every export is a graph_mem-sql script, and a hint on the form says what it writes. `ExportJob` writes only the script; a row whose details say `json` fails with "The JSON export was retired in 1.94.0", and a row that names no format is written as a script (the job records the format on it). An export row from before (format `json`, or none, as rows made before the format choice were) shows as **JSON (retired)** in the history and on its page, with no download link; its download answers 410 with a page saying so. The hourly cleanup still removes leftover `export_<uuid>.json` files. On the sync endpoint, `GET /data_exchange/export`, the script is the default and `format=json` answers 400 (see the upgrade note). `ExportStrategy` is gone; its root list, which the export picker and `GET /data_exchange/root_nodes` show unchanged, is `SqlExport::Roots`.
- **The JSON file upload on Projects › Imports.** The page takes graph_mem-sql scripts only. A JSON file (a GraphMem export or a Graphify graph.json: its name ends in `.json`, or it starts with `{` or `[`) is refused on the form (422, nothing stored or written) with "JSON imports were retired in 1.94.0, so this page takes graph_mem-sql scripts only: export the project as an SQL script (Projects › Exports, or bin/rails graph_mem:export_sql) and import that file. A Graphify graph.json goes through bin/rails graphify:import."; any other file goes to the validator, which refuses what isn't a script with its reason. The upload limit is the validator's 50 MB (it was 64 MB for JSON). The reviewed JSON flow is removed: its review page with the match and parent choices, the project-name field for a graph.json, its execute and record, the `import_decision` Stimulus controller, `ImportDecisions`, `ImportReviewService` and the JSON files of `ImportSession`; a review left open answers 404. Past JSON imports stay in the history and open their report. `graphify:translate` still writes the translated payload, to inspect, and its closing hint now points to `graphify:import`.
- **Kept:** the JSON import engine, which `graphify:import` and `rails_ast:import` run headless: `ImportMatchingStrategy`, `ImportExecutionStrategy` and `GraphifyImporter`, with `ImportEntityResolver` (also used by `graph_write` and the project scans, their skeleton writer included) and `ImportObservationDuplicateDetector` (also used by the scans' fact de-duplication and Explore's observation edits). Specs that reached the engine through the upload now call it directly. `ImportMatchingStrategy#available_parents`, which nothing called, is removed. No change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22; no tool or resource used the JSON export), and no migration.

## [1.93.5] - 2026-11-25

Steps 0 and 1 of the MariaDB vector search plan. A row without a current embedding (`embedded_at` NULL: new, or edited and waiting to be re-embedded) is no longer scored or compared on its vector column, where a new row's zero-vector placeholder read as distance 0, and an opt-in bench plus EXPLAIN, recall and filter-hazard specs measure the vector index before any query is changed. The bench and the specs change nothing at runtime; no change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22), and no migration.

### Fixed
- **An unembedded observation got the top vector score.** With the vector indexes installed (the committed schema, or `embeddings:add_indexes`), a row that has no embedding yet holds a zero-vector placeholder, and MariaDB's cosine distance to it is NaN, which the client reads as 0. `ObservationRelevanceRanker` turned that into a vector similarity of 1.0, the maximum, so a fact still waiting for its embedding ranked above embedded ones in `summarize`, `rank_observations` and the observation order of `get_entities` and `traverse_graph`. An observation without a current embedding (new, or edited and waiting to be re-embedded) is now scored on its tokens alone, and that is the only change in the order of those results. An edited fact keeps its old vector until it is re-embedded; it used to be scored on that old vector, and is now skipped by the vector score, the summarizer's contradiction marks and the merge pass until its new embedding lands. The guards that skip unembedded rows read `embedded_at` instead of the vector column: the ranker (on the loaded record and on the row), the summarizer's contradiction marks, `ContradictionDetector`, dream state's merge pass (`EntityMergeEvidence`, which the tree walk calls for every entity) and `suggest_merges` (the MCP tool and `GET /api/v1/maintenance/suggest_merges`). The summarizer and the merge pass ran a distance query on a placeholder before (it matched nothing); the detector and `suggest_merges` already left placeholders out. No change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22), and no migration.

- The contradiction auto-resolve policy checked that both facts had an embedding with `embedding IS NOT NULL`, which a zero-vector placeholder passes; the NaN distance then read as 0.0, inside the distance cap, so a contradiction row naming an unembedded fact could be auto-applied. It now checks `embedded_at`. Its pairs normally come from facts that are embedded, so this was latent.

### Added
- **`bin/rails graph_mem:vector_bench`**, an opt-in bench run by hand (never in CI) for the MariaDB vector search plan. It seeds synthetic clustered vectors (5% zero-vector placeholders, `SynthEntity…` names, 10 types) into a scratch database it creates and drops (`graph_mem_vector_bench`; it refuses production, any database of `config/database.yml` and a database it didn't make), installs the VECTOR KEYs through `EmbeddingIndexManager`, and prints Markdown: search latency per channel (today's exact queries and the raw index shape), recall of the index against exact, the rows a one-type filter keeps, and the write cost of single-row inserts and embedding writes with and without the VECTOR KEYs. See `docs/development.md` ("Vector index bench"). No runtime change.
- Specs for the vector index on a clustered fixture of 1,000 entities and 1,000 observations, seeded once per group inside a group-level transaction that is rolled back: which vector queries can use the index (none today, per EXPLAIN, with a control for the shape that does), the index's recall@10 against exact (a measured floor; the plan's bar is a skipped example until step 2 tunes the index path) and the filter hazard (with a one-type filter the index finds fewer of the exact rows, the reason filtered searches stay exact). Gated on MariaDB 11.8+.

### Changed
- `spec/db/zero_vector_distance_spec.rb` pins MariaDB's handling of the zero vector (a `<` comparison on its distance is false while `>=` is true, and arithmetic on it raises ERROR 1690), gated on MariaDB 11.8+, so a release that changes it shows up. The shared context `zero-vector placeholders` (`spec/support/zero_vector_helpers.rb`) checks that the test database has the index install the specs rely on; the committed schema has it, so nothing is installed or dropped.
- `docs/architecture.md`, `docs/summarization.md` and `docs/dream_state.md` say how unembedded rows are scored and compared, and the MariaDB vector search plan marks steps 0 and 1 done, with the bench's numbers at 10k and 50k rows and a correction to its query table: a subquery vector doesn't keep the index out, the `HAVING` does.

## [1.93.4] - 2026-11-24

The official MCP Ruby SDK moves to 1.11.0, and the compat harness to the MCP reference servers release v2.5.0. Two answers to malformed MCP requests change; no change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22), and no migration.

### Changed
- `resources/read` without a string `uri` is refused as invalid params (-32602) before any resource is looked up; without params it was an internal error (-32603) (mcp 1.11.0).
- A request whose integer id is beyond 128 bits is refused as an invalid request (-32600, HTTP 400 on /mcp) instead of answered (mcp 1.11.0).
- The compat harness's reference baseline is the MCP servers release v2.5.0 (Everything 2.3.1, Memory 2.2.1; TS SDK still 2.4.0).

### Dependencies
- `mcp` 1.10.0 → 1.11.0. A generic `bundle update` changed nothing else.

## [1.93.3] - 2026-11-24

The membership lock is never held across an embedding call now. Merges, `graph_write`, the review and Find & supersede applies, `POST /api/v1/bulk` and the import's semantic de-duplication all made their embedding calls inside the lock (1.93.2 left that open); they embed after it, and the import before it. The spec suite gets a guard that fails an example which embeds under the lock, and the `regexp_parser` hold is lifted. No change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22), and no migration.

**Upgrade.**
- Nothing to run.

### Fixed
- **The membership lock was held across embedding calls.** Inside `ProjectMembership.with_membership_lock` the models' inline embeddings are now deferred: `MemoryEntity` and `MemoryObservation` hand their record to `EmbeddingService.defer_inline_embedding`, and when the outermost lock block exits, after its `RELEASE_LOCK` and on every exit including an exception, each deferred record is re-read and embedded. A row that was rolled back is gone and skipped, one that is already embedded is skipped, and a failure logs `EmbeddingService: deferred embedding of X#id failed: …` and leaves the row for the embedding backfill, as a failed inline embedding always did. A nested lock block flushes nothing, and the suppressed bulk paths (imports, dream state, the JSON rake tasks, undo) are unchanged. An interactive write is still embedded before the call returns. Fixed paths: `merge_into` (REST `merge_into`, `graph_delete` `merge_entities`, the Explore merge, a review `entity_merge` row, the data-exchange `merge_node`, `data:merge_entity`), `graph_write` (entity creates, their observations and `create_observation`; also the MCP tool and `tools:create_relation`), a review `fact_supersede` apply, Find & supersede and REST `POST /api/v1/bulk` with a `part_of`. Measured on the test database with a simulated 50 ms per embedding call (median): the hold of a `graph_write` create of one entity and two facts went from 178.6 ms to 15.9 ms, of a `merge_into` from 63.6 ms to 11.4 ms, and of an import of 20 paraphrased facts from 1,089.9 ms to 39.2 ms.
- **The import's semantic de-duplication embedded inside the lock.** The import now embeds the distinct observation texts it will need before it takes the lock, all of them, one embedding call per text: only those of nodes that can land on an existing entity whose facts it compares semantically, minus the exact matches a pre-read finds. It still fails, writing nothing, when the embedding service is unavailable: the failed call stops the import before it takes the lock, with the same "Semantic observation de-duplication unavailable: Embedding service is unavailable: …" error as before, in the import's report, its history entry and the rake tasks' output. Under the lock the detector only looks a vector up and never makes an embedding call. A text the pre-read missed (an entity or a fact changed between the read and the lock) is matched exactly, and the import logs one line: `ImportExecutionStrategy: Semantic observation de-duplication matched N fact(s) exactly only: N whose text was not embedded before the import` (see `docs/troubleshooting.md`).

### Changed
- **The spec suite fails an example that embeds under the membership lock.** `spec/support/embedding_lock_guard.rb` checks every `EmbeddingService` embedding call, the real client and the `:with_test_embeddings` stub alike, against `ProjectMembership.membership_lock_held?` (new), and fails the example with the caller's frames and the fix. Run against the code before this release it failed 99 examples in 34 files. No tag turns it off. `:with_test_embeddings` now stubs below `embed` and `embed!` (at `embed_with_retries`), `record_embedding_calls!` records each call with the lock state, and a detector double must answer `precompute!` and `fallback_warning`. A spec that stubs `embed`, `embed!` or `embed_entity` itself bypasses the guard. See `docs/development.md`.
- `ChangeSetUndo`'s re-embed after its lock goes through the same `EmbeddingService.embed_missing` as the deferral.
- `docs/` describe the above (architecture, dream state, development, troubleshooting, the UI guide and the settings reference), and the `part_of` membership plan marks its three follow-ups fixed. The plans are renumbered: the mcp 1.11.0 bump moves to 1.93.4 and the MariaDB vector search steps 0 and 1 to 1.93.5.

### Dependencies
- The `regexp_parser < 2.13.2` hold in the Gemfile is lifted: regexp_parser 2.13.1 → 2.13.4. 2.13.2 broke json_schemer 2.5.0 at load; 2.13.4 loads with it, and the MCP servers, the tool schemas and the snapshots pass. `mcp` stays pinned at 1.10.0 for its own release (1.93.4) and prism stays below 2.x.

## [1.93.2] - 2026-11-24

The rest of the `part_of` writers keep an entity's project in step: project scans (their validation, the scanner's own edges and the guided scan), the rake tasks, dream-state compaction and the integrity sweep. Dream state and the scanner also follow the lock-order rule now: the membership lock is taken before any transaction and never held across an LLM or network call. The release also moves the toolchain to Ruby 3.4.13 and updates the gems. No change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22), and no migration.

**Upgrade.**
- **Rebuild the container.** The image builds on Ruby 3.4.13 (`ruby:3.4.13-slim`). Developers install Ruby 3.4.13 and a `graph_mem` gemset for it, then run `bundle install` (`rvm install ruby-3.4.13`, `rvm use ruby-3.4.13@graph_mem --create`); a gemset belongs to one Ruby, so the 3.4.12 one isn't reused. See [docs/development.md](docs/development.md#step-2-install-dependencies).
- **`bin/rails data:merge_entity` now refuses** entities of different types (it used to merge across types), a Project root and a name that would collide where a child or the target moves, and merges nothing then. A merge it does make is an undoable `merge` change set (actor `rake:merge_entity`), with the 1.93.1 rule: the target keeps its own parent, and the source's children move to the target.
- **A merge survivor in dream state is re-embedded by the backfill.** The auto-merge no longer re-embeds the survivor inline (that would hold the membership lock across a call to the embedding service); the compactor enqueues the embedding backfill once each auto-merge has committed instead. Until it runs, the survivor has no embedding and doesn't show in vector search.

### Changed
- **Dream state takes the membership lock before its transactions.** The `orphans` phase (an orphan's auto-parent) and the `tree_walk` phase (an auto-merge) took the lock inside the compactor's per-entity transaction, which `DreamStateCompactionJob`'s `run.with_lock` wraps in a transaction of its own: the order the lock comment says deadlocks against the backfill. The lock is now taken around each entity's transaction and, in the job, around `run.with_lock`. A batch is one entity by default (`DREAM_STATE_BATCH_SIZE`); the measured hold is 23 to 52 ms per batch. A lock that stays busy re-enqueues the job a minute later instead of failing the run.
- **Scans sync a model's `part_of` after the reconcile commits.** The reconcile creates the edge without moving the child's project (its transaction runs LLM and embedding calls, so the lock can be neither inside nor around it); afterwards the scan takes the lock once and syncs each child, one transaction per child. A scan whose model emits no `part_of` takes no lock. Measured on a synthetic scan profile: two lock acquisitions, none inside a transaction, the longest hold 8.8 ms. The guided scan creates the edge and syncs under the lock in one savepoint.
- **A scan whose `part_of` collides keeps the entity under the scanned project.** The model's edge is deleted (audited) and replaced by a containment edge to the project root, and the scan's errors read "Project scope conflict for X: …; kept under <root>". When the lock stays busy the scan's stamps stay and the errors say "Project scope not synced for N part_of edge(s): …; run bin/rails graph_mem:backfill_project_ids".
- **Rake tasks keep membership in step.** `data:merge_entity` goes through `NodeOperationsStrategy#merge_into` (see Upgrade). `tools:create_relation` goes through `GraphWriteService.execute_one`: the type is canonicalized, a `part_of` passes the one-parent and no-cycle rules and syncs the child under the lock, and an existing relation is reported as a duplicate. `data:migrate_json` and `data:append_json` run under the membership lock, taken before anything is written, with inline embeddings suppressed, then run `ProjectIdBackfill` (printing its report) and enqueue an embedding backfill. A name collision in that backfill aborts with its conflict hint: the stamps roll back and the rows the file added stay.
- `GraphIntegrityService#repair_dangling_relations` counts only the relations it actually deleted in `dangling_relations_removed`.
- The code map skeleton's `part_of` edges carry a comment saying why they need no sync, and the lock-order comment in `ProjectMembership` lists every path that takes the lock.
- `docs/` describe all of the above (architecture, dream state, summarization, development and troubleshooting), and the `part_of` membership plan, now complete, moves to `docs/plans/done/` with its PR 2 as built and the follow-ups it found and left (the embedding service call under the lock in `merge_into` and in `graph_write` entity creates; three files over 500 lines).

### Fixed
- Project scan validation deleted a `part_of` to another Project root with no lock and no sync, so the child kept that project's stamp with no path to it. It now goes through `RelationMembershipWrite.destroy!`; a name collision where the child would land keeps the edge and is recorded in the validator's errors ("Failed to delete relation N: cannot move …").
- A scan's model `part_of` took the membership lock inside the reconcile transaction, and a collision left the edge behind with the child's old project. The guided scan did the same in two statements. Both are fixed (see Changed).
- Dream-state orphan parenting and auto-merge took the membership lock inside a transaction (see Changed).
- The integrity sweep deleted a dangling `part_of` (an endpoint row gone, possible only with foreign key checks off) with no sync, so a surviving child kept the gone parent's project. It now deletes through `RelationMembershipWrite.destroy!`; a name collision keeps the edge for the next sweep and logs a warning.
- `data:merge_entity` re-pointed relations with `update_all`: no validation, no audit, no undo, a possible second `part_of` parent and a stale project. `tools:create_relation`, `data:migrate_json` and `data:append_json` wrote `part_of` edges with no lock and no sync (see Changed).
- `spec/jobs/change_set_prune_job_spec.rb` failed alone with `uninitialized constant Fugit`: it now requires `fugit`, like its siblings.

### Dependencies
- Ruby 3.4.12 → 3.4.13 (`.ruby-version`, `.versions.conf`, the Dockerfile, the CircleCI images, the Cursor setup, the stdio runner, the MCP compat harness defaults, `AGENTS.md`, the README and the docs). Past compat runs and plans keep the version they ran on.
- `bundle update`: brakeman 8.1.0 → 8.1.1 (CI's `bin/brakeman` runs `--ensure-latest`, which failed `scan_ruby` on `main`), addressable 2.9.2 → 2.10.0, dry-logic 1.6.0 → 1.6.1, json 3.1.0 → 3.2.0, rack 3.2.8 → 3.2.9, selenium-webdriver 4.53.0 → 4.54.0.

## [1.93.1] - 2026-11-24

The writers that change a `part_of` edge now keep an entity's project in step with it. An entity's project is derived from its `part_of` parent chain, and several paths left it behind: deleting an entity, merging two, the operator's relation repair, scans and imports. This release fixes those paths, adds a drift report that shows what is out of step, repairs existing drift once on upgrade, and adds a spec-suite check so a writer can't forget again. No change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22).

**Upgrade.**
- The migration `RepairMemoryEntityProjectIds` runs the project repair once at `db:prepare`. It changes data only (no schema change), logs the drift counts before and after, and never fails the deploy over a refused repair: on a name collision, a busy membership lock or a `part_of` edge the repair would add being refused it logs why, leaves the data unchanged and completes; fix the cause, then run `bin/rails graph_mem:backfill_project_ids`. Any other error fails the migration as usual. To see what it will do first, run `bin/rails graph_mem:backfill_project_ids[dry_run]` before upgrading (it writes nothing). The repair attaches a stamped tree whose chain is consistent to its project's root with one `part_of` edge (one undoable change set, `maintenance.membership_repair`) and clears the other stamps with no path. `down` does nothing: those edges are the one change set, which System › Activity can undo.
- An import now follows the `part_of` edges to decide where a new node goes. Only nodes linked to the import's root Project by a child-to-parent `part_of` chain are created in the import's project. Every other declared node is created global when absent. That covers a `depends_on` child (which exports place in the tree), anything below it, and any root node after the first. Every declared node, linked or not, is still matched by name in the import's project first, then globally, so a node an earlier import put in the project (which the repair above attaches to the project's root) is found again on re-import instead of copied. One the project doesn't hold now merges into an existing same-named global entity instead of getting a project-scoped copy, and the preview matches what the import writes.
- A scan now adds a containment `part_of` edge to the project root for every entity it reconciled that the model left without a parent, and counts it in `relations_created`. A rescan's validation therefore covers those entities too: an old scan fact that names neither the entity nor the project is retired.

### Added
- **Drift report.** `ProjectIdBackfill.drift` reads, without writing, where the stored project stamps and the `part_of` edges disagree: `wrong_project`, `stamped_without_path`, `path_without_stamp` (repaired by the backfill), `reached_by_two_roots` and `several_parents` (only reported), with the offending entity ids. `bin/rails graph_mem:backfill_project_ids[dry_run]` and the run itself print it ("drift before the run"), then how many stamps are (or would be) repaired by attaching a tree and how many cleared.
- **The backfill repairs toward the stamp.** When every entity up an owned `part_of` chain carries the same project stamp and the chain's top has no parent, the top gets one `part_of` to that project's root (marked `properties.source: "project_id_backfill"`); only the other stamps with no path are cleared, as before. The edges are one change set per run, `maintenance.membership_repair` (actor `maintenance:project_id_backfill`, shown in System › Activity); undoing it deletes them and the trees go global.
- **Scan containment** (`ProjectScanner::Containment`): the edge is marked `properties.source: "project_scan:<scan_id>:containment"` and `properties.scan_id`, goes through the model (audited) inside the scan's transaction, and is skipped on a dry run. A parent the model emitted is kept.
- **The merge dialog and the review preview say what happens to the source's parent edge**: the target keeps its own parent and the source's edge is dropped, or the target has none, takes the source's and moves with its subtree into that project.
- **The review preview of a `delete_entity` row says where the entity's children go** ("2 child entities move under 'Alpha Service' (#4)"), and warns "Refused: …" when a name is taken there.
- **The membership drift guard** (specs): after every example except system specs, the suite fails when the graph drifted (`spec/support/membership_drift_guard.rb`, about 2% of the suite's time). `fs_member!` builds project members with consistent membership; `membership_drift: :allowed` opts an example out. See `docs/development.md`.

### Changed
- **Deleting an entity moves its `part_of` children up.** On every path (REST `DELETE /api/v1/memory_entities/:id`, MCP `graph_delete` `delete_entity`, a `delete_entity` review row, the data-exchange `delete_node`) the children move one level up, under the deleted entity's own parent, with their subtrees, and stay in the same project; with no parent they become global. A name already taken in the scope they move to refuses the delete with nothing changed, answered as each path's usual error. A child parked by a reference stub is not moved. The data-exchange `delete_node` used to make the children global even when the node had a parent; it now moves them up, and its message says where they went. Entity deletes are still not undoable.
- `graph_delete`'s `summary.relations_deleted` is net of the edges that re-parenting the children creates.
- **Merge keeps the target's parent.** For operator and agent merges alike (MCP, REST `merge_into`, Explore, a review row, data exchange, the dream-state auto-merge): the target keeps its own relationships and its parent, and every `part_of` child of the source moves to the target. The source's own parent edge is dropped when the target already has a parent (or re-pointing it would make a cycle; undo restores it), and taken by the target when it has none, which moves the target and its subtree into that parent's project. A merge that would put a name where it is already taken is refused with nothing merged: `422` on REST `merge_into` and in Explore, a failure reason on a review row.
- **Repair relation duplicates** (System › Background jobs) takes the membership lock, deletes the extra parents in one transaction and syncs each child to the parent it keeps. A name collision rolls the whole repair back: "Relation repair refused, nothing was deleted: …". The nightly integrity path is unchanged: it deletes no `part_of` edge and queues review rows.
- **Imports follow the `part_of` edges for the scope of a new node** (see Upgrade); the import review (`ImportMatchingStrategy`) looks nodes up in the same order, the import's project first.
- **Scan profile**: `isolated_entities` and `root_only_entities` read the model's relations only, leaving out the scan's own containment edge. An isolated entity is one the model left unconnected; a root-only one is connected to the root alone by relations the model emitted. Numbers from earlier releases aren't comparable.
- `docs/` describe all of the above, and the plans are renumbered: the `part_of` membership plan's PR 1 is this release and its PR 2 is 1.93.2; the mcp 1.11.0 bump moves to 1.93.3 and the MariaDB vector search steps 0 and 1 to 1.93.4.
- The contradiction auto-resolve plan (shipped in 1.92.0) is done and moved to `docs/plans/done/`.

### Fixed
- `DELETE /api/v1/memory_entities/:id` answers a documented `422` (and nothing is deleted) when a child's name is taken where it would move, when the membership lock stays busy, and for a Project root that still has members, which was a `500`.
- Deleting an entity left its `part_of` children with the deleted entity's project although no path reached it; they now move up (see Changed).
- Merging an entity under another project into a target left the target with two `part_of` parents, and a target with no parent kept a stale project after taking the source's. Undoing a merge now syncs the target too.
- The operator's **Repair relation duplicates** deleted parents with no lock and no sync, so each child kept the project of the parent that was removed.
- The project_id backfill cleared every stamp with no `part_of` path, even when the entity sat in a consistently stamped tree that only lacked its edge to the project root; it now attaches that tree (see Added).
- An import stamped a `depends_on` child of the tree, and everything below it, into the import's project with no `part_of` path to its root; a scan did the same for entities the model left without a parent. Both now leave no stamp without a path (see Upgrade).
- `DELETE /api/v1/memory_relations/:id` of a `part_of` relation (any case, e.g. `Part_Of`) takes the membership lock and syncs the former child: it and its subtree leave the project, usually back to the global scope. A name already taken there, or a busy lock, answers `422` (now documented in the API spec) and nothing is deleted. Other deletes are unchanged.
- The operator's data-exchange actions do the same for `part_of`: retyping a relation into or out of `part_of` checks the create-time rules (one parent, no cycle) and syncs the child, deleting a relation syncs its former child, and **Delete duplicate relations** syncs the child of a `part_of` it deletes. A refusal leaves everything unchanged.
- A `relation_retype` review row whose entity already has a `part_of` parent could never be applied: Apply was refused as a second parent and the preview offered only Cancel. The row now offers the two real choices: **Move under** its target (the old parent edge and the variant are replaced by the new `part_of`, and the entity and its subtree follow; the preview says whether the project changes, and a cycle or a name collision is refused) or **Keep** the current parent (the variant becomes `relates_to`, merged into an existing `relates_to` with the sweep's rule). Both are undoable. Over MCP, `apply_maintenance_review` takes the choice as `action_params.parent_choice` (`"move"` or `"keep"`) and answers a validation error naming both without it; the row's `reason` says when the choice is needed. A row whose entity has no other parent applies as before.
- A `reparent_entity` or `orphan_parent` review row refused by a name collision left the entity's parent edge moved while its project stayed: the move now rolls back on its own, so the old parent stays.
- Applying a `relation_integrity` review row that deletes a `part_of` (a merge collision's extra parent) syncs the child to the parent it keeps; a name collision refuses the row with nothing deleted.
- Deleting a relation stored as a case variant of `part_of` (e.g. `Part_Of`) through MCP `graph_delete`, Explore or a `delete_relation` review row now syncs the former child; these paths compared the type case-sensitively and skipped the sync.
- Undoing a relation's retype into `part_of` syncs the child back out of the project; the undo only noted the type it restored, so the child kept the project of the parent edge that was gone.

## [1.93.0] - 2026-11-20

Relation types are kept tidy. A type is normalized when it is written ("Has Many" and "has-many" become `has_many`, a known synonym its canonical type), a sweep canonicalizes the types already stored, and the types nothing maps go to the operator to map or accept. No migration and no change to any MCP tool, parameter or schema (tool counts stay 12 / 9 / 22).

**Upgrade.** The stored relation types change the first time the sweep runs, and the next dream-state run does that by itself, as its first phase. To see what it will do before then, open System › Background jobs › Relation types › **Canonicalize relation types** (or run `DRY_RUN=1 bin/rails graph_mem:canonicalize_relations`) for the counts, then run the sweep. Its changes can't be undone; the run's report lists up to 2,000 of them, and the audit rows hold them all. Rows already in `relation_type_mappings` stay and still win over the code's mapping. On an install seeded by an earlier release they are the vocabulary's own rows: harmless while they match the code, and removable on the Unmapped relation types page. `graph_write` now stores and returns the normalized type, not the spelling you sent.

### Added
- **`RelationTypeSweep`** canonicalizes the stored relation types, 200 relations at a time. Per relation: a case-only difference is fixed in place; a variant with no canonical twin is retyped; a variant whose canonical twin exists on the same two entities is merged into it (the twin keeps the higher `weight` and `confidence`; the variant's `properties` go under `merged_from` when the twin has its own) and deleted. A variant of `part_of` is never written: it is queued as a review row, because a `part_of` edge moves membership.
  - It runs as the new first phase of dream-state compaction (`relation_types`, with its own cursor and run stats, paused like the other phases), as `bin/rails graph_mem:canonicalize_relations` (`DRY_RUN=1` counts only, `VERBOSE=1` lists the changes), and from **System › Background jobs › Relation types › Canonicalize relation types**, which shows the dry run's counts first.
  - Each batch that writes is one change set, `dream.relation_types`. A run ends with a `relation_type_sweep` report (counts, and up to 2,000 changes with relation id, old and new type and merged-into id); it is an internal report type that `get_maintenance_reports` doesn't return.
- **Review kind `relation_retype`**: a stored variant of `part_of`. Payload: `operation` (`"retype"`), `relation_id`, `from_entity_id`, `from_name`, `to_entity_id`, `to_name`, `old_type`, `new_type`, `reason`. Applying it (Review & Fix, `apply_maintenance_review`) deletes the variant and creates the `part_of` edge through the normal path, under the membership lock; a second parent, a cycle or a name taken is refused with nothing written. It is applied one row at a time: bulk apply, group apply and the policies never touch it. It is undoable.
- **Relation types** card on System › Background jobs: the last sweep (any source), a progress bar while one runs, the unmapped-type count, **View the changes** (the report, 100 a page).
- **Unmapped relation types** page (`/system/jobs/relation_types`): each stored type that is neither canonical nor mapped, with its count, its stored spellings and two example edges, and a filter. **Map** a type to a canonical type, or **Accept** it as a known type of its own; the **Mappings** table lists every row with **Remove**. None of these retypes a relation: the next sweep does.
- System › Activity shows why a change set can't be undone.

### Changed
- **Relation types are normalized when set**, on every write path (`graph_write`, the REST API, importers, review applies): trimmed, lower-cased, and a run of spaces or hyphens becomes one underscore, then mapped. An operator's row in `relation_type_mappings` comes first, then the code's `GraphVocabulary::RELATION_TYPE_MAPPINGS`; a type nothing maps is stored folded (`"Synth Links To"` becomes `synth_links_to`). Before, the lookup ran only through the table, which an install that had not seeded it left almost empty. An update that doesn't change the type keeps its stored spelling.
- `db:seed` no longer seeds relation type mappings (the entity type seed is unchanged). The table holds only what an operator adds, and a seeded row would have looked like a choice of theirs.
- The pre-flight integrity sweep runs once per compaction run (flagged in its stats), and the run's progress total counts the relations the first phase walks.
- The dream-state card shows a **Relation types fixed** chip (retyped, case-fixed and merged relations).
- `docs/dream_state.md`: an orphan is an entity with no `part_of` parent (it said "no `part_of` or `depends_on`", which the code never did), and the tree walk follows `part_of` children down from the Project roots (it said `part_of` and `depends_on` from children to parents). The same orphan wording is fixed in `docs/garbage_collector.md`.
- The Dream State plan marks R1a shipped, and the mcp 1.11.0 bump is now planned as 1.93.1.

### Fixed
- `POST /api/v1/bulk` and `POST`/`PATCH /api/v1/memory_relations` now take the membership lock and sync the child's project when a relation is, becomes or stops being `part_of`. Before, they stored the edge without the lock or the sync, so a child's `project_id` could drift from its tree. A second parent, a cycle, a name taken in the new project or a busy lock is refused with the existing `422`. Known gap: `DELETE /api/v1/memory_relations/:id` of a `part_of` edge doesn't sync membership yet (fixed in 1.93.1).
- Undoing a deleted relation, through an audit undo or an entity-merge undo, restores the relation with the type it had stored. Before, it was canonicalized again on the way back.
- An entity merge re-pointing a relation, or its undo, no longer canonicalizes the stored type, so a variant like `Part Of` can't turn into `part_of` behind the single-parent and cycle checks and the membership sync.

## [1.92.0] - 2026-11-20

Contradictions that are a plain value change resolve themselves: "Port: 3000", later "Port: 3001", on the same entity ends with the older fact superseded by the newer one, with no review needed. This also closes the auto-adoption work.

### Added
- Value changes are paired as contradictions: two facts on one entity, with the same source and perspective, that differ only in a value ("Port: 3000" / "Port: 3001") are found even without a negative word.
- The contradiction card highlights the tokens that differ between the two sides.

### Changed
- **Auto-resolve value changes** review policy (Settings › Review policies, **on by default**): a `Key: value` fact whose newer twin has the same key and another value is marked superseded by the newer one. Undo the policy run to revert, and the pair then stays in the queue for you (the policy doesn't apply it again); turn the setting off to keep reviewing them by hand. Sentences that differ in 1–2 values are included only with "free text" on (off by default).
- The "LLM:" label on review cards and the entity panel reads "LLM topic:" (it names what a fact is about; it was never a status).
- The UI guide's screenshots (`docs/images/ui/`) are retaken at 1.92.0, with synthetic data; five images no doc used are removed.
- Home's Jobs card names the page its controls link opens, "Background jobs" (it still said "Maintenance", a hub removed in 1.62.0).
- The auto-adoption plan and its decision tests are done and moved to `docs/plans/done/`. Result: on two rounds of the screen suite, every complete session used graph_mem before its first edit, the server instructions alone included, so no further adoption lever is planned.

### Fixed
- The adoption eval stops on the plan's usage limit as Claude Code 2.1.328 reports it (a `429` result reading "You've hit your 5-hour limit", after a rejected `rate_limit_event`). A capped run was counted as sessions that didn't adopt.

### Dependencies
- `bundle update`: parser 3.3.13.0 → 3.3.14.0, bootsnap 1.26.1 → 1.26.2, dry-schema 1.16.0 → 1.17.0, rubocop-ast 1.52.0 → 1.53.0 (parser and rubocop-ast are development and test only).

## [1.91.1] - 2026-11-20

The adoption eval scripts (#181, #183) and the hardened CI step (#182). Tagged `v1.91.1` at the #183 merge; `version.rb` still read 1.91.0 at that tag.

### Added
- `script/adoption_eval/run_eval.sh`: the auto-adoption tests (`docs/plans/done/auto-adoption-tests.md`) in one command.
  - Suites: screen, full, q1, q2, the headless Cursor CLI arms, IDE calibration, the timed install test, or custom.
  - It builds the eval MCP configs, pins and resets the scratch clones, flips each arm's user-level levers and restores them exactly, runs the sessions, guards the other repos, stops on a usage limit with a resume hint, and writes a timestamped report under `~/adoption-eval/reports/`.
  - `--setting KEY=VALUE` can rerun under a changed graph_mem setting: it restarts the app container, then restores the setting and restarts again.
- `script/adoption_eval/report.rb`: a run's counts-only report with the decision rules (Q-L, Q1, Q2, Q3, Q4) applied to the arms present.
- Adoption eval arm `I0`, the server instructions alone, with no user-level skill copy, rule or hook. It is in the `screen` and `full` suites. The report warns when a project skill copy or a `CLAUDE.md` that mentions graph_mem would still load in that arm.
- A draft efficiency rule for Q-L (`docs/plans/done/auto-adoption-tests.md`): when adoption ties, a lever also counts if dropping it raises median turns or tokens by 15% or more (25% on T1 screening). `report.rb` prints it on ties, without changing the verdict, and compares I with ALL, the 1.89.0 skill copy (I vs I0) and, when S was run, the current skill copy (S vs I0). A session that hits the turn cap is counted. That comparison is a lower bound when only the measured arm hit the cap, an upper bound when only the baseline arm did, and inexact when both did. `screen` and `full` use 40 turns; resuming a run that recorded no cap stays at 25.

### Changed
- `script/adoption_eval/summarize.rb` reads the Cursor CLI stream as `agent` 2026.11.19 writes it, and notes write-tool lookups, completeness and usage-limit stops.

## [1.91.0] - 2026-11-18

Auto-adoption, PR B: Skills over MCP behind a setting that is **off by default**. Turned on, graph_mem serves its skills through the Skills extension (SEP-2640) to MCP clients that support it. Turned off, MCP answers exactly as in 1.90.0. No host we use (Claude, Claude Code, Cursor) consumes the extension yet, so the skill stays installed as files (`bin/agent-install`).

### Added
- **`mcp_skills_enabled` setting** (Settings › Feature flags › **Skills over MCP**, default off). Saving a change rebuilds the HTTP MCP servers once, even when MCP Apps changes in the same save, which closes open sessions; a stdio runner picks it up when restarted.
- **Skills over MCP** when the setting is on:
  - `initialize` declares `io.modelcontextprotocol/skills` (no `directoryRead`), next to MCP Apps when that is on.
  - `skills/list` and `skills/get` serve the skills, each file with its size and SHA-256 digest. `graph-mem-mcp-toolset` is on all three profiles; `project-scan` is on `/mcp` and `/mcp/maintenance` only.
  - `resources/list` adds each `SKILL.md`, and `resources/read` serves the skill files. A `skill://` URI under a served skill that names no file answers `-32602` "Skill file not found".

  Skills are read from disk at each server build, so an edited skill is served after the next rebuild or restart. If a file under `skills/` can't be loaded, the server is built without the extension and the tools stay up (logged as `[McpSkills] skills not served`). Tools, prompts, templates, the instructions and tool counts (12 / 9 / 22) are unchanged. The `/mcp` access control covers `skills/*` like every other method.
- `GraphMem::McpSkills` (which skills each profile serves), and `ServerFactory.capabilities(apps_enabled:, skills_enabled:)`.
- `docs/protocol_compat.md` "Skills over MCP": the wire details and a host table (MCP Inspector CLI 2.16.0 verifies every skill and file; Claude Code 2.1.327 connects with it on but doesn't consume skills).

### Dependencies
- None: `bundle update` changed nothing.

## [1.90.0] - 2026-11-18

Auto-adoption, PR A: agents working in other repositories (sessions started from the parent folder of your repos) reach for graph_mem on their own. Text plus a print-only installer: the server's `instructions` string is the only served change; capabilities, `tools/list`, `prompts/list`, `resources/list`, schemas and every tool result are unchanged, and tool counts stay 12 / 9 / 22.

### Changed
- **Server instructions** (`initialize`) open with the trigger "Use graph_mem in EVERY coding task in ANY repository" and give three numbered steps that name the tools to call: `get_context` first (then `search` and `set_context` when no project is active, and `get_entities` for the Conventions and "User Preferences"), `search` before a convention or a first edit, and `graph_write` / `graph_edit` before the final reply. The prompts are mentioned only as something the user can type. The readonly text drops the save step and names only `orient` and `recall`.
- **Skill description** (`graph-mem-mcp-toolset`) leads with "Use at the start of EVERY coding task in any repository", drops the "where the graph_mem MCP server is connected" condition, and narrows the negative clause to designing a graph database schema, so a database-heavy app is no longer excluded. The body is unchanged.
- `docs/quick_setup.md` §5 is now "Install the skill, rule and hook once per machine", with a table of what a session sees when started in the parent folder vs in the repo; the per-project copy stays as the §6 fallback.

### Added
- **User-level rule** `docs/rules/graph_mem_user_rule.md` (9 lines), for `~/.claude/rules/graph-mem.md` or Cursor's User Rules: graph_mem in every repository, before the codebase and your own defaults, with a fallback when the server is down.
- **SessionStart reminder hooks** in `script/agent_hooks/`, for Claude Code (plain stdout) and Cursor (`{"additional_context": ...}`). POSIX `sh`, static text only. They print only when `$GRAPH_MEM_URL/up` answers directly (default `http://localhost:3030`, `--noproxy`), and are silent with exit 0 otherwise. `GRAPH_MEM_HOOK_MARKER` optionally names a file to touch each run. The plan named `/api/v1/status`, which needs a session or the token, so the hooks use Rails' anonymous `/up`.
- **`bin/agent-install`**, print-only: the Claude Code and Cursor install steps for the skill, the rule and the hook, with the hook JSON to merge by hand. `--claude` / `--cursor` print one host; `--url` sets the hook's server. It writes nothing, reads only repo files and never prints MCP server config. Ruby stdlib only.
- **`script/adoption_eval/summarize.rb`**, read-only: counts adoption metrics (graph_mem before the first edit, `get_context` before the first edit, first graph_mem turn, calls, skill use, denied writes, hook fired, turns, tokens, cost) per arm and per arm and task from Claude Code stream-json logs, and best effort from the Cursor CLI stream; `--csv`. It prints counts only, never prompts, tool inputs or results. Stdlib only.

### Dependencies
- `bundle update`: dry-types 1.9.1 → 1.9.2.

## [1.89.0] - 2026-11-18

MCP Apps, step C, the last of the train: the interactive view gets a Search mode, and a user guide explains the view. Hosts that support MCP Apps (Cursor is the reference) show the view next to a `traverse_graph` or `find_shortest_path` result.

### Added
- **Search mode** in the `ui://graph-mem/graph` view, behind a **Graph** / **Search** switch that works with no tool result (Cursor mounts one view per chat). Switching keeps the drawing.
  - `search` with a required query and the filters it takes alongside one: project (the projects the view already knows), entity types, match in name / type / aliases / observations, and perspective.
  - Previous / next paging, 20 hits per page, with next off on a short page.
  - A hit opens the details panel with one `get_entities` call. **Show as graph** draws the page's hits and the relations between them.
  - The query and filters reach the agent as a one-line `ui/update-model-context` summary, when the host passes it on (Cursor doesn't).
  - A `search` error shows in the status line.
- **User guide** [`docs/guides/mcp-apps-views.md`](docs/guides/mcp-apps-views.md):
  - what the view does and how it opens;
  - which clients show it, with the Cursor notes;
  - that it only reads and never changes the active project;
  - that its calls count as the agent's calls;
  - the setting that turns it off.

  It is linked from the README and `docs/mcp_tools.md`.

### Changed
- The MCP Apps plan is done and moved to `docs/plans/done/`.
- The view document is about 480 KB. Capabilities, `tools/list`, `resources/list` and every `tools/call` result are unchanged.

### Dependencies
- `bundle update`: rubocop 1.92.2 → 1.92.3, rubocop-ast 1.51.0 → 1.52.0, selenium-webdriver 4.52.0 → 4.53.0 (development and test only).

## [1.88.0] - 2026-11-17

MCP Apps, step B: the interactive view draws the graph. Hosts that support MCP Apps (Cursor today) show the result of `traverse_graph` or `find_shortest_path` as a Cytoscape graph next to the chat, and the view can load and explore a subset on its own.

### Added
- **Graph mode** in the `ui://graph-mem/graph` view, with Explore's styles:
  - `traverse_graph` results in every mode: an expansion (start entity highlighted), a relation query (endpoints loaded with batched `get_entities`), nodes alone without `relations`; `find_shortest_path` draws the path or says there is none.
  - A draw cap of 2,000 entities and 5,000 relations, with a "Showing N of M" note.
  - **Context project** and **Root entities** buttons load a subset without a tool result (for hosts that open one view per chat): the active project's `part_of` subtree, or the Projects and untyped entities from the paged `search` catalog.
  - Clicking a node shows its observations and relations; **Expand 1/2**, **Path between selected** and **Show this project** extend or replace the drawing. The view only calls read tools and never changes the active project; it tells the agent what it shows (scope, counts, selected ids) through `ui/update-model-context`.
  - Fullscreen when the host offers it, and the host's theme and colors.

### Fixed
- Explore: the entity a neighbourhood or project opens from has its yellow focus border again. The style rule compared `is_focus` with the string `"true"`, and the API sends a boolean; it now matches the boolean. The API output is unchanged.

### Changed
- The view document (`resources/read`) is now built by `GraphMem::McpApps::ViewBuilder`: the shell and scripts under `lib/graph_mem/mcp_apps/view/` plus the vendored Cytoscape 3.31.4 and the Explore graph config, inlined (about 460 KB). Capabilities, `tools/list`, `resources/list` and every `tools/call` result are unchanged.

### Dependencies
- None: a generic `bundle update` changed nothing.

## [1.87.0] - 2026-11-17

MCP Apps, step A: graph_mem declares the MCP Apps extension and serves a first (stub) interactive view, which hosts such as Claude and Cursor open when `traverse_graph` or `find_shortest_path` is called. 1.88.0 draws the graph.

### Added
- **MCP Apps extension** (`io.modelcontextprotocol/ui`, SEP-1865): `initialize` declares it, and the `ui://graph-mem/graph` view (`text/html;profile=mcp-app`, `_meta.ui.prefersBorder`, the host's default CSP) is served on all three profiles. For now the view shows the entity count of the tool result and can load those entities with `get_entities`.
- **Setting `mcp_apps_enabled`** (Settings › Feature flags › MCP Apps views, default on). Saving a change rebuilds the HTTP MCP servers (open sessions close); a stdio runner picks it up when restarted. Turned off, MCP answers exactly as in 1.86.2.

### Changed
- `resources/list` lists the view (it was empty).
- `tools/list`: `traverse_graph` and `find_shortest_path` carry `_meta.ui.resourceUri`. No other tool changes, and every `tools/call` result is unchanged for every client.
- Resources come from providers (`ResourceCatalog`, `TemplateResourceProvider`, `StaticResourceProvider`); the templated resources read as before.

### Dependencies
- `bundle update`: puma 8.1.2, thruster 0.1.28, websocket-driver 0.9.0, websocket-extensions 0.2.0, connection_pool 3.0.3, net-scp 4.2.2. The Gemfile holds `regexp_parser` below 2.13.2 (2.13.2 breaks json_schemer 2.5.0 at load, so the app couldn't boot) and `prism` below 2 (dependabot.yml).

## [1.86.2] - 2026-11-13

Review & Fix keeps itself current, and orphan suggestions queued by compaction can be applied again.

### Fixed
- Review & Fix: after Apply, Dismiss, Snooze or Restore the detail pane clears, the group card updates its count (or goes when it's empty) and the rail counts update, without a reload.
- "Run policies now": the rail counts and the Policies list update by themselves when the run finishes.
- Orphan suggestions queued by compaction can be applied again: the detail pane, the confirm card and Apply use the top suggested parent that still exists (it showed "Entity or parent not found" unless the suggestion had been saved once).

### Changed
- `apply_maintenance_review` (and its `dry_run`) on an orphan suggestion without `action_params.parent_id` moves the entity under the top suggested parent that still exists, instead of failing. Params and output are unchanged.
- The `dangling` review policy dismisses orphan suggestions whose chosen parent is gone (`parent #N gone`) or whose suggested parents are all gone (`no suggested parent left`).

## [1.86.1] - 2026-11-13

The official MCP Ruby SDK moves to 1.10.0, and the compat harness to the MCP reference servers release v2.4.0.

### Changed
- An MCP request whose method name is not valid UTF-8 is refused as an invalid request (-32600) instead of an internal error (mcp 1.10.0).
- The compat harness's reference baseline is the MCP servers release v2.4.0 (Everything 2.3.0, Memory 2.1.1, TS SDK 2.4.0); Everything now listens only on loopback by default.

### Dependencies
- `mcp` 1.9.0 → 1.10.0.

## [1.86.0] - 2026-11-13

The daily jobs catch up by themselves on a machine that is off at night, and a broken supersede link can be repaired from Review & Fix.

### Added
- **Scheduled-run catch-up** (`ScheduledRunCatchUpJob`, every 15 minutes in production; setting `scheduled_run_catch_up_enabled`, on): starts "Run all scheduled jobs now" by itself once the job workers have been up 20 minutes, when nothing has run since the last nightly slot (no scheduled run or compaction run since the last 3am compaction time), so a host that stays up at night gets no extra run and the daily start doesn't drift. A run cut off by a shutdown is resumed at its step (one cut off while stopping is only paused). A run you paused is never resumed for you; a paused compaction (the MCP write valve pauses it on writes) is resumed by the run, as from the button. The Background jobs card says "Started automatically (catch-up)".
- **Repair for `lifecycle_corruption` suggestions** (the button reads "Repair…"; Apply did nothing before):
  - a superseded fact that lost its replacement link points at the fact that outdated it when that fact is still active on the same entity, else it is retired;
  - an active fact with an obsolete date has the date cleared;
  - a link to another entity's fact isn't repaired (Dismiss or Snooze).
  Each repair is undoable. A suggestion whose fact is already consistent is dismissed by the `dangling` policy.

### Fixed
- "Supersede…" on an "Outdated by a fact" suggestion without a replacement text no longer creates a copy of the fact on the same entity: the outdated fact points at the fact itself. That copy was later removed by garbage collection as a duplicate, which cut the link.
- Garbage collection moves the links that point at a duplicate it deletes to the copy it keeps (`superseded_by` always, `outdated_by` when the kept copy is a source fact, else cleared as before).

## [1.85.0] - 2026-11-13

A quieter Review queue: the first full compaction in months queued 447 suggestions, most of them on boilerplate evidence. The producers now ask for real evidence, the per-run cap binds, and a new policy clears what the old rules queued.

### Added
- **`still_qualifies` review policy** (setting `enable_review_policy_still_qualifies`, on): dismisses pending merge, relationship and orphan suggestions that compaction would no longer queue under its current rules, without suppression ("Import suggest merges" rows and pairs waiting for an embedding are left alone). Runs with the other policies ("Run policies now"); Undo the run or Restore a row to reverse. `bin/rails review:still_qualifies_report` counts what it would dismiss per kind first, read-only.
- **Contradiction fallback goes to fact supersede:** two close facts that name no entity no longer make a contradiction row. The stale scan sends them through fact supersede's guard and judge (newer fact against older, at most 10 judge calls per scan, skipped while LLM words are pending); only a `superseded` verdict queues an "Outdated by a fact" row, shown as "Newer observation #N". Applying it retires or supersedes the older one and names the newer one in the reason. Pairs the judge didn't reach are kept in the scan report and retried by the next scan (also while fact supersede is off, so turning it back on loses nothing). Such a row is never auto-applied.
- Pending contradiction rows that came from the fallback are rerouted the same way: the next stale scan judges up to 50 of them and dismisses each once judged ("routed to Outdated by a fact"); `review_report` counts them as "to reroute".

### Changed
- **Boilerplate isn't evidence** (`ObservationEvidence`): a fact two entities share counts only when it is at least 40 characters (so short lines like "Status: Completed" or "Priority: Medium" never count) and held by at most 3 entities.
- **Relationship proposals:** the identical-content `relates_to` rule is gone (none was ever approved); `solves` needs 3 shared terms.
- **Merge suggestions:** a same-type pair needs more than closeness (review score 6; distance under 0.10 still counts on its own), and shared boilerplate no longer adds to the score. That holds for auto-merge too: a near-identical pair needs a distinctive shared fact (or the same name) to merge on its own, otherwise it goes to review.
- **Orphan suggestions:** the active-project bonus counts only with a matching word, a word must be 3+ letters to match inside a project name ("if" no longer hits "Swiftshop"), a suggestion needs score 8 (an exact name or alias word, or two fragments; the context bonus can't lift one fragment over it), an exact alias word counts before a name fragment, and an orphan with no suggestion left isn't queued.
- **Contradictions:** two dated events (release notes, work logs) never contradict; a shared mention of another project, or of something it owns, isn't a shared subject (on one owner, such a pair goes to the fallback judge instead: "It reads X" / "It doesn't read X" may be a changed dependency); facts held by two different Project roots compare as unrelated. `no_shared_subject` dismisses old rows that fail these ("no longer a contradiction"), and `review_report` counts that reason. `detect_contradictions` returns real contradiction pairs only.
- The scheduled stale scan also revisits entities whose LLM words landed since the last scan.

### Fixed
- **The per-run cap now binds:** report pruning deleted the reports the cap counted through, so one run could seed 234 merges against a cap of 100. A report keeps while it holds a pending row (this also keeps those rows in the Graphify rescan's sweep), and the cap keeps the best score, then the closest distance.
- Compaction run stats (`merges_queued`, `relationships_queued`, `orphans_queued`) count the rows actually queued, not the candidates.

## [1.84.0] - 2026-11-12

System › Background jobs updates itself, and the running scheduled step shows how far it is.

### Added
- **Live Background jobs page:** the cards refresh on their own (every 3 s while a job runs, every 30 s otherwise), patching only what changed; a hidden tab pauses, coming back refreshes at once, an open section stays open. The polls never keep a session alive. The Dream State card's Refresh button is gone.
- **Step progress:** one bar under the running step of "Run all scheduled jobs now", with what it counts ("LLM words: 1,200 of 3,533 (33%)"): keyword paths, LLM words, embeddings, compaction and garbage collection; the other steps show a moving bar.

### Changed
- "Run all scheduled jobs now" fills the whole LLM-word backlog in one run (Stop still ends it between batches); the nightly and after-write runs keep their 25-batch cap.
- The three job cards share one progress bar: the compactor shows one bar instead of three (they showed one number), and neither old bar repeats its status ("Completed Completed"); the garbage collector shows its status as a badge. The scheduled run's status lines no longer sit in two columns.
- LLM words keep a word with digits that names a thing (`2fa`, `s3`), drop a number with a unit (`10mins`, `3d`, `60fps`, `8gib`), compare `e-mail` and `email` as one word (and `rate-limit` as `rate limit`), and count `data` as generic. A batch whose answer repeats an id keeps the rest of its answers; a run gives up on an LLM that answers nothing after 3 batches in a row, also when those batches hold facts naming an entity.
- A fact that stops naming an entity (the entity is gone) asks for its LLM words again; words are compared only for two facts on the same entity record, not two entities with one name.
- `graph_mem:fact_keywords:llm_refresh` refuses to start (marking nothing) when the summary LLM isn't usable.

### Fixed
- Undo of a fact's edit no longer fails because its keyword path or LLM words were computed since.

## [1.83.0] - 2026-11-12

Facts that name no entity get a subject too: 1–3 words from the LLM.

### Added
- **LLM keywords** (`FactKeywords::LlmWords`, setting `llm_keywords_enabled`, on): a fact whose keyword path mentions no entity gets 1–3 words naming what it is about, never a value, from the summary LLM chain ("Developed using Rails 8.0" and "Updated using Rails 8.1" both get `rails, version`). Stored in a new `llm_keywords` column, never merged with the path, never embedded, not in REST or MCP output.
- Two such facts on one entity compare by their words in the same-fact ladder: one's words containing the other's is the same subject, some shared is related, none is unrelated. So "Outdated by a fact", contradictions, the `no_shared_subject` policy and the scan dedupe now tell them apart too; while the words are pending, everything behaves as in 1.82.0.
- Words alone never make the hard "unrelated" (only entity mentions do): words are asked per fact and can name one subject two ways ("Shipped via Capistrano" / "Deploys with Kamal 2"). Such a pair gets no unjudged row and no contradiction pair, but it is still judged, and a judged row is never dismissed on words alone.
- `FactKeywordsJob` computes them after the paths (25 batches of 20 facts per run, one project per call; it walks past a batch the cloud gate refuses and gives up only after 3 batches in a row the LLM failed to answer; "Run all scheduled jobs now" can stop it between batches); a project scan computes its own facts' words before its dedupe. `bin/rails graph_mem:fact_keywords:llm_refresh [PROJECT=]` recomputes them, `llm_report` counts them (read-only).
- Explore and the review rows show a fact's LLM words ("LLM:"), the shared ones in bold.

### Changed
- `no_shared_subject` gives a second dismissal reason, "not the same fact (keyword paths)", for pairs that share something but aren't the same fact; `review_report` counts both.
- Detail tokens read ISO date-times (the date and the time), decimals and numbers with a unit (`1.5x`, `10mins`), a sign (`-5` ≠ `5`) and thousands (`1,000`).
- `detect_contradictions` (MCP description, `docs/mcp_tools.md`): over-cap candidates are counted in `unjudged_over_cap` and judged later; only the same fact with a different detail also comes back as an unjudged proposal (the text only; arguments and output unchanged).

## [1.82.0] - 2026-11-12

The same fact is not a related fact: only the same subject may make a fact obsolete.

### Changed
- **The same-fact ladder** (`FactKeywords::Relatedness`): two facts have the **same subject** when both mention entities and one's subjects (its own entity and its mentions) contain the other's; their **details** (versions, numbers with a unit, dates: `FactKeywords::Details`, deterministic) are none, the same, different, or dropped (the newer fact restates the older one without its detail: a vaguer restatement, never "a different detail"). "Developed using Rails 8.0" and "Updated using Rails 8.1" (Rails an entity) are the same fact with a different detail. A fact held by the project root (not merely an entity with no project) is about the whole project: it covers a member's fact about the same mentions, never the other way round.
- **"Outdated by a fact":** only a same-subject candidate the fact covers is boosted (most with a different detail); a merely related one isn't. Without the judge, an unjudged row is proposed only for the same fact with a different detail or a search-term match. The judge sees each statement's level (`same`, `related`, `unclear`) and a new rule: "superseded" requires the same thing with a different detail; a related topic is "still_valid".
- **Contradictions** pair only facts about the same subject (applying one obsoletes a side); two facts with no mentions keep the 0.15-distance rule.
- **Review policy `no_shared_subject`** mirrors the generators: it also dismisses pending unjudged "Outdated by a fact" rows that aren't the same fact with a different detail, and contradiction rows no longer paired. A judged row is never dismissed just for being related. Run `bin/rails graph_mem:fact_keywords:review_report` (read-only) to see the counts first.

### Fixed
- **Scan dedupe** no longer drops a close fact that states a different detail ("… Rails 8.0" / "… Rails 8.1"): it is written, as a supersede candidate.

## [1.81.0] - 2026-11-11

Every scheduled job on demand, for a machine that is off at the scheduled times.

### Added
- **Run all scheduled jobs now** (System › Background jobs): one switch runs every job of `config/recurring.yml` once, one at a time, in a safe order: a backup first, then garbage collection, compaction (waited on until its run ends), the embedding backfill, fact keywords, the stale-memory and contradiction scan, the review policies and the clean-ups. A failing job is recorded and the run goes on; a job whose own setting is off is skipped.
  - **Start / Stop / Resume** on the same button, which never re-enables itself, so no parallel run can start. Stop pauses compaction through its own pause, stops the fact-keywords job and the embedding backfill between batches, and otherwise pauses after the current job; Resume continues where it stopped. **Start over** drops a paused run.
  - **Status line:** the current job, when the run and the job started, the last progress (live), and the newest audit-log entry since the run started.
  - A run interrupted by a shutdown is shown as such ("No job is running this run"): **Pause now**, then **Resume** continues at the job it stopped at. Solid Queue marks the interrupted job failed rather than running it again. A job that fails outside a step pauses the run too ("Interrupted: …"), and a compaction run left with no job behind it is started again (or paused, on Stop).
  - One run at a time even with two tabs or a double click: Run and Resume lock, each start or resume gives the run a new token, and a job carrying an old one (a retry from Mission Control) does nothing.

### Changed
- `FactKeywordsJob` and the embedding backfill stop between batches when a scheduled run asks them to (`CooperativeStop`); on their own schedule they run as before.
- `bin/rails graph_mem:sync_skill_version` also sets the README's version badge (it said 1.52.1), and a spec keeps it equal to `GraphMem::VERSION`.

### Removed
- The unused PWA template (`app/views/pwa/`: nothing routed or linked it).

## [1.80.1] - 2026-11-11

A GraphMem logo.

### Changed
- **Logo** (`app/assets/images/logo.svg`): in the operator UI's sidebar header, next to the name, at the top of the README and of `docs/quick_setup.md`, `docs/development.md` and `docs/architecture.md`.
- **Icons:** `public/icon.svg` (transparent) and `public/icon.png` (512×512) replace the placeholder, so the favicon, the Apple touch icon and the web app manifest show the new mark. The SVGs follow the system's dark mode. The manifest no longer lists the icon as `maskable`: the mark reaches past a maskable icon's safe zone, so a launcher's round mask would clip it.

## [1.80.0] - 2026-11-11

Fewer false "Outdated by a fact" and contradiction rows: facts on sibling entities are unrelated.

### Changed
- **Siblings are unrelated** (`FactKeywords::Relatedness`): two facts held by different entities whose keyword paths don't connect them (neither mentions the other's entity, no mention in common) are about different things, mentions or not. Example: `gadget_mcp › Rework` and `gadget_mcp › Server Rules`. Before, two such facts that mentioned no entity were `unknown`, so their embedding distance alone could pair them. Never siblings: two entities a relation joins directly (`Deployment` part_of `Infrastructure`, so a contradiction across a relation still pairs), a fact held by its project root (or by an entity with no project), which is about the whole project, and a path computed before its entity was renamed, which can't tell.
- **"Outdated by a fact"**: a pair the paths call unrelated and no search term found is no longer sent to the judge, so no row is proposed for it, `superseded` verdicts included (1.78.0 skipped only its unjudged row). `auto_apply_fact_supersede` never applies such a row, even with `no_shared_subject` off.
- **Review policy `no_shared_subject`** also dismisses *judged* "Outdated by a fact" rows for unrelated pairs (no term match), and contradiction rows between siblings, clearing the backlog on its next run (nightly, or Run policies on the Review page). `bin/rails graph_mem:fact_keywords:review_report` counts them first, read-only.

## [1.79.0] - 2026-11-10

Subnet-tolerant MCP allowlists.

### Added
- **`@lan`** in `GRAPH_MEM_MCP_ALLOWED_IPS` and `GRAPH_MEM_MCP_ALLOWED_HOSTS`: this machine's LAN, read by graph_mem from its network interfaces (`GraphMem::LanAddresses`): only the interface of the lowest-metric IPv4 default route, as `bin/up` detected it, and only when it is up, private (/16-/30), and not loopback, a container or VM bridge, a VPN tunnel or a point-to-point link. In the IP list it means that subnet, in the host list that address plus the host name and `<host name>.local`. No default route, an unreadable route table or a refused interface means no LAN; an IP list naming `@lan` with nothing else usable then means loopback only. Checked again at most every 30 s: when the LAN changes (a reboot on another subnet, a laptop on another network), the next request rebuilds the lists, with no restart and no new `bin/up`.

### Changed
- `bin/up` on Linux writes `@lan` (`GRAPH_MEM_MCP_ALLOWED_HOSTS=@lan`, `GRAPH_MEM_MCP_ALLOWED_IPS=127.0.0.0/8,::1,172.16.0.0/12,@lan`) instead of the detected addresses, which the container kept until it was recreated; `--print` shows the default-route address and subnet `bin/up` sees, as a hint (graph_mem's own read also refuses tunnels and bridges). On macOS (Docker Desktop's VM can't see the Mac's interfaces) it writes the detected values, as before. A value in the environment or `.env` still wins.

## [1.78.0] - 2026-11-10

Fact pertinence: the keyword paths of 1.77.0 decide when two facts are about the same thing, in scans and in review rows.

### Changed
- **Contradiction pairs** need two facts about the same thing: their keyword paths share a mention, or one mentions the other's entity (`FactKeywords::Relatedness`). Two facts that mention no entity are paired only when very close (cosine distance ≤ 0.15). Before, two close facts on one entity were paired whatever they were about, as long as one had a negative word. Pending paths are computed first.
- **"Outdated by a fact"** candidates: a related one scores higher (+0.1, +0.2 for a shared first mention), and without the judge no unjudged row is proposed for an unrelated pair (both mention entities, none in common) that no search term found.
- **Scan dedupe:** a close fact is the same fact only when it mentions no entity the stored one doesn't; a rewording that names something more is written. A scan writes its items' facts once every item's entity exists.
- With `fact_keywords_enabled` off, all three behave as in 1.77.0.

### Added
- Review policy **`no_shared_subject`** (on by default, needs fact keywords): dismisses pending contradiction rows and unjudged "Outdated by a fact" rows whose facts share no subject, cleaning the backlog seeded before 1.78.0. No suppression; undo the run or restore a row. `bin/rails graph_mem:fact_keywords:review_report` counts them first, read-only.
- Contradiction and "Outdated by a fact" rows show each side's keyword path, the shared names in bold (computed when shown; review payloads, which MCP returns verbatim, are unchanged).

## [1.77.0] - 2026-11-10

Fact keywords, the foundation of fact pertinence: every fact gets a deterministic keyword path, so later releases can tell when two facts are about the same thing.

### Added
- **Keyword paths.** Each fact (`memory_observations.keywords`, new column) holds an ordered path: its project's name, the name of the entity that holds it, then each project entity it mentions, in the order it names them ("A Swimmer should only have a single Badge for a single Season…" on `GogglesDb::Badge` gives `goggles_db → GogglesDb::Badge → GogglesDb::Swimmer → GogglesDb::Season → GogglesDb::Team`). Mentions are found by entity name and alias (any case, `_`, `-` and spaces alike, plurals too), without an LLM. A short name the fact's own entity shares means that entity; one several other entities share is left out. At most 12 names. The path is never embedded.
- `FactKeywordsJob` computes pending paths (`keywords_at` NULL): requested after a fact is written or its text changes (one delayed run per burst of writes), and nightly. A project scan computes its own new facts before it commits. Setting `fact_keywords_enabled` (Settings › Feature flags, on by default).
- `bin/rails graph_mem:fact_keywords:refresh [PROJECT=<name>]` recomputes paths now, after renames, merges or alias changes (the facts that mention those entities keep the old names), or to fill facts written before 1.77.0 without waiting for the night. A fact that itself moves to another entity (an entity merge) is recomputed on its own.
- Explore shows the entities a fact mentions.

### Changed
- `ProjectScanValidator` reads an entity's terms from the shared `EntityTerms` (same rules as before).
- REST and MCP outputs are unchanged: the new columns are left out of the JSON for now.

## [1.76.0] - 2026-11-10

Rescans recognize a reworded fact. The goggles_db profile with all of 1.75.0's fixes still showed a rescan churn of 98, mostly the model wording facts it had already given in new ways.

### Added
- Setting `project_scan_fact_duplicate_max_distance` (Settings › Project scans, default 0.2, 0.05–0.4): how close, by embedding distance, a scanned fact may be to one its entity already holds and still be skipped as the same fact reworded.
- `graph_mem:scan_profile`: new facts are embedded when the embedding endpoint is on this machine (the header says `embeddings: local` or `off`), a `deduped` column, and the `SWEEP` key `fact_duplicate_max_distance`. The report's JSON is `schema_version` 3.

### Changed
- A project scan no longer adds a fact its entity already holds in other words. Before each new fact is written, its embedding is compared with the entity's embedded active facts; one within the distance is skipped and counted (`observations_deduped` in the scan's Ruby result and its numbers-only `[scan]` line; MCP and REST outputs are unchanged). Without embeddings, only an exact repeat is skipped, as before, and the scan never fails on it; a service that fails once isn't asked again in that scan.

### Fixed
- A stored fact a scan restates, word for word or reworded, is left alone by that scan's validator, like the scan's own facts (and through a resumed validation). Before, the validator could move or obsolete it ("It belongs to a User." names another entity) while the restatement had been skipped, leaving the entity with neither wording.
- `ImportObservationDuplicateDetector` takes `only_embedded: true` to compare against embedded facts only (the Rails code map's facts wait for a deferred backfill). Imports and Explore edits are unchanged.

## [1.75.0] - 2026-11-06

The Rails code map for project scans, the second PR of the Rails code-map train.

### Added
- A project scan of a Rails application or engine first builds a deterministic **code map** of its Ruby code (`RailsCodeMap`, Prism only, no model) and writes it into the project as its skeleton: each file's main constant under its fully qualified name (`GogglesDb::Badge`) with its Rails role type, its aliases (short name and path) and a `Defined at <file>:L<n>` fact; a View per `app/views` folder and a Layout per layout file, named by path; a Route for `config/routes.rb`; and the relations the code proves (inheritance, associations, mixins, routes to each controller, engine namespaces included, controllers and mailers to their views). A rescan diffs only these facts and relations: a moved definition supersedes the old fact, a lost one is obsoleted, a lost relation becomes a `delete_relation` review row. Nothing is retired from an incomplete map (over 3,000 files or 2,000 entries), in a scan where an entry failed to write, or for an entity whose file couldn't be parsed.
- Each scan part's prompt lists the code entities its files define and the related ones, with "use exactly these names and types", within a 2 KB allowance counted only for Rails projects.
- `graph_mem:scan_profile`: a generated `synth_rails` engine fixture (two classes named Badge, a controller with views and a layout, engine routes, a concern, a job, a helper, a mailer, gems), each scan's `code_map` counters and a `code_map_entities` metric. The report's JSON is `schema_version` 2.
- `graph_mem:scan_profile` prints progress while a scan runs: each step, each part's end (done or failed, its time, a split) and a `still working` heartbeat every minute, so a long CPU-only part no longer looks stuck. `ProjectScanner` takes an `on_progress:` callback for it.

### Changed
- Each part's answer is mapped onto the code map before the merge: an item the map resolves takes the map's name and type (the model's aliases and `part_of` are dropped; the skeleton owns containment); an item or relation target the part can't tell apart (a bare `Badge` where both `GogglesDb::Badge` and `GogglesDb::Importers::Badge` exist) is dropped and counted; a gem the Gemfile or a gemspec declares is typed Gem. Counts go to the scan's Ruby result (`code_map`) and one numbers-only `[scan]` line; MCP and REST outputs are unchanged. A folder that isn't a Rails project scans exactly as before.
- The scan validator leaves the code map's facts and relations alone, and keeps a scan fact on a code-map entity where the scan filed it: one that names no entity is no longer obsoleted (the first goggles_db rescan lost 60), and one that names another class ("It belongs to a User.") is no longer moved to that class (18 on the next rescan).
- Every Ollama request sends `think: false` unless the caller asks for thinking: a thinking model (gemma4:e4b's default) spent the scan's answer budget on hidden reasoning, and its parts came back empty or cut. Models without thinking accept the flag.
- In a Rails project, a relation target matches a stored alias only as a whole alias, no longer as a substring: the skeleton's path aliases (`goggles_db/importers/badge`) would otherwise bind an unknown target such as `Importer` to any class whose path contains it.

### Fixed
- A file whose path has a digit segment (`best_50m_result.rb` declaring `Best50mResult`) is recognized as declaring its main constant, by `rails_ast:import` and the code map alike. `"Best50mResult".underscore` doesn't split the digit back, so such a class used to get no role (Class) and no code-map entry.

## [1.74.0] - 2026-11-06

Rails role types for the AST importer (#159), the first PR of the Rails code-map train.

### Added
- Eleven entity types for Rails code roles: Controller, Helper, Job, Mailer, Concern, View, Layout, Decorator, Validator, Strategy and Command (with their plural and common variants). A variant the `entity_type_mappings` table doesn't hold falls back to the code-owned vocabulary, so no `db:seed` is needed.

### Changed
- `rails_ast:import` (RailsAstExtractor) reads every Ruby dir of `app/` (except assets, javascript and views) and `lib/` (except tasks, generators, templates and assets), and types each constant by its Rails role instead of a generic Class. A file's main constant takes its directory's role (models → Model, controllers → Controller, …); concerns are Concern; other classes take the role of the first Rails base on their superclass chain. File entities are one per path and named by it.
- "Specific beats generic": a Class or Module and a role type with the same name in one scope are one entity, which keeps the role type. An older import's `Class` is upgraded in place on re-import, with no rescan review row. Two different role types are never one entity, and a later declarer can't claim a stub other repos already declare with a family type.
- Guided scans (the project-scan skill companion) use the role types: controllers are Controller (were Route), helpers Helper (were Service), and the architecture and UI depths no longer create `(Route)` / `(Service)` twins.
- MCP: `graph_write` and `graph_edit` list the new types in their `entity_type` examples.

### Fixed
- Two same-named files in different directories (two `badge.rb`) are no longer one File node.
- An import's project scope is the existing Project root of exactly its name, never the fuzzy root suggestion: that search, on "<name> Project", matched any root named "… Project", so a `rails_ast:import` or `graphify:import` of `RepoC` matched (and, headless, merged) its classes into `Gadget Project`'s.

## [1.73.1] - 2026-11-05

Project scan reconcile fixes found by the first real scan profile.

### Fixed
- A name the model typed differently in two parts (or differently from an earlier scan) no longer fails with "Name has already been taken" and loses its observations: a project holds one entity per name, which keeps its first type. How often the model's type differed from the stored one is counted (`type_mismatches` in the scan's Ruby result and its numbers-only `[scan]` line).
- A scan whose every part failed now reports the parts it tried (scan page, `scan_project_status` counters, profiler) instead of 0, and still falls back to the deterministic extraction.
- A project-like item (typed as a project, a gem or a framework) that names another Project root (say `goggles_db` in goggles_api's Gemfile; case, `-` and `_` ignored, aliases included) no longer creates an entity inside the scanned project: the scanned root gets one `depends_on` to that root and nothing is written to the other project; a `part_of` into another root is never written. Other items sharing a root's name stay local, relations resolve to the scanned project's own entities first, and a name two roots share links to neither. Without such a root, an item typed as a project (Project, repository, codebase, …) becomes a Component instead of a second Project-typed entity, and an item naming the scanned project folds into its root.
- A complete scan now queues the `delete_entity` review row for an entity it no longer finds, after obsoleting that entity's scan facts (the check read a stale association, so the row was never queued).

## [1.73.0] - 2026-11-05

F-3b scan profiling and tuning (#157).

### Added
- `bin/rails graph_mem:scan_profile`: real project scans, run by hand, on pinned open-source repos (`graph_mem` at its release tag, `goggles_db`, `goggles_api`, `dry-inflector`) or a generated synthetic repo, into a throwaway `<configured name>_scan_profile` database that is created, loaded from `db/structure.sql` and dropped, on local Ollama only (a cloud backend is refused: only the Projects page grants cloud access). It reports per scan the counters, parts failed and split, wall time and part latency, noise metrics (empty entities, short or duplicate observations, file-like or generic names, root-only and isolated entities, rescan churn, and recall/precision on the synthetic repo), and a settings sweep (`SWEEP=`). Reports go to `tmp/scan_profile/` (Markdown and a versioned JSON). See `docs/scan_profiling.md`.

### Changed
- Project scans drop conservative noise from the LLM extraction before it reaches the graph: normalized duplicate observations, self-relations, entities named only by a file extension or a generic word with at most one observation, and entities with no observations and no relations that nothing points at. The counts are logged in one `[scan]` line; MCP and REST outputs are unchanged. The `project_scan_*` defaults are unchanged.

## [1.72.0] - 2026-11-05

`mcp` gem 1.9.0, tool titles and the query length cap (#156).

### Added
- Tool titles in `tools/list`: every tool advertises a short human-readable `title` (e.g. "Search Graph"); prompts and resources are unchanged.
- A 2,048-character cap on `query` for `search`, `get_entities`, `rank_observations` and `summarize`, advertised as `maxLength`. A longer query is refused with "Query is too long (max 2048 characters)." and never truncated.

### Changed
- MCP requests whose `_meta` is not an object (a string, an array, a number) are refused with -32602 "Invalid params: _meta must be an object", over HTTP and stdio (mcp 1.9.0); `_meta: null` reads as absent.

### Dependencies
- `mcp` 1.8.2 → 1.9.0.

## [1.71.0] - 2026-11-04

Agent-CLI switch-over (#155).

### Added
- Both host-bridge profiles (`claude`, `devin`) in one chain, each with a primary model and up to three backup models, tried in order on availability failures, then the next profile, then Ollama (Settings › Summaries).
- Cloud scan and judge answers are checked as JSON of the requested shape and retried once on the same model; still invalid, they fall back to Ollama.
- An opt-in for summaries to use the host bridge inside a request: one attempt, primary model, at most 20 seconds by default (5 to 60).
- One cloud-using job at a time: scans and fact-supersede runs whose chain is cloud share one Solid Queue concurrency key.
- Daily budgets per task (cloud calls and estimated tokens; 0 = no limit), and an LLM usage card for today and the previous day (counts only).
- The adopter guide, `docs/agent_cli_backends.md`; the bridge probe also lists each chain's models and flags ones the gate didn't test.

### Changed
- `summarize` (MCP and REST) never waits on the host bridge unless that opt-in is on; `detect_contradictions` never does. **Upgrading from 1.70.0:** a summary chain that names `agent_cli` now needs **Requests that may use the host bridge** = `summary`, or summaries go to the next chain entry (Ollama, else the deterministic summary).
- `generated_by` names the model that answered when a cloud provider did.
- Cloud JSON answers are no longer cut at 8,192 characters; Ollama answers are unchanged.

## [1.70.0] - 2026-11-04

Rails provider for the LLM host bridge (#154).

### Added
- An `agent_cli` provider that reaches the host bridge over loopback HTTP only (`LLM_BRIDGE_URL`, exactly `http://127.0.0.1:<port>`, and `LLM_BRIDGE_TOKEN_FILE`, a 0600 file owned by the app's user). It's a cloud provider, so prompts go through the anonymizer and the per-project cloud gate.
- Per-task provider chains in Settings › Summaries (summary, scan, judge), each `ollama` by default, so nothing changes until you change one; plus the bridge profile and model. An `agent_cli` failure falls back to the next provider; a too-long prompt and tool use don't. Inline checks (`detect_contradictions`) never wait on the bridge.
- A bridge probe: Settings › Summaries › Host bridge › Check now, and `bin/rails llm:bridge_probe`. It shows reachability and each profile's gate and tripped state, never a path or the token.

### Changed
- A cloud scan's project now comes from the scanned folder (its realpath) and the project's recorded folder, not from the name the scan was given; a recorded folder with a symlink on its path is refused. Turning Cloud on records the folder's realpath.
- Bridge: the state and run dirs' parents may be group-writable only by your own private group; `devin` gains a fail-closed tool-name map (`tool_trace.name_map`, empty); `hook.log` rotates at 1 MiB.

### Upgrade note
- Re-run `script/llm_bridge/lockdown_test.sh --profile <name>` for each profile: the wrapper digest changed, so existing gates now read as stale.

## [1.69.0] - 2026-11-04

Host bridge and lockdown gate for agent CLIs (#153).

### Added
- `script/llm_bridge/`: a loopback HTTP bridge with a token file, the `claude` and `devin` profiles, and a per-profile lockdown test whose PASS the bridge requires; nothing in the app uses it yet.

### Changed
- Typed-confirm buttons (Regenerate all, Drop ANN indexes, Prune expired logs, Restore) no longer sit in a bordered box until opened.
- For cloud providers (none yet), people's names (Person and User entities) are masked by full name or alias wherever they are in the graph; first or last names on their own aren't matched.

## [1.68.0] - 2026-11-03

Anonymized prompts and per-project cloud access (#152).

### Added
- `Llm::Anonymizer`: typed reversible tokens for project and entity names, paths, hosts, URLs, e-mails, IPs and usernames; secrets redacted. Plus the cloud gate (`Llm::CloudGate`). Both are used only for cloud providers, and there is none yet.
- `cloud_allowed` per project (default off), set in the new **Cloud** column of the Projects page (operator only, with a confirm, recorded as a `project.cloud_access` change set and audited). Turning it on also records `cloud_root`, the folder of the project's last completed scan; cloud scans are allowed only from that exact folder (case-sensitive). If a scan finished since the page was loaded, the toggle changes nothing and asks you to check again.

### Changed
- No behaviour change without a cloud provider: requests, prompts, results and outputs are unchanged (the Projects page gains the Cloud column).

## [1.67.0] - 2026-11-03

One internal seam for every LLM call (#151).

### Added
- `Llm::Router` and `Llm::OllamaProvider`: every summary, scan part and fact-supersede judgement goes through them (tasks `:summary`, `:scan`, `:judge`), so a later release can add a provider without touching the call sites.
- One `[llm]` info log line per LLM call: task, provider, model, inline, prompt and answer sizes with token estimates, latency, outcome, and `prompt_tokens` when the provider reports it. Never the prompt, the answer, an error text or a project or entity name.

### Changed
- Nothing visible: requests, prompts and results are unchanged.

### Fixed
- Compatibility with json 3: duplicate string and symbol keys in compaction review data.

## [1.66.0] - 2026-10-30

Project scans send their input in parts that fit the model's context window (#146, #147).

### Added
- Chunked scan extraction: the files go out in parts sized from `summary_num_ctx`, one request each (`num_ctx`, `num_predict`, `format: "json"`, `truncate: false`, no client-side cut), merged by entity before reconcile. A failed part, including an HTTP 400/413 refusal ("prompt rejected by the provider (HTTP N)"), is split in half once; a rejected half counts toward the two-in-a-row stop (#146). When `summary_num_ctx` leaves no room for files, the fallback reason names the smallest window that would (#147).
- Settings `project_scan_chunk_output_tokens` (2048), `project_scan_max_chunks` (16) and `project_scan_bytes_per_token` (3.0), under System › Settings › Project scans.
- `counters.parts_total`, `parts_failed`, `files_too_large`, `files_over_budget` and `details.extraction` on scans (`scan_project_status`, `GET /api/v1/scan/:id`), and a "Partial extraction" card on the scan page.
- `SummaryGenerationClient` options `truncate:`, `timeout:` and `max_output_length:`, and `prompt_tokens`, `done_reason` and (on a failed request) `http_status` in its result.

### Fixed
- A scan's prompt could be far larger than the model's window, so Ollama dropped its start (the instructions and the first files) without saying so.
- The scan's answer was capped at `summary_max_tokens` (256 by default) and 8,192 characters, so it was usually cut and the scan fell back to the deterministic extraction.
- A relation to an entity listed later in the answer was dropped on a first scan.
- Files over 50 KB or past the 200 KB cap were left out silently.
- Resuming a paused validation batch ran the whole LLM extraction again.
- The validator's progress replaced the scan's `details` (project root, mode, dry run) with its own state; the state now lives under `details.validation_state`.
- `ProjectScanner`'s fallback listed a top-level symlink as a directory, and one entry removed mid-scan emptied the top-level directory list (scanner and guided scan).
- `openai_compatible` ignored a caller's `num_predict`; it is now sent as `max_tokens`.

### Changed
- A scan marks entities missing (and queues deletes) only when every discovered file was extracted; a partial scan creates and updates but never obsoletes, and its validator doesn't question usage relations.

## [1.65.0] - 2026-10-30

Drop the transition shims; MCP writes record who made them (#142, #143).

### Removed
- The transition redirects: `/graph`, `/maintenance`, `/data_exchange/compaction_review`, `/data_exchange/import_review`, `/data_exchange/import_report`, `/operator/settings` (all tabs), `/operator/settings/project_scans/check_path`, `/operator/embeddings`, `/operator/telemetry`, `/operator/audit_logs`, `/operator/jobs(/*rest)` and `/projects/jobs`. Old URLs now answer 404 (#142).
- The old write endpoints: those under `/operator/*` (System's actions answer at `/system/*`), `/project_scans`, `/project_scan_skills`, and the `/data_exchange` endpoints `import_upload`, `import_execute`, `import_cancel`, `export_async` and `download_export`. Their replacements are Projects › Scans, Imports and Exports.
- `ExportProgressChannel` (export progress goes through the export's `OperationProgress`). Explore no longer reads `?scoped_entity_id=`; the REST `graph_data` parameter stays.
- The legacy `operator_signed_in` session key: a session cookie from before the 1.53.0 login hardening must sign in again.
- The "Not saved from this tab" notice for a stale pre-UI-7 settings tab.

### Added
- `actor_claim` on audit rows and change sets (migration): what an MCP client and its model say about themselves. It holds the `X-MCP-Client`, the session's `clientInfo` name/version and the `<client>/<model>` part of a `"<client>/<model>: <task>"` source. It is shown as "claimed: …" on System › Audit log and System › Activity (Home: in the tooltip), and is never used to authorize, credit or filter.
- `rake audit:backfill_actors`: gives the `graph.*` change sets that MCP wrote before 1.65.0, and their audit rows, an `mcp:graph_*` actor, a "backfilled" claim and a reason from the stored source. Dry run unless `APPLY=1`; idempotent; other nil-actor rows are left.

### Fixed
- MCP writes had no actor: the audit log showed none and Recent activity showed "unknown". They now record `mcp:<tool>` on the audit rows and the change set.
- Reviews applied or dismissed through MCP were credited to "generator"; they are now "agent".
- Audit rows now take a reason beyond deletes: an update's new `obsolescence_reason`, or the `source`'s `<task>` on a create, an update that set the source, or an MCP call.

### Changed
- Recent activity and System › Activity label change set kinds in words ("Graph write" instead of "Graph.write").

## [1.64.0] - 2026-10-29

Source facts: mark what's authoritative, and graph_mem proposes what it outdates, per project (#141).

### Added
- **Source facts**: an observation tagged `source-fact` on an entity inside a project is authoritative for that project. Mark / Unmark it in the Explore panel (undoable); agents write the tag with `graph_write` / `graph_edit`. Optional `replaces:<term>` tags are search hints. Source facts count as high-trust sources.
- **`memory_observations.outdated_by_id`** (the one migration): the fact that retired or superseded an observation. The panel shows **Outdated by:** with a link to the fact.
- **Candidates and the legacy guard**: a fact's candidates come from its own project only (vector similarity within `fact_supersede_max_distance`, 0.45, plus escaped term match). Related entities without a project are listed apart and never auto-applied. Statements that name another project are kept. A version, an environment or a work-log entry puts the row in context, so it is never auto-applied.
- **The judge**: the local LLM rules superseded / still valid / unrelated, 8 candidates per call in JSON mode, parsed strictly. Age is not evidence. Without the LLM every row is `unjudged` at confidence ≤ 0.5.
- **"Outdated by a fact"** review kind (Review › By kind): `FactSupersedeJob` runs when a fact is added, its text changes or the tag is added (`fact_supersede_enabled`, on). Supersede (with an editable replacement) or Retire, undoable. Dismissing suppresses that pair only.
- **Find & supersede** (`/review/supersede`, operator only): search a project's observations (or all projects, view only), optionally with a fact's candidates. Supersede or retire up to 200 rows in one undoable change; source facts are never selectable there.
- **`detect_contradictions` `mode: "outdated_by_fact"`** (no new MCP tool; `/mcp/maintenance`): `fact_observation_id`, `terms`, `seed_review`; returns new proposals with their review row ids, judging at most 16 candidates per call. `apply_maintenance_review` takes `action_params.fact_action` (supersede / retire) and `replacement`. The tool counts are unchanged (22; default 12, readonly 9, maintenance 22).
- **Auto-apply source fact supersedes** policy, **off** by default: only rows judged superseded at ≥ 0.9 (`auto_apply_fact_supersede_min_confidence`), unguarded, in the project, of facts an operator marked.

### Changed
- `summary_num_ctx` (System › Settings › Summaries; 0 uses `SUMMARY_NUM_CTX` or 8192; 2048-131072) is sent as `options.num_ctx` on every Ollama generation call, so long prompts are no longer cut silently. `SummaryGenerationClient#generate` takes `options:` (`num_ctx`, `num_predict`, `format`).
- Trust sources match by whole token: `docs:README.md` is a doc source, `docker-compose`, `undocumented` and `unverified` no longer count as doc or verified sources.
- Project scans never read `docs/plans/**`: plans describe work that hasn't happened yet.

### Fixed
- The `memory_observations` resource's `content` filter escapes `%`, `_` and `\` (they used to act as wildcards or escapes).

## [1.63.0] - 2026-10-29

System: health, one settings schema, backups with a typed restore, access and activity (UI-7a #138, UI-7b #140).

### Added
- **System › Health** (`/system/health`): one row per check, its status in words. The checks: database, embedding service (with the probe time), vector search, summaries, job queue (waiting and failed), last backup, backup folder (writable, or can be created by the first backup), scan mounts (each root, read-only or not), MCP access, guest access, version and pending migrations. A collapsed **Raw snapshots** section holds the old dashboard's diagnostics.
- **`/system/health.json`**: `{ version, status, generated_at, checks: [{ key, status, value }] }`, words only, with no path, URL or host name. Operator only; monitors use `/up`. `/system` redirects to Health.
- **System › Backups** (`/system/backups`): the backup settings, **Run backup now**, and the files with Restore and Delete.
- **System › Access** (`/system/access`): operator credentials, the guest, the MCP token and the session lifetimes, each as configured / not configured, never a value. Below them, the guest toggle and the MCP allowlists.
- **System › Activity** (`/system/activity`): every change set, newest first, 50 a page, with Undo while undoable. Home's activity card links to it.
- **Typed confirmations**, checked on the server (`422` and nothing done on a mismatch): backup restore (type the file name), **Regenerate all** embeddings (`REGENERATE`), **Drop indexes** (`DROP`) and audit-log prune (the row count). `typed_confirm_controller.js` only enables the button.
- `SettingsSchema`: one list of every settings field (group, page, type, range, label, help, validator). Settings, Backups and Access render from it. `enable_contradiction_detection` and `enable_stale_memory_scan` get a label and help.

### Changed
- Settings, Embeddings, Telemetry, the Audit log and Background jobs (from Projects & Data) move under `/system` (`System::` controllers, operator only).
  - The old `/operator/settings` (its `database_backup` and `mcp_access` tabs go to Backups and Access), `/operator/embeddings`, `/operator/telemetry`, `/operator/audit_logs` and `/projects/jobs` pages answer 301, and the old writes still work, until §6.D-6.
  - The exceptions are the four typed actions (restore, regenerate, drop indexes, audit-log prune): an old tab's form posts no `confirmation`, so it now answers `422`.
  - A stale Feature flags tab's guest toggle isn't saved either (the flash says so).
- Mission Control moves to `/system/queue` (System › Queue). `/operator/jobs(/*)` answers 301, keeping its query.
- A settings save writes only the posted group's fields. An invalid value answers `422` with the field marked and nothing saved (some tabs used to redirect with a flash, or save the valid keys).
- The guest toggle leaves Settings › Feature flags for System › Access, with the MCP allowlists. Home's backup, guest and MCP pills link to Backups and Access.
- Every System page uses the `ui-*` components plus `system.css`. Status badges are `ui-badge--*` modifiers.

### Removed
- `app/assets/stylesheets/dashboard.css` and its stylesheet tag.

### Fixed
- The "capped" hints on Exports and the import review show only when a root was cut (#137 follow-up).
- `enable_contradiction_detection` is reachable from Settings › Feature flags.

## [1.62.0] - 2026-10-29

Projects & Data: projects, scans, imports and exports in one place, with history.

### Added
- Projects (`/projects`): every Project root with its last scan, last import and pending scan-review groups (linking into Review › Scan review for that project), plus Open in Explore; a fixed number of queries per page.
- Scans (`/projects/scans`): the history, and one New scan form for a normal or a guided scan ("Guided (step by step)"). The path is checked as you type (`GET /projects/scans/check_path`, the same result as Settings › Project scans), and the scannable folders are clickable chips. A scan's own page (`/projects/scans/<id>`) follows it live and shows counters (files skipped outside the root or denylisted included), the fallback reason, errors, Continue / Stop and the steps of a guided scan, and its project's scan-review groups.
- Imports (`/projects/imports`): upload a GraphMem export or a Graphify `graph.json` (translated like `rails graphify:translate`, after asking for its project name) into the same review; the import history, command-line imports included, with every past report reopenable. Each import records its file, producer, project and result in its `OperationProgress`.
- Exports (`/projects/exports`): pick roots (Projects first, a name filter, up to 500 listed), export in the background with live progress, then download.
- Background jobs (`/projects/jobs`): the compactor, garbage-collector and relation-repair cards.
- `ExportJob.cleanup_old_exports` runs hourly (`config/recurring.yml`, development and production).

### Changed
- The Maintenance hub's parts moved: scans, imports and exports to Projects & Data, the background-job cards to Background jobs, the full MCP clients table to System › Telemetry. `GET /maintenance` redirects (301) to `/projects` (old `#background-jobs` / `#mcp-clients` bookmarks are forwarded); `GET /data_exchange/import_review` and `import_report` redirect (301) to the new import pages. The old scan and import `POST`/`PATCH`/`DELETE` routes still work and redirect to the new pages until §6.D-6.
- Import errors stay on the upload page (422 with the message) instead of redirecting to Home.
- The sidebar's Projects & Data group lists Projects, Scans, Imports, Exports and Background jobs.
- `ExportStrategy#root_nodes` is one bounded query (Projects first, then roots by name, at most 500).

### Removed
- The Maintenance hub page (`app/views/maintenance/`) and `MaintenanceController`.

### Fixed
- Explore's merge preview counts the entities that change project exactly below the cap: a child `part_of` two moving parents no longer uses up the walk's limit and hides another.
- A capped neighbourhood in `GET /api/v1/graph_data` keeps its lowest ids, as documented.
- "Show it" for a duplicate observation opens the panel page the duplicate is on.

## [1.61.0] - 2026-10-28

Explore: edit the graph from the canvas and the panel, merge with a preview, undo every change.

### Added
- Explore (`/explore`), for the operator and the guest: the graph canvas with a toolbar (scope: root view, full graph, a project, a neighbourhood or "from search"; layout; depth 1 or 2; entity-type and relation-type filters; fit) and the entity panel beside it. The scope is kept in the URL.
- Operator edits, each in its own `explore.*` change set with the operator as actor, shown in Home's recent activity and the panel's new Recent changes, with Undo in the toast for 10 minutes: rename and edit an entity (project roots: rename only), add an observation (exact duplicates refused, similar ones flagged with "Add anyway"; without embeddings the similarity check is skipped and the toast says so), edit one (superseding it, history kept), retire one, add a relation from a type picker, remove one, and move an entity under another parent with a confirm card (subtree size and project change; project roots can't move).
- Merges from Explore: drop a node on another of the same type, or "Merge into…", opens a dialog with a server-side preview (observations, relations re-pointed and dropped, aliases, children and project moves) and Swap direction; the merge is refused (409, nothing written) when the graph changed since the preview. `NodeOperationsStrategy#merge_into` takes an optional `before_merge:` check, default `nil`.
- Propose deletion: seeds a Review & Fix delete suggestion (source "operator") and links to it.
- `GET /api/v1/graph_data`: `project_id=` (a project and its `part_of` subtree) and `depth=1|2` with `entity_id`; invalid values are a `422`.

### Changed
- Ruby 3.4.12 (GitHub Actions' runners no longer offer 3.4.1). Re-create local RVM gemsets for the new version.
- `/graph` and `/graph?…` redirect (301) to `/explore` with the query string; Search's "Show as graph", "Open in Explore" and every other graph link open Explore.
- The entity panel shows the operator its edit forms and Recent changes; the guest's panel is unchanged.

### Removed
- The `/graph` page and its duplicate search form.
- The graph's hard Delete, "Delete All Duplicates" and the observation modal; deletes are proposals in Review & Fix.
- Every browser call to an `/api/v1` write endpoint and to `/data_exchange` `update_relation`, `delete_relation` and `delete_duplicate_relations` (the endpoints stay for agents and other callers).

### Fixed
- Errors reported to `Rails.error` (MCP internal errors, a failing Home widget) are logged.
- Exact search finds an exact name even when more than 1,000 aliases match first.

### Security
- `GET /api/v1/graph_data` (guest-readable) returns at most 2,000 entities per view, with `truncated` and `total` when the cap applies; no view reads more than 2,001 ids per query any more (a neighbourhood stops walking at the cap and marks its total `total_is_minimum`), and its query count no longer grows with the graph.
- The entity panel's observation page is bounded (past the end shows the last page), so a huge `page` no longer becomes a huge `OFFSET`.

## [1.60.0] - 2026-10-28

Search: one page for every mode of the agents' search tool, with filters the tool and REST search share.

### Added
- The Search page (`/search`), for the operator and the guest: Auto, Text, Semantic and Exact modes; Project, Match in, Types, perspective and date filters, all in the URL; results with the breadcrumb, score, matched fields, relation count and highlighted observation snippets (no embedding call). For the same arguments it lists the same entities in the same order as the `search` tool, and agents' context never reorders it. Old `/search?q=&strategy=` links still work.
- A read-only entity panel beside the results (`/entities/:id/panel`): aliases, description, observations by trust with Show obsolete, relations both ways by type, Open in Explore, and Open in Review for the operator.
- "Show as graph": opens `/graph?ids=` with the page's results and the relations among them, through the new `GET /api/v1/graph_data?ids=` (1 to 100 ids).
- `search` tool and `GET /api/v1/memory_entities/search`: optional `project_id` and `entity_types` filters, applied before ranking. The tool's `tools/list` entry changes accordingly (new properties and descriptions); invalid filters are a validation error (REST: `422`).

### Changed
- `search_in_*` now also apply in summary mode (default true; omitting them changes nothing).
- The search tool's logic moved to `GraphSearch` (shared by the tool and the Search page); with the new arguments omitted, results are unchanged.
- Docs: the 300-a-minute guest search budget is shared by every guest, so one busy guest can use it up for all of them until the minute passes.

## [1.59.0] - 2026-10-28

Home: a status-only page in lazy widgets.

### Added
- Home is status only: a health strip (database, embeddings, summaries, jobs, last backup, scan mounts, MCP access mode, guest access; each pill links to its page and says its status in words), graph counts, the review digest (top 5 groups, each opening the same group on Review, plus the inbox state), running and recent jobs with live progress, the last 15 change sets, active MCP clients, and a quick search (`/` focuses it). Each widget is a lazy Turbo Frame, so a slow embedding service never holds up the page.

### Changed
- The compactor, garbage collector and relation-repair controls, the project-scan and guided-scan forms, the full MCP clients table and the raw maintenance reports moved from Home to the maintenance hub (`/maintenance`), until Review › Generate and the Projects page arrive; their actions redirect there.
- The sidebar's Maintenance item reads "Maintenance (jobs, scans, data)".

### Removed
- The Approve/Dismiss buttons on the old Home scan-review list (Review has them) and the old Home Embeddings card (the Embeddings pill and `/operator/embeddings` cover it).

## [1.58.3] - 2026-10-27

Editable MCP allowlists and `bin/up` LAN detection.

### Added
- Settings › MCP access: add allowed IPs, hosts and origins at runtime, on top of the ENV values (which can't be removed there). Changes apply without a restart; changing hosts or origins closes open MCP sessions.
- `bin/up` starts the stack with the host's LAN subnet and host names as the MCP allowlist defaults (loopback and the Docker bridge range always kept); ENV and `.env` values override it.

### Changed
- `/api/v1` bearer requests use the same merged IP allowlist as `/mcp`.

### Security
- Project scans no longer follow a symlinked child to test whether it's a directory.
- Settings › MCP access can add public IP ranges only while `GRAPH_MEM_MCP_TOKEN` is set, as ENV can; without a token they are refused and stop applying.
- The MCP IP allowlist (on `/mcp` and bearer `/api/v1`) checks the connecting address as well as the one derived from `X-Forwarded-For`, so a client on another private address can no longer pass a narrowed list by forging that header. Behind a reverse proxy, a narrowed `GRAPH_MEM_MCP_ALLOWED_IPS` must now also list the proxy's own address (the Docker bridge range `172.16.0.0/12` usually covers it).

## [1.58.2] - 2026-10-27

CORS for /mcp from `GRAPH_MEM_MCP_ALLOWED_ORIGINS`.

### Fixed
- A browser client on an origin listed in `GRAPH_MEM_MCP_ALLOWED_ORIGINS` gets the CORS headers it needs on /mcp; before, only localhost and private-IP `http://` origins did, whether listed or not.

### Security
- /mcp grants CORS only to `GRAPH_MEM_MCP_ALLOWED_ORIGINS` (the transport's Origin list), no longer to every localhost port and private-network origin. /api is unchanged.

### Added
- Tests: /mcp preflight specs for listed, host-name and unlisted origins, an /api CORS regression guard, and two compat cases (a foreign Origin, another localhost port).

## [1.58.1] - 2026-10-27

`mcp` gem 1.8.2 and the Everything 2.0.1 compat harness.

### Security
- The compatibility harness runs `@modelcontextprotocol/server-everything` 2.0.1 (GHSA-mvf5-2qqv-rg3c: open CORS on 2.0.0).

### Changed
- `mcp` gem 1.8.2.

### Fixed
- A reply that can't be encoded as JSON (e.g. an invalid UTF-8 tool name echoed in its error) gets -32603 with the request id instead of HTTP 500 (mcp 1.8.2).

### Added
- Tests: a regression spec for the -32603 answer on `/mcp` and `/mcp/readonly`, and one compat case each in `http.json` and `stdio.json` (the stdio session keeps serving).

## [1.58.0] - 2026-10-26

UI-5a: review data model, limits, policies and contradiction rows (backend; the Review page is UI-5b).
UI-5b: the Review & Fix page, group actions with Undo, and the Review policies settings panel.

### Added
- Review rows carry a group key, anchor entity, project, normalized confidence and priority (`ReviewRowClassifier`, at seed time; `bin/rails review:backfill` for older rows), `resolved_by` and the `change_set_id` of the action that last changed them. A new `expired` status, and suppressions that can expire (`expires_at`, `source`).
- Limits at the source: per-run caps per kind and a backlog ceiling (`review_backlog_ceiling`, default 300); skipped items are counted in the report.
- Snooze (`CompactionReviewService.snooze`, kind `review.snooze`): a row leaves the queue until its snooze ends, with an expiring suppression.
- `contradiction` review rows: the scheduled stale scan seeds one per pair its contradiction pass finds (either order); applying keeps one observation (`action_params.keep_observation_id`) and marks the other obsolete, undoable for 30 days.
- Review policies (`ReviewPolicyRunner`, `ReviewPolicyJob`): nightly at 5:00 and after a compaction run, stale scan or project scan that seeded rows. Hygiene policies (`dangling`, `no_longer_flagged`, `expire_low_confidence`) are on, auto-apply (`auto_apply_relationships`, `auto_apply_expired_validity`) is off; each batch is an undoable `policy.<name>` change set and destructive kinds are never applied. Each run writes a `review_policy_run` report.
- Review actions return the undo handle (`change_set_uuid`, `undoable`, `not_undoable_reason`) with their usual keys.
- Review & Fix page (`/review`, operator only): a rail (Needs attention, By kind, By project, Errors, Scan review, Resolved, Policies) and a digest of the top 10 groups at or above `review_attention_threshold`, ranked by priority alone, with an inbox-zero state. Groups open in place; the detail pane shows each kind's card, editable fields and an apply preview (effects, warnings, undo window). Contradictions show both sides with "Keep this" and "Both are right". Search matches row values only.
- Group actions (apply high-confidence, dismiss, snooze) behind a confirm card: at most 100 rows, one change set each (`review.group_apply`, `review.group_dismiss`, `review.group_snooze`), and `409` when the group changed since its preview. Destructive kinds and contradictions have no group apply; group dismiss and snooze skip rows that aren't pending.
- Toasts offer Undo (`POST /changes/:uuid/undo`) when the action's change set can be undone, and say why when it can't. Review actions answer 200 (303 for HTML), 404, 409, 422, or 503 when a lock is busy.
- Keyboard shortcuts on /review: `j`/`k`, `Enter`, `a`, `d`, `s`, `e`, `r`, `x`, `/`, `1`/`2` (open the contradiction preview card) and `?` (help).
- Settings › Review policies: thresholds, caps and policy toggles, range-checked (`422` when out of range), with one audit row per changed key.
- `apply_maintenance_review` with `dry_run` returns a `preview` (effects, warnings, undo window).

### Changed
- `ignore` snoozes for 30 days (MCP `dismiss_maintenance_review` too); rows ignored earlier stay ignored.
- Bulk apply only applies relationship proposals and stale-memory rows; other kinds are skipped as "not bulk-applicable".
- The review queue pages in SQL (root-first rows, then priority); a text search scans at most 2,000 rows.
- Symmetric `relates_to` proposals have one signature for both directions.
- `MaintenanceReportRowCleanupJob` also prunes `expired` rows and long-expired suppressions, and keeps a snoozed row until its snooze ends.
- `list_maintenance_review` accepts `expired`; `apply_maintenance_review` describes contradiction rows.
- The sidebar's "Review queue" and "Scan review" open /review; the badge counts groups that need attention. The dashboard's review cards link to /review, and the scan card's actions return to the dashboard.
- `/data_exchange/compaction_review` redirects (301) to /review, and scan review to `/review?view=scan`.

### Removed
- The old compaction review page and its data_exchange actions, including UI-5a's Keep buttons. The suggest-merges import moved to /review.

### Fixed
- Dismissing a row recorded the suppression without the dismissal reason.
- A review action hit by a busy membership lock answered 500; it now answers 503 with a retry message.

## [1.57.0] - 2026-10-26

UI-4a: change sets, merge snapshots and undo (backend only).

### Added
- Change sets (`change_sets`): every `graph_write`, `graph_edit` and `graph_delete` batch, every merge (MCP, review apply, `/api/v1/memory_entities/:id/merge_into/:target_id`, the maintenance merge, compaction auto-merges), every `/api/v1` write and every review action (apply, dismiss, restore, ignore and the bulk variants) is recorded as one change set, with its actor and the entity it is about.
- Merge snapshots: each merge stores what the audit trail lacks (the source's columns and exact vector bytes, the moved observations, re-pointed and destroyed edges, the target's aliases before and after).
- Operator-only undo of merges (7 days), and of edits, creates, relation changes, observation obsolete marks and review actions (30 days): `ChangeSetUndo.call(uuid)` from the console or `POST /changes/:uuid/undo` (Turbo Stream toast). Refusals are all-or-nothing and say why (changed since, by whom and when; name or id taken; moved observations or edges). An undo is itself a change set; undoing it redoes the change. Sets with a hard delete of an entity or observation, or mixing merges with other writes, are recorded but not undoable. Guests get `403`; there is no MCP tool or `/api/v1` endpoint for undo.
- `ChangeSetPruneJob` (daily, 5:30 AM GMT): clears snapshots after 30 days and deletes sets older than 90 days that no audit row references.

### Changed
- Audit rows carry `change_set_id`.
- Compaction auto-merges are now undoable for 7 days (actor `compaction:<run_id>`, one change set per merge).
- `NodeOperationsStrategy#merge_into` takes `change_set_kind:` and returns `change_set_uuid` on success (MCP tool output is unchanged). It no longer retries a deadlock, lock-wait timeout or stale read inside a caller's transaction (a `graph_delete` batch, a review apply, a redo); the error reaches the caller.
- `graph_edit` (MCP and services): an edit refused because a concurrent writer (a merge, an undo, another edit) changed the same row is retried in a fresh transaction, up to 3 times. If it still can't land, or it runs inside a caller's transaction, it answers a retryable `concurrency` error (`code: "concurrent_write"`) instead of an internal error.

## [1.56.0] - 2026-10-26

UI-1: the app shell, a read-only guest role, and an enforced Content Security Policy (UI-1a and UI-1b).

### Added
- App shell: a sidebar groups the existing pages (Home, Search, Explore; Review & Fix; Projects & Data; System), marks the current page, shows the number of active review rows on Compaction review, and collapses behind a toggle below 1024 px. Skip link, toasts for flash messages (notices dismiss themselves after 6 s, alerts stay), and a page-header slot.
- A minimum design system: Tailwind v4 `@theme` tokens and `ui-*` component classes (buttons, inputs, badges, cards), `UiHelper`, and the Stimulus `nav` and `toast` controllers.
- A read-only guest account, **disabled until a guest password is configured** (`GRAPH_MEM_GUEST_PASSWORD` or Rails credentials `guest.password`; username `GRAPH_MEM_GUEST_USERNAME` / `guest.username`, default `guest`). Guests sign in on the same form, see Search and Explore (no edit items, no drag-and-drop) and a read-only badge, and can read the graph through 11 `/api/v1` read endpoints. The guest's username and password must differ from the operator's. Guest sessions expire after 2 h idle or 24 h, and end when the password changes.
- `enable_guest_access` (Settings › Feature Flags, default on): turning it off signs guests out on their next request.
- Guest searches (HTML and API, including entity reads ranked by `query`) are limited to 60 a minute per IP and 300 a minute across all guests, since a vector query costs an embedding call; operators and bearer-token clients aren't limited.

### Changed
- The layout no longer forces every page into a flex row; sign-in uses its own `auth` layout. The flash container (and Turbo Stream target) is now `toasts`.

### Security
- The Content Security Policy is enforced (it was report-only), with `base-uri 'self'` and `form-action 'self'` added; violations are still reported to `/csp-reports`. `/api-docs` keeps rswag's own policy: rswag-ui sends its header under a mixed-case key that Rails didn't recognise, so once enforced Rails would have stacked the app policy on top and blocked Swagger UI.
- Role checks are deny-by-default: a guest gets `403` on every page and `/api/v1` endpoint that isn't explicitly opted in, and a route-matrix spec walks every route to pin it. `/mcp*` ignores browser sessions, and ActionCable rejects guest sessions.

### Documentation
- `docs/guides/ui-guide.md`: a web UI guide for the operator and the read-only guest, with screenshots in `docs/images/ui/`.
- `docs/app_settings_reference.md` lists the Telemetry tab and the guest toggle; `docs/operator/telemetry.md` points at the sidebar; README, `docs/mcp_access_control.md` and `docs/architecture.md` describe the guest role and the enforced CSP.

## [1.55.3] - 2026-10-26

### Fixed
- The compaction and scan review buttons show their labels (Save, Apply, Dismiss, Restore, Ignore) instead of the raw action values.
- `MaintenanceReportRowCleanupJob` runs daily (5:15 AM GMT in production): approved, dismissed and ignored review rows older than the retention window are pruned. The retention (`compaction_review_row_retention_days`, default 30 days) is now in Settings › Telemetry.
- Dismissing a review suggestion you had edited suppresses both the original and the edited proposal (and Restore clears both), so the original isn't proposed again once its row is pruned.
- Merging two entities no longer calls the embedding service for each moved observation inside the merge lock; observation vectors don't depend on the owning entity.

## [1.55.2] - 2026-10-25

Completes the move to the official MCP Ruby SDK.

### Documentation
- `docs/guides/migrating-fast-mcp-to-mcp-gem.md`: a guide for any Rails app moving from fast-mcp to the `mcp` gem, written from graph_mem's migration. It covers the inventory, the decisions to make, the wrapper and server-per-profile pattern, a mapping table checked against `mcp` 1.8.1, the pitfalls, and the gates for the engine swap and the removal.
- `docs/protocol_compat.md` refreshed on 1.55.1: `compare.rb` passes with no unexpected difference (16 stdio and 27 HTTP cases), and graph_mem now answers every case as the plain `mcp` 1.8.1 server does; `clients.sh` passes 12 of 12, with every `auto` client on 2026-07-28. The Claude Code results are those of the automated check.
- README, `AGENTS.md`, `docs/architecture.md` (an SDK feature map), `docs/mcp_tools.md`, `docs/development.md` and `docs/troubleshooting.md` describe the `mcp` gem instead of fast-mcp, drop `/mcp/sse`, and explain `GRAPH_MEM_MCP_ALLOWED_HOSTS` for clients on other machines (they get `403` without it).

### Changed
- `ToolMutationPolicy::COMPACTION_VALVE_TOOLS` lists only registered tools (the alias names removed in 1.55.0 are gone); a spec keeps it that way. No behaviour change.

## [1.55.1] - 2026-10-25

### Added
- `script/mcp_compat/claude_client_check.rb`: the Claude Code client check (`docs/plans/claude-mcp-client-check.md`) as one command. It runs Part A directly, Part B through `claude -p` in both negotiation modes, and checks graph_mem's side independently (connections, prompts per profile, negotiated versions, `tool_invocations`, leftovers). Test tooling only.

### Removed
- The fast-mcp dependency (internal; no change on the wire). The tool `arguments` DSL and the prompt and resource class APIs it provided are vendored in `lib/graph_mem/mcp_schema/` (MIT; see `NOTICE.md`), `GraphMem::InvalidArgumentsError` replaces its error class, and the old transport, server patch and options are deleted. `dry-schema` and `addressable` are direct dependencies now. `spec/mcp/tools_list_snapshot_spec.rb` checks that `tools/list`, `prompts/list` and `resources/templates/list` are unchanged from 1.55.0 for every profile.
- `ParameterNormalizer`'s `bulk_update` path (the alias was removed in 1.55.0) and the unused root `mcp.ru`.

## [1.55.0] - 2026-10-25

MCP now runs on the official MCP Ruby SDK.

### Changed
- MCP is served by the official MCP Ruby SDK (`mcp` 1.8.1, pinned exactly) over Streamable HTTP (`/mcp`, `/mcp/readonly`, `/mcp/maintenance`) and stdio (`bin/mcp_stdio_runner.rb`). It includes the 2026-07-28 protocol: `server/discover` and the stateless per-request lifecycle, next to the `initialize` handshake (2024-11-05 … 2025-11-25). Tools, prompts, resource templates, profiles, the `ToolError` envelope (with `code`), `next_move` and telemetry are unchanged.
- Edge-case wire answers follow the SDK: unsupported `MCP-Protocol-Version` values, `"id": null`, a missing `jsonrpc` member, unknown or missing sessions, a second GET stream and malformed stdio lines. The 16 changed cases are listed in `docs/protocol_compat.md`, whose "Ruby SDK 1.8.1" column they now match.
- At the session cap (`GRAPH_MEM_MCP_MAX_SESSIONS`, 256 per profile path), a new session gets `503` instead of evicting an idle one. A session belongs to the profile path that created it. An `initialize` request is capped at 64 KiB, and a stdio line over `GRAPH_MEM_MCP_MAX_REQUEST_BYTES` ends the session.
- The `Host` and `Origin` headers are checked (the SDK's DNS-rebinding protection, always on). **Upgrade note:** clients on other machines that reach the server by IP or name need that host in `GRAPH_MEM_MCP_ALLOWED_HOSTS`; `localhost`, `127.0.0.1` and `::1` are always accepted.

### Added
- `GRAPH_MEM_MCP_ALLOWED_HOSTS`: extra `Host` names (any port) or `host:port` values the server accepts. Passed through `docker-compose.yml`.
- `GRAPH_MEM_MCP_ALLOWED_ORIGINS`: exact `scheme://host:port` origins accepted from browser-based clients. Passed through `docker-compose.yml`.

### Removed
- **BREAKING:** the legacy HTTP+SSE endpoint (`/mcp/sse`, `/mcp/messages`). Clients must use Streamable HTTP on `/mcp`, `/mcp/readonly` or `/mcp/maintenance`.
- **BREAKING:** the 18 hidden alias tools: `bulk_update`, `clear_context`, `create_entity`, `create_observation`, `create_relation`, `delete_entity`, `delete_observation`, `delete_relation`, `find_relations`, `get_entity`, `get_subgraph_by_ids`, `get_version`, `list_entities`, `merge_entities`, `search_entities`, `search_subgraph`, `update_entity`, `update_observation`. Clients must use the canonical tools: `graph_write` (`create_entity`, `create_observation`, `create_relation`, `bulk_update`), `graph_edit` (`update_entity`, `update_observation`) and `graph_delete` (`delete_entity`, `delete_observation`, `delete_relation`, `merge_entities`) take the old names as operation types; `search` replaces `search_entities`, `search_subgraph` and `list_entities`; `get_entities` replaces `get_entity` and `get_subgraph_by_ids`; `traverse_graph` replaces `find_relations`; `set_context` with `entity_id: null` replaces `clear_context`; and every successful result carries the `version` that `get_version` returned.

## [1.54.3] - 2026-10-25

### Changed
- Docs: fast-mcp v1.8.0 and the 2024-11-05 … 2025-11-25 negotiation range in the README, development and troubleshooting guides; `/mcp/sse` marked deprecated (kept for older clients). `docs/mcp_tools.md`'s `scan_project` entry matches the tool. (M-D3)

### Fixed
- An ambiguous entity name inside a `graph_write` / `graph_edit` / `graph_delete` batch returns the `ambiguous_name` error with its candidates again, instead of "An unexpected error occurred." (`GraphMutationBatch` now re-raises with `Exception#exception`, keeping every field.)
- `scan_project` and `POST /api/v1/scan` resume only a paused scan. Any other `scan_id` (a queued, running or finished scan, or another operation's id) is refused before anything is queued (`code: "scan_id_not_resumable"`, 422 on REST): before, a finished one replied `queued` and then failed in the worker, and a queued or running one started a second scan on the same row. The paused row is claimed atomically, so two concurrent resumes queue one job.
- Deleting a Project while a scan adds an observation or relation to it now fails with the retriable `project_changed_during_delete` (retry once) instead of `project_has_members` and re-parenting advice for members that don't exist. A member added in that window is still `project_has_members`.

## [1.54.2] - 2026-10-25

Fixes from the Claude Code client check (PR-3 step 5).

### Added
- MCP error envelopes carry an optional `code` naming the exact reason. `scan_project` refusals use the `ScanRootPolicy` codes (`not_mounted`, `denied`, `outside_filter`, …, plus `invalid_file_globs`), each with its own `next_move`.
- `graph_delete` deletes a `Project` root on the maintenance profile once no entity is scoped to it, and clears the client contexts that pointed at it. The default profile still refuses (`project_delete_needs_maintenance`); a Project with members is refused everywhere (`project_has_members`).

### Fixed
- `scan_project` (MCP) and `POST /api/v1/scan` record the scan as pending before replying, so `scan_project_status` / `GET /api/v1/scan/:id` find the `scan_id` straight away instead of answering "not found" until a worker starts the job. All three entry points share `ProjectScanJob.enqueue`.
- The stdio runner returns tool errors as the same JSON envelope as HTTP, instead of plain `Error:` text.

### Documentation
- `memory_graph` needs `include_relations=true` to return neighbours; `memory_entities` values must be percent-encoded.
- `docs/protocol_compat.md` describes the tool error envelope, its `code` and the stdio change.

## [1.54.1] - 2026-10-24

### Added
- MCP protocol compatibility cases in `spec/fixtures/mcp/handshakes/` (16 stdio, 27 Streamable HTTP): version negotiation, the 2026-07-28 fallback, `MCP-Protocol-Version`, session errors, id rules, body shape and size. Each case records graph_mem's answer and the v2.0.0 reference servers' (Memory, Everything), with a reason for every difference.
- `spec/requests/mcp_protocol_compat_spec.rb` asserts graph_mem's answers in the normal suite: HTTP through the Rails app, stdio through runner subprocesses. Wire-level only, so it carries over to the official `mcp` gem migration.
- `script/mcp_compat/compare.rb` replays the cases against running servers (graph_mem, the reference servers, and the official Ruby SDK 1.8.1 as an informational column) and fails on an unexpected difference.
- `script/mcp_compat/clients.sh` connects the Ruby SDK clients 1.8.0 and 1.8.1 and the TS client 2.3.1 to graph_mem (12 rows).
- `docs/protocol_compat.md`: supported protocol versions, how 2026-07-28 clients fall back, the client matrix, the Claude Code check results and the reference comparison.

## [1.54.0] - 2026-10-24

### Added
- Project scans in containers: the host user's home is mounted read-only at the same path (`${HOME}:${HOME}:ro`, override with `GRAPH_MEM_SCAN_HOME`); `GRAPH_MEM_SCAN_ROOTS` / `GRAPH_MEM_SCANS`; Settings › Project scans shows mounts (read-only/read-write), a runtime subfolder filter (default "Projects"), the always-blocked list and a path checker. `docs/container_scan_mounts.md` (Linux Docker; rootless Podman best-effort; SELinux, UID).
- MCP transport limits: a 4 MiB request body cap (`GRAPH_MEM_MCP_MAX_REQUEST_BYTES`, 413), a 256-session cap on Streamable HTTP (`GRAPH_MEM_MCP_MAX_SESSIONS`: at the cap the least recently active idle session is evicted, 503 only when all are busy), 409 on a second GET stream for one session, and the JSON-RPC `id` on 400/404 errors. Documented in `docs/mcp_access_control.md`.
- `graph_write` `on_duplicate: "skip"` with a `skipped` list (`"reject"`, the default, keeps the previous behaviour). Observations and relations that name a skipped *similar* entity are skipped too (`depends_on_skipped`), so the rest of the batch still writes.

### Changed
- `project_scan_roots` is replaced by `project_scan_subfolders` (relative to the scan root, editable at runtime); `PROJECT_SCAN_ROOTS` (never effective) is removed. Native installs default to home + "Projects", so scanning outside `~/Projects` (e.g. `/tmp/foo`) needs `GRAPH_MEM_SCAN_ROOTS` (e.g. `/tmp/foo`) plus a blank subfolder filter, since the filter applies under every scan root.
- fast-mcp bumped to steveoro v1.8.0 (handshake negotiation up to 2025-11-25, strict JSON-RPC, per-session subscriptions). **Legacy `/mcp/sse` clients:** every `/mcp/messages` POST must carry the server-issued `sessionId` (400 without it, 404 for an unknown one), and a legacy stream with no POST for 30 minutes is closed (fast-mcp's default `sse_idle_timeout`).
- Streamable HTTP and stdio negotiate 2024-11-05 / 2025-03-26 / 2025-06-18 / 2025-11-25; any other requested version gets 2025-11-25. 2026-07-28 clients fall back via the `server/discover` probe.
- `MCP-Protocol-Version` is validated on in-session requests (400 for unsupported values).
- CORS reflects allowed origins only (`Vary: Origin`); `MCP-Protocol-Version` is allowed and exposed.
- `initialize` advertises `resources.subscribe`/`listChanged` and `tools.listChanged` as false (graph_mem never sent them).
- MCP `initialize` now carries per-profile instructions (texts from 1.53.0, `GraphMem::McpInstructions`).
- **Behaviour change:** an exact duplicate entity name in `graph_write` now returns a structured `possible_duplicate` (`reason: "same_name"`) instead of a validation error.

### Security
- One `ScanRootPolicy` for the dashboard, `POST /api/v1/scan`, MCP `scan_project` and job start (previously the API and MCP accepted any directory). Hidden folders can't be scan roots or project folders, nor can `snap`/`Library`/`AppData`/`Maildir`/`Mail` directly under the scan root; a home folder (yours, `/root`, `/home/*`, `/Users/*`) can't be scanned as one project, and `/home` / `/Users` can't be scan roots. Inside a project, `.git`, `.ssh`, `.gnupg`, `.aws`, `.kube`, `.docker`, `.password-store` and secret files (`.env*`, keys, certificates, `credentials*`, `master.key`, `*.tfstate`, shell history, …; case-insensitive) are never read, even via explicit `file_globs`. `..`/absolute `file_globs` are rejected; symlinks resolving outside the root are skipped. A filter whose entries are all invalid allows nothing (only a blank filter means the whole root).
- `/api/v1` CSRF matrix specs for refused bearer writes with no session: a junk token gets 401, a valid token from a disallowed IP gets 403 (behaviour since 1.53.0).
- Import review page: its inline script moved to a Stimulus controller, ready for CSP enforcement.
- The graph UI's data_exchange JSON writes now require the CSRF token (the graph UI already sent it).
- `allow_guest` appends instead of replacing.
- Docs: the production 503 names only `OPERATOR_PASSWORD`; `GRAPH_MEM_MCP_ALLOWED_IPS` defaults to loopback + private ranges.

### Fixed
- Scanner applied `max_files` before sorting (non-deterministic file set).
- A JSON-array POST body was returned as the raw HTTP response (status/headers/body chosen by the caller); non-object bodies now get 400 -32600.
- The stdio runner wrote Rails/FastMcp log lines to stdout, breaking strict stdio clients (e.g. the Ruby MCP SDK); logs now go to stderr.
- Duplicate preflight now runs under the write lock (batch and single-op paths); concurrent duplicates return a structured response.
- Delete counts reflect rows actually deleted.
- A request with `"id": null` is refused (400 -32600) and never executed; id-less request methods are no longer executed behind a 202.
- An invalid UTF-8 object key in a POST body returns 400 -32700 instead of 500.

## [1.53.0] - 2026-10-23

### Added
- `graph_write` and `graph_edit` schemas now advertise the provenance/staleness fields the services already accepted (`source`, `confidence`, `valid_from`, `valid_until`, `tags`, `perspective`; relation `weight`/`properties`).
- `graph_edit` `update_entity` and `graph_write` `create_entity` take `aliases` as an array of strings: each is stripped, blanks are dropped, duplicates are removed case-insensitively (first spelling kept) and the list is stored `|`-joined. A legacy pipe-separated string is still accepted; an alias containing `|`, or an item that isn't a string or number, is rejected. In `update_entity`, `[]` or `null` clears the aliases.

### Changed
- **Agent-facing text is situation-first** (agent-rules AR-T): the skill description, the `search` / `graph_write` / `graph_edit` description openers, the `orient` / `recall` / `persist` prompts and the `next_move` hints now say *when* to recall (task start, before a convention, before first editing a file or component) and *when* to persist (corrections, preferences, locations, verified fixes), as one general rule per observation, superseding old rules with `graph_edit` instead of appending.
- **Skill follows the Agent Skills spec**: a "what, then when" description, `license: LGPL-3.0-or-later`, `compatibility` and a `metadata.graph-mem-version` kept equal to the app version; the recall/persist workflow, a Gotchas section and call templates live in `SKILL.md`, with tool details in `references/tools.md` and scans/dream-state/review queues in `references/maintenance.md`.
- **Memory homes**: prompts, the skill and its templates name one place per kind of memory: `<Project> Conventions` (BestPractice, part_of the Project), the global `User Preferences` (Preference; create it with the context cleared), and the entity an environment fact describes.
- New `GraphMem::McpInstructions.for(profile)` holds the per-profile MCP server `instructions` text (readonly omits the persist sentence). Not sent yet: it is wired in once graph_mem runs on fast-mcp 1.8.0.
- `rank_observations`' `next_move` no longer names write tools, which the readonly profile lacks.
- `docs/rules/README.md` has one install recipe for every agent: the skill in `.agents/skills/` (plus `.claude/skills/` for Claude Code) and a 10-line snippet in `AGENTS.md`. The graph_mem reference text moved into the skill's `references/`.

### Fixed
- Agent-facing hints no longer point at nonexistent operations (`graph_edit move_to_parent`, `graph_write update_entity`) or at the maintenance-only `dream_state_status` for default-profile sessions.
- Every agent now loads the repo's rules from one root `AGENTS.md` (Cursor, Codex, Copilot, Devin; Claude Code through `@AGENTS.md` in `CLAUDE.md`). The per-tool rule files in `.cursor/rules/` and `.devin/rules/` are removed; Cursor had been ignoring the `.md` ones.
- Agents in this repo (Cursor, Codex, Copilot, Devin via `.agents/skills/`; Claude Code via `.claude/skills/`) now discover the graph_mem skills; the stale Cursor skill shim is removed; `project_scan` moves to `skills/project-scan/` (renamed to match its skill name, linked from `.agents/skills/` and `.claude/skills/`, and run only on request).

### Security
- **UI-0 / F1 — XSS: replace all `innerHTML` template-literal sinks** in the graph UI with safe DOM construction. Six sinks fixed: `graph/tooltip.js` (label/type/aliases), `graph/context_menu.js` (node header, labels, edge info), `graph/observation_renderer.js` (`renderObservationCards`, `renderDuplicateWarning`), `graph/drag_drop_manager.js` (action-menu header, relation-form labels), `graph/modal_manager.js` (modal title + content node), `controllers/compaction_review_controller.js` (entity-search select options). New `app/javascript/lib/dom.js` provides `el()`, `text()`, `br()`, `escapeHtml()` helpers; pinned in importmap under `lib/`. Guarded by `spec/javascript_sinks_spec.rb` (static grep — any new `innerHTML = \`...\${` line fails CI) and `spec/system/escaping_spec.rb` (runtime: five examples covering the tooltip, context menu, observation/modal, drag-drop menu and compaction-review sinks with an `<img src=x data-probe=1>` payload via Selenium headless Chrome).
- **UI-0 / F2 — API authentication**: all `/api/v1/*` endpoints now require either (a) an active operator browser session or (b) a Bearer token matching `GRAPH_MEM_MCP_TOKEN` from an IP allowed by `McpAccessPolicy`. `ApiAuthentication` concern replaces the previous `skip_before_action :authenticate_operator!` in `Api::V1::BaseController`. Session expiry (idle 24 h, absolute 7 d) is enforced in both the browser and API paths.
- **UI-0 / F3 — Login hardening**: `Operator::SessionsController#create` calls `reset_session` before setting keys (session-fixation protection), stores `session[:role]`, `session[:user]`, `session[:signed_in_at]`, `session[:last_seen_at]` (legacy `session[:operator_signed_in]` still accepted for backward compat). Rate-limited to 10 POSTs per 3 minutes via `rate_limit`. Production deployments using the fallback `operator`/`changeme` credentials receive a `503 Service Unavailable` on GET /operator/login instead of the login form.
- **UI-0 / F4 — ActionCable authentication**: `ApplicationCable::Connection` now decrypts the session cookie and rejects connections that do not carry `role: "operator"` (or the legacy `operator_signed_in: true` key). Unauthenticated and non-operator WebSocket upgrade attempts are rejected.
- **UI-0 — CSP report-only**: `config/initializers/content_security_policy.rb` fully enabled in report-only mode (`Content-Security-Policy-Report-Only`). `script-src 'self'` + per-request nonce (via `content_security_policy_nonce_generator`/`content_security_policy_nonce_directives`); `style-src 'self' 'unsafe-inline'` (pending the asset-pipeline nonce work in UI-1). Reports accepted at `POST /csp-reports` (rate-limited, unauthenticated, logged at warn level).
- **UI-0 — Rswag access control**: Swagger UI at `/api-docs` is now gated behind `OperatorSessionConstraint` — non-operator requests see a 404 (route constraint not matched) instead of the full API documentation.

## [1.52.1] - 2026-10-19
- **`StructureDumpGuard.canonical?` tolerates a split-line trigger terminator**: a trigger created without the query-log tag (e.g. test env, where `query_log_tags_enabled` is off) dumps as `...)))` then `*/;;` on its own line — the previous `*/;;` check demanded a literal space, so a fresh dump of a healthy tag-less DB reported non-canonical. Now matches with any whitespace before `*/;;`.
- **`embeddings:add_indexes` is idempotent and repairs drift**: `EmbeddingIndexManager.add_indexes!` no longer dies with `Duplicate key name` on an already-indexed DB — `ADD VECTOR INDEX` is skipped per table when `idx_*_embedding` exists (or warns when the column is indexed under a different name), `MODIFY ... NOT NULL DEFAULT` runs only for nullable columns and is never applied to a NOT NULL column carrying an index (a default/dims drift there is reported as a warning with the `drop_indexes` + `add_indexes` repair path — the ALTER would have to rebuild the vector index), and `EmbeddingVectorTriggerManager.install!` is now convergent: it re-creates only missing or body-drifted triggers and reports `{installed, unchanged, skipped}`, leaving healthy DBs untouched (a trigger rebuild is DROP+CREATE, two auto-committed statements — skipping it on correct triggers removes the non-atomic window on re-runs). The result gains `converged`/`performed`/`skipped`/`warnings`; the rake task prints warnings and exits non-zero when `converged: false`, and the operator action flashes them as an alert. New migration `EnsureEmbeddingInsertTriggers` calls `install!` at migrate time — fixing the root drift (`AddEmbeddingInsertTriggers` only creates triggers when the columns are already NOT NULL, so a different migrate order could leave indexes but no triggers). Re-running the task is now the repair path when `db:schema:dump` warns "dump came from a DB without the embedding indexes/triggers".

## [1.52.0] - 2026-10-14
- **D2 — god-node reporting in `get_graph_stats`**: responses gain `god_nodes` (up to 10 entities whose degree — incoming + outgoing relations — exceeds the fixed threshold `> 100`, shaped `{ id, name, entity_type, relation_count }`) and `god_node_count` (the full qualifying total, uncapped). Degree aggregation is shared with `most_connected`; `GET /api/v1/maintenance/stats` reports the same shape and Swagger documents both fields.
- **C5 — `citation_check` on LLM summaries**: `summarize` parses `observation_id=N` / `[observation_id=N]` tokens out of the generated text (plural `observation_ids=` and comma-separated lists like `[observation_id=12, 13]` credit every id — a comma-continued number only counts when list-shaped: followed by `,`, `]`/`)`, or line end, so prose like `observation_id=7, 2026 plan` or `7, 2026.` never credits 2026) and reports `cited_ids`, `unknown_ids` (cited but not in the evidence set), `uncited_evidence_ids`, and `possible_hallucination` under `citation_check`. Diagnostics only — the text is never rewritten or rejected on unknown citations. Deterministic summaries omit the field entirely (they self-cite by construction).
- **r2/r3 — review-queue concurrency hardening**: `CompactionReviewService.apply` now locks the row (`with_lock` + reload + status re-check) so an apply racing a dismiss/rescan edit can never mutate a settled row; stale-memory seeding performs the candidate discovery itself as a locking read (`FOR UPDATE`, deterministic id order) — a concurrent apply/dismiss can no longer strike through a read-then-lock window, and rows settled mid-merge are re-checked `active?` so they are never merged into or retired. The `FOR UPDATE` is narrowed to a REAL index range: `maintenance_report_rows` gains a virtual generated `stale_entity_id` column (`COALESCE(JSON_VALUE(edited_payload), JSON_VALUE(payload))` — `effective_payload` semantics, so operator re-targets are honored) with index `index_mrr_stale_candidates(stale_entity_id, report_type)`, which the candidate read forces — under REPEATABLE-READ + `innodb_snapshot_isolation` a seed X-locks only the rows it can absorb into; a writer on another entity's stale row no longer waits on the seed's locks (a whole-queue `FOR UPDATE` scanned and X-locked every stale row because `JSON_VALUE` predicates filter but don't narrow the lock). `status` is deliberately NOT in the index: an apply's `update!(status:)` would move the row's index entry into a gap a waiting seed has next-key locked, and InnoDB resolves that by deadlocking the seed (errno 1213) — keeping the index on the immutable dimension means the seed just waits for the apply's record lock, then sees the settled row. `seed_report`'s transaction retries transient lock failures — ER_CHECKREAD (errno 1020 — statement-level abort under snapshot isolation) and `ActiveRecord::Deadlocked` (1213) — up to three attempts with light backoff around the whole transaction (the read view is fixed at the first consistent read). Absorption respects operator edits: new observation ids merge into `edited_payload` when present, never overwrite the original payload under it. The generated column yields NULL for non-numeric or oversized (19+ digit) entity ids and floors positive decimals to match Ruby's `to_i`. NOTE for dev databases that ran the r4 revision of `20261016120000`: the migration was edited in place — re-apply it with `bin/rails db:migrate:redo VERSION=20261016120000` (its by-name `down` makes the redo safe).
- **r2 — perspective hard filter fix + regression**: `search`/`subgraph` perspective filtering genuinely applies to both the obs-text match SQL and the vector observation channel (entity payload observations are filtered too). Note the documented distinction: perspective filters OBSERVATIONS — an entity can still surface via a name/type/alias match while carrying no in-perspective observations.
- **r2 — `caused_by` seed migration rollback narrowed**: `down` deletes only mappings whose canonical type is `caused_by`, preserving operator remaps like `triggered_by → depends_on`.
- **r2 — negation coverage**: the open-claim detector covers "not open", "not open anymore/any more", "isn't/wasn't/never was open" and `no longer|never was|isn't|wasn't` + unresolved/pending/blocked/outstanding/broken — while a bare `not` before other markers no longer suppresses the whole observation ("issue still open, deploy not blocked" still flags).
- **`get_callers` is permanently dropped**: callers use `traverse_graph` with `direction: "incoming"`, `relation_types: ["calls"]` — documented in `docs/mcp_tools.md`.
- **Service split**: `CompactionReviewService`'s apply half moved to `CompactionReviewApplier` — both files back under the 500-line rule, public API unchanged.
- **First-time import performance**: observation de-duplication plucks active contents ONCE per entity (cached) — entities created by the run itself never touch the detector, and pre-existing empty entities degrade to exact matching, so a first import issues zero detector queries instead of ~3 per observation; per-node `memory_observations_count` recount pairs are replaced by one grouped reconcile inside the same transaction; the relations pass preloads endpoint project/type once (no per-edge query) and matches existing triples with a composite `(from_entity_id, to_entity_id, relation_type) IN (...)` row-value clause on the unique index; `ImportMatchingStrategy` shares the same per-entity content cache; `GraphifyImporter.build_stats` walks `@edges` once. Multi-pass semantics, idempotence, semantic dedup on re-import, deferred embeddings, and transaction boundaries are unchanged.
- **structure.sql dump guard**: `db:schema:dump` now snapshots the file pre-dump and `StructureDumpGuard` restores it when a fresh dump comes from a DB missing the indexed embedding schema (NOT NULL columns, VECTOR KEYs, insert triggers) — an unindexed machine can no longer silently degrade the committed structure.sql. When the degraded dump carries schema_migrations versions the snapshot lacks (a new migration ran on that DB), the guard refuses to restore — the snapshot is written back and the task aborts non-zero so new DDL is never silently discarded; bypass with `GRAPH_MEM_ALLOW_UNINDEXED_DUMP=1` when indexes were dropped intentionally. `StructureDumpCleaner` also strips `AUTO_INCREMENT=N` counters — they reflect whichever local DB produced the dump and are pure diff noise (schema:load starts tables at 1; prod `db:prepare` migrates an existing DB and never loads the file).

## [1.51.0] - 2026-10-12
- **C3a — observation `perspective` (world/experience split, Hindsight port)**: `memory_observations` gains a nullable `perspective` varchar(16) — `world` for external facts, `experience` for work-log entries. CLOSED two-value vocabulary (hard inclusion validation — deliberately NOT the soft `suggestion()` pattern used for entity/relation types, since the filter semantics are binary). Writable via `graph_write` (observation attrs), `create_observation`, `graph_edit`/`update_observation`; serialized on every observation payload; NOT an `EMBEDDING_FIELDS` member (re-typing never re-embeds). `search` gains a `perspective` hard filter — `world` surfaces only factual observations, `experience` only work-log entries, omitted returns both (applies to obs-text matching, surfaced payloads, and the vector obs channel). Code-structure imports stamp `world` automatically (payload value wins, custom producers stay NULL — same conservative rule as the migration backfill, which types only `graphify`/`rails_ast_extractor` obs).
- **C3b — `caused_by` relation type (approved option A)**: canonical causal edge reads BACKWARD — `Effect -[caused_by]-> Cause`. Variants: `resulted_from`, `triggered_by`, `consequence_of`. Forward verbs (`led_to`, `resulted_in`, `triggered`) are deliberately NOT variants — mapping them would store the edge inverted (same trap as `contains`/`part_of`); they stay usable as literal types.
- **C4 — stale-memory revalidation (`StaleMemoryScanJob`)**: periodic scan (dev hourly, prod 4:30am) behind `Settings → enable_stale_memory_scan`, seeding `stale_memory` rows on the compaction review queue. DESIGN RULE (documented in code): staleness is DISCOVERY-ANCHORED, never time-anchored — there is no age-based detector on purpose; an old-but-undisputed fact (a to-do on a bug that was never addressed) keeps surfacing. Detectors: `valid_until` elapsed (the expiry the writer chose), `addressed_by_newer_edge` (Issue/Task obs still claiming open + a solves/replaces/resolves/fixes edge written AFTER the obs = discovered already addressed during traversal), `unrooted_after_rescan` (importer-stamped obs on entities no longer reachable from any Project tree), plus bounded vector contradiction detection (candidates limited to obs newer than the last scan's watermark — a cost bound, not a staleness criterion). Apply marks flagged observations obsolete via `mark_obsolete!` (keeps the audit trail); re-runs dedupe on entity+sorted-observation signature.
- **r19 fix — `conflict_hint` movers**: the `(moving: …)` list is now derived from the backfill's own apply batch (`membership` map passed through on the mid-apply re-raise, DB error kept as `cause`) — scope>0 lists batch rows targeting the clash scope, scope 0 lists stamped-but-unrooted rows. Without batch context the list narrows to unbacked stamps only, and never names same-name rows correctly rooted in other projects (a bare `name LIKE` scan misled operators and could crowd out the real mover).
## [1.50.0] - 2026-10-11
- Follow-up cleanup PR: service split + review-queue UX + accumulated nits.
- Service split: `RailsAstExtractor` constant indexing walks moved to `RailsAstExtractor::ConstIndex` and DSL/route emitters to `RailsAstExtractor::DslEmitters`; `GraphifyImporter`'s headless-import decision + reference-stub helpers extracted to `GraphifyImporter::Matching` (extended in — `GraphifyImporter.seed_ambiguous_relations`/`headless_decisions` keep their call sites). All files back under the 500-line rule.
- Review queue UX: kind filter tabs with counts scoped to the current status filter (status counts likewise respect the kind filter); `q` search over row payload values (JSON keys no longer match); "Apply selected" bulk action (iterates `apply`, skips non-actionable rows, reports per-row failures in the flash); per-row cards render inside `turbo_frame_tag` and row actions answer with turbo streams — the acted card is replaced/removed in place and the flash updates, no scroll reset and no stale flash.
- `delete_entity` rows now show a children warning split into "N children queued for deletion too" vs "N children will be left parentless" — applying a row NEVER cascades into child entities, by (possibly temporary) design choice documented in code.
- Extractor fixes from PR #101 review: restated-path resolution restricted to multi-segment heads matched against any enclosing segment (`module Admin; class Admin` → `Admin::Admin`, `module A; module B; class A::X` → `A::X`); absolute names (`::User`, `class ::TopLevel`) resolve top-level only; `source_type:` on through associations wins over `source:`; mixin stubs emit `Module` type; `class << self` defs emit `Owner.self.name` Method nodes (`def self.name` receiver form emits `Owner.name` — different labels by approved design choice).
- `module` declarations emit `entity_type: "Module"` everywhere (index, parents, edge targets, DSL owners, stubs) instead of duplicating a `Class:` node; on import EXECUTION a stored Class↔Module collision retypes only for unclaimed reference stubs or entities already inside the imported project's subtree (v1.49 leftovers) — match/preview stays read-only. Project-scoped names make true cross-repo same-name collisions impossible, so the declared-name skip is narrowed, not gone: two declarations of the same NAME coexist under their own scopes, but a foreign Class↔Module DECLARATION of an already-declared constant still skips (retype only reaches reference stubs and own-subtree leftovers).
- **Project-scoped entity names** (Steve-approved design option b): `memory_entities` gains a nullable `project_id` FK to the owning Project root plus a generated `project_scope` column (`COALESCE(project_id, 0)`) backing `UNIQUE(project_scope, name)` — entity names are unique within a project scope, globally only in the shared `project_id IS NULL` namespace. Import execution scopes every match/create to the imported project's scope (the first Project-typed tree root claims it); `ImportEntityResolver` resolves `name`/`entity_id` args inside the client's context-project scope first (matching tools get `project_id` on every serialized entity). Reference stubs stay global (`project_id NULL`): a repo that only *references* a foreign constant parks it in the shared namespace, and the first repo that *declares* it claims it into its project via a `part_of` replace + `ProjectMembership.sync!`; two or more declaring projects leave the stub global and queue `AMBIGUOUS`/`repoint` proposals. `graph_mem:backfill_project_ids` rewrites existing rows' `project_id` from `part_of` ancestry (`dry_run` supported, migration reversible — rolling back with a duplicate global name left fails `down` non-atomically since MariaDB DDL auto-commits, so dedupe global names before rolling back; a re-run `up` repairs); the backfill walk skips stub-tagged edges and does not descend into nested Projects (each Project scope is its own), and compute+apply run under a shared advisory lock (`GET_LOCK graph_mem.project_membership`, also taken by `ProjectMembership.reassign!` and every part_of writer that routes through it) so a live re-parent can't be stamped under its old project. The lock name is `graph_mem.project_membership:<database>` (DB-namespaced), acquired by every outermost membership entry point — importer execute, node ops move/merge/delete, `graph_write` create ops, `graph_delete` call/execute_one, compaction-review deletes — BEFORE opening its transaction (mid-transaction `GET_LOCK` deadlocks); MCP writes wait up to 60 s on it, and a timeout raises the retryable `LockTimeout` (mapped to `OperationFailed` concurrency — "retry shortly", never a name-conflict message). Lock statements (`GET_LOCK`/`RELEASE_LOCK`, membership and embeddings locks alike) bypass the ActiveRecord query cache — a cached release never reaches MariaDB and would leave the pooled session holding the lock until recycle. Note for `relations_cross_repo` readers: the counter now also includes in-subtree edges targeting the repo's OWN global reference stubs (previously uncounted bridge candidates).
- `part_of` gains `is_part_of` variant only — `member_of`/`component_of` are NOT part_of (membership is many-to-many); `import_upload` rejects files over 64 MB with a friendly error pointing at the rake imports; reference-stub detection batched once per import; scan_review rows record the real producer name (UI upload path included); passthrough observation confidence clamps numeric values to [0,1] while a missing/non-numeric key stays NULL; `flash[:error]` now renders (alert styling); extractor parse cache cleared after the emit pass. Backfill apply is atomic — every stamp rolls back on a mid-apply conflict (rake task and migration surface a `conflict_hint` instead of a raw `RecordNotUnique`: the occupying rows are looked up by scope + LIKE prefix and reported by id, branching the wording on a global-scope vs in-project clash — never parsed out of the DB message, which misleads on apostrophe or truncated names); reference stubs annotate their referrers with the CANONICAL stored relation type (`imports_from` → `depends_on`) so second-declarer re-imports re-match the stored edge instead of parking a new stub; `import_project_entity_id` pins scope through the payload ROOT's own merge decision only (a nested child merging into another Project can't hijack it).
## [1.49.0] - 2026-10-10
- Added `RailsAstExtractor` (`app/services/rails_ast_extractor.rb`): a deterministic Prism-only extractor that walks `app/models`, `app/controllers`, and `config/routes.rb` and emits a graphify-compatible `graph.json` — classes/modules with `def` methods, `belongs_to`/`has_many`/`has_one`/HABTM association edges (`class_name:` wins, else Zeitwerk-order symbol→constant resolution; `through:`/`source_type:`/`foreign_key:` kept in `properties`), `include`/`extend`/`prepend` → `mixes_in`, `scope`/`enum` → Method nodes, `delegate ... to:` → `delegates_to`, and `resources`/`resource`/verb routes → `Route` entities (`GET /swimmers/:id`) `part_of` routes.rb with `routes_to` edges to `Controller#action` Method nodes. Every edge carries `properties.provenance = "RAILS_DSL"` and `source = "rails_ast_extractor"` so rescan diffing stays in its own bucket.
- Producer-namespaced rescans: `GraphifyRescan` methods take a `source:` (default `"graphify"`), and a payload may declare `"producer"` — importer stamps that name on provenance observations, `properties.source`, and the `rescan` marker, so a rails_ast rescan diffs only rails_ast facts and never flags graphify's (or another producer's) observations/edges. The claimed name is gated by a `KNOWN_PRODUCERS` allowlist (`graphify`, `rails_ast_extractor`) — an uploaded payload cannot mint arbitrary trust sources.
- Resolution semantics: lexical (enclosing-namespace-outward) matches are `EXTRACTED`; a basename that matches exactly one constant in any namespace is an `INFERRED` reference to it; several distinct matches is `AMBIGUOUS` → withheld to `scan_review`; none is an honest dangling reference (`INFERRED`) that merges when the owning repo is imported.
- Folded-A4 cross-repo bridging: `apply_relations` skips edges whose SOURCE lives in an excluded foreign subtree, and skips in-subtree → foreign-endpoint edges too UNLESS the far endpoint is a reference-only stub (`endpoint_reference` flag) — declared-name collisions between repos still skip (the second repo's own subtree is dropped, follow-up scope). Bridged edges are tagged `properties.cross_repo = true` and counted in `ImportReport.relations_cross_repo`.
- Vocabulary: `belongs_to`, `has_one`, `delegates_to`, `routes_to` are canonical relation types (alongside `has_many`); `belongs_to` is no longer a `part_of` variant — association edges are cross-cutting, not hierarchical, and would otherwise have been rejected or silently re-parented. `EDGE_RELATION_MAPPINGS` covers the Rails DSL edge names; `classify` honors a producer `entity_type` hint (so `Route` nodes keep their type).
- Rake: `rails_ast:extract REPO=… [PROJECT=…] [OUT=…]` writes `graph.json`; `rails_ast:import REPO=… [PROJECT=…]` extracts and runs the whole pipeline headless with the same `RESCAN=0` opt-out.
- Reference stubs & claiming: unresolved extractor targets emit no provenance and a stub-tagged `part_of` edge (`relation_properties.reference_stub`); a later import that actually declares the entity replaces the stub edge with its real parent (single-parent `part_of` semantics), so the referencing repo's rescan cannot diff the declaring repo's facts as its own — the A→B→A flap is closed. Cross-repo bridging in `apply_relations` fires only for endpoints tagged `endpoint_reference` (importer-created stubs), never for operator-created entities.
- Rails DSL hardening: superclass now emits an `inherits` edge (retired by rescan relation diffing — no permanent "Superclass:" text contradiction); `enum` option kwargs (`prefix:`/`suffix:`/`default:`/`scopes:`/`validate:`/…) are parsed as options and accessor names are composed Rails-style (`prefix: true` → `state_free?`); `delegate` only reaches real associations; nested `resources` inside a `namespace`/`scope` keep the enclosing controller namespace and the parent's `:<singular>_id` segment; `root to:` and bare verb routes map by Rails convention.
- Safety & scale: each file is parsed once via a memoized cache with a 2 MB cap (`files_too_large` stat); `File.realpath` guards skip symlinks escaping the repo root — including `config/routes.rb`; constant and node lookups use O(1) basename/id indexes; passthrough node observations are re-stamped `source = producer_name` so uploads can't spoof trust; a rescan never proposes `delete_entity` for an entity another producer's active provenance still owns.
## [1.48.0] - 2026-10-09
- Added incremental rescans to `graphify:import`: payloads translated by `GraphifyImporter` carry `"rescan" => true`, and `ImportExecutionStrategy` auto-detects a re-import when the root already has graphify-sourced descendants — a second `graphify:import` of the same project reconciles stored provenance instead of only merging. `RESCAN=0` opts out (purely additive import).
- Design contract (documented in code): a Graphify `graph.json` is the FULL repository scan — absence of a previously imported entity/edge means the code was removed, not unscanned — so no coverage heuristic; the diff is scoped to the root's own `part_of` subtree and nothing is ever auto-deleted.
- Phase-1 observation diff (inside the import transaction, before the tree applies): entities vanished from the new payload get every active provenance observation `mark_obsolete!` ("removed in graphify rescan"); present entities whose `Defined at` lines drifted get `supersede!` with the replacement content ("moved in graphify rescan") — the merge pass then dedups the supersede replacement instead of creating a duplicate, and operator observations are never touched.
- Phase-2 relation diff (after `apply_relations`): stored graphify-sourced edges (`properties.source == "graphify"`) absent from the new payload — with both endpoints still present — are flagged.
- Post-commit, vanished entities and edges are queued as actionable `delete_entity`/`delete_relation` items in the `scan_review` queue (Project roots stay apply-protected); `ImportReport` gains `rescan`, `rescan_entities_flagged`, `rescan_relations_flagged`, `rescan_reparents_flagged`, `observations_obsoleted`, `observations_superseded`. Rescan logic lives in `GraphifyRescan` (`app/services/graphify_rescan.rb`), split out of `GraphifyImporter`.
- Same-tree moves: a stored entity whose `part_of` parent still sits inside the root's subtree is NO LONGER excluded as a foreign subtree — `foreign_subtree_paths` only excludes cross-project parenting (a class moved `lib/a.rb` → `lib/b.rb` keeps receiving its new provenance instead of ending with none). The move itself becomes a `reparent_entity` review item — unattended imports never re-parent, the operator applies `NodeOperationsStrategy#move_to_parent`.
- Restored items retire stale proposals: a pending `delete_entity`/`delete_relation` row whose target the new scan brought back is auto-dismissed ("restored in graphify rescan") so it can never be applied to live data.
- `PROVENANCE_PATTERN` accepts Graphify's `L<digits>` locations (`Defined at app/x.rb:L5`) so line-only drift supersedes instead of obsoleting.
- Rescan scoping honors the operator's merge decision: the root to diff is the merge `target_id` when picked, not the payload's namesake project; a failed import reports no rescan activity (the phase-1 diff rolls back with the transaction).

## [1.47.0] - 2026-10-09
- Added `GraphifyImporter` service: translates a Graphify `graph.json` (node-link format) into graph_mem's import-tree payload — Project → File → Class/Module → Method/Constant containment via `part_of`, one provenance observation per entity (`"Defined at <file><line>"`, `source: "graphify"`), and non-tree code edges (`calls`, `inherits`, `mixes_in`, `imports_from`→`depends_on`) emitted as name+type-addressed relations with `EXTRACTED`/`INFERRED` provenance in `properties`. `AMBIGUOUS` edges are withheld for review, never auto-applied.
- Import payloads now accept a top-level `relations` array: `ImportExecutionStrategy` applies them as a second pass inside the same transaction, resolving endpoints via `ImportEntityResolver` (name+canonical type); unresolved endpoints are counted (`relations_unresolved` in `ImportReport`) instead of failing.
- New canonical vocabulary: entity types `Method`, `Module`, `File`; relation types `calls`, `inherits`, `mixes_in` (+ `contains`, `imports`/`imports_from` mapped onto `part_of`/`depends_on`). `RelationshipDiscoveryStrategy::ALLOWED_RELATION_TYPES` accepts the new code relations so review proposals can apply them.
- Type-mapping seeds are now upsert-capable (`find_or_initialize_by` + update) so the moved `module` variant (Class → Module) and new variants land on existing databases.
- Added rake tasks: `graphify:translate GRAPH=… PROJECT=… [OUT=…]` writes a reviewable import file; `graphify:import GRAPH=… PROJECT=…` runs the headless flow (match → auto-accept decisions → execute with progress tracking) and queues ambiguous edges as `relationship_proposal` items in `scan_review`.
- Headless hardening (review-driven): root nodes merge only on an exact name+type match (never a fuzzy suggestion — `match.import_node` now carries the name/type); children whose existing `part_of` parent belongs to a different tree get the new counted no-op `exclude` action so whole foreign subtrees stay untouched (the `skip` create-fallback could orphan descendants).
- `graphify:translate` writes with `max_nesting: false`; malformed graph.json (non-object payload, non-array nodes/links, id-less nodes) raises `ArgumentError` up front; duplicate node ids are deduped first-wins, over-long labels (>255) are dropped, containment cycles and sub-trees deeper than `MAX_TREE_DEPTH` (64) are promoted to the project root — all counted in `stats` (`nodes_skipped_duplicate_ids`, `nodes_skipped_overlong`, `nodes_promoted_to_root`).
- Relation pass hardening: hierarchical (`part_of`) entries in `relations` are rejected and counted (`relations_skipped` in `ImportReport`), a single invalid edge skips-and-counts instead of rolling back the import, endpoints resolve via one (name, canonical type)→id map with preloaded existing-triple dedupe, and `ActiveRecord::StatementInvalid` (e.g. a truncated-`Too long` insert) surfaces as a failed report rather than escaping `execute`.
- Scale: `execute` suppresses inline embeddings and per-edge trust-score recompute during the transaction, enqueues a `backfill` maintenance job on success whenever any rows were created or merged (merge-only imports included — an alias merge clears `embedded_at` without creating anything), and recomputes trust once per touched entity; `EntityTypeMapping.canonicalize`/`RelationTypeMapping.canonicalize` are memoized (with `reset_canonicalize_cache!` called by the seeds). `graphify:import` also runs the embedding backfill synchronously after a successful execute, and observation de-duplication degrades to exact matching (instead of raising) while stored rows await their backfill.
- Embedding lifecycle is now explicit: `memory_entities`/`memory_observations` gained a dedicated `embedded_at` timestamp (indexed, back-filled for rows holding a real vector) tracking "has a real vector" — `with_embedding`/`missing_embedding` scopes are the single classification every embedding-related query goes through (the BEFORE INSERT trigger keeps filling the NOT NULL column with placeholder zero-vectors, which can no longer rank as distance-0 matches). `store_vector` writes the vector and the stamp atomically.
- Write serialization around bulk embedding: `ImportExecutionStrategy#execute` and `EmbeddingService.backfill_all` share a database-namespaced named lock (`GET_LOCK("graph_mem:<db>:embeddings")`) — the import waits up to 5 s, the backfill defers non-blocking (`backfill_all` returns `deferred: true`, `EmbeddingsMaintenanceJob` re-enqueues with a 60 s delay, and the maintenance report records `deferred` so a deferred run isn't logged as an empty success). `backfill_all` rescues per-row failures (incl. lock timeouts) leaving the row pending, and counts only rows actually written. `store_vector` is a compare-and-set on `updated_at` so a stale vector can never overwrite a row edited mid-embed, and `before_update` on both models clears `embedded_at` inside the same UPDATE whenever embedded fields change — even when the in-memory copy is stale — so a stamp landed between load and save cannot hide staleness.
- Fixed (pre-existing): `VectorSearchStrategy#search` no longer filters `entity_type IS NULL` for untyped searches (a dead filter since `62a46ca` that emptied the vector channel), and `search_observations` orders on the raw `MIN(VEC_DISTANCE_COSINE(...))` expression — `.pluck` rewrites `SELECT`, so ordering on the `vec_distance` alias raised "Unknown column" and the swallowed error made observation vector search always return `[]`. Both vector-distance queries also order on the computed expression `(vec_distance + 0)` to defeat MariaDB's ANN index scan, which fetches globally-nearest rows before applying `WHERE` and could starve the result on zero-vector placeholders. Relation endpoint lookup downcases name *and* type so unmapped entity types match case-insensitively.

## [1.46.0] - 2026-10-08
- Added temporal recall to read tools: `occurred_after`/`occurred_before`/`as_of` strict ISO 8601 params on `search`, `search_subgraph`, `get_entity`, `get_entities`, `get_subgraph_by_ids`, `summarize`, and the REST entity-search and summarize endpoints.
- Added `TemporalQueryParser`: temporal phrases inside `query` itself ("in October 2026", "during 2024", "Q3 2026", "last week", "past 6 months", "last spring", "since 2025", "as of …") derive a window automatically; explicit params win. Question filler words ("what", "changed", "tell me about", …) are ignored when judging whether a query is time-only, and invalid calendar dates are rejected.
- Added `TemporalWindow` semantics: dated observations match when `[valid_from, valid_until]` intersects the window (open bounds infinite); undated observations fall back to retention time (`created_at`); `as_of` is a point-in-time snapshot.
- Added a deterministic temporal channel to `HybridSearchStrategy`, boost-only for text queries: it re-weights entities already matched by text/vector/observation channels (in-window candidates rank first, then the rest) and never injects unrelated hits. Purely temporal queries — or queries whose residual terms match nothing (`retrieval.temporal.fallback: "temporal_only"`) — search by time alone, capped at 500 candidates (`candidates_truncated` flags the cap).
- Added `max_tokens` token-budget packing to the same read tools: validated strictly (integer 1–100_000; digit strings coerce, `0x10`/`5.7`/`1e3`/`+5` rejected), applied per page in `search` summary mode — the response envelope is estimated once (`envelope_tokens`) including a reserve for the MCP wrapper fields (`version`/`next_move`/`context`, conditional on an active context), items dropped from the requested page don't migrate (`dropped_on_page` + `retrieval.next_move` hint), with `retrieval.token_budget` / `token_budget` diagnostics (`max_tokens`, `estimated_tokens`, `truncated`).
- Added covering index `index_memory_observations_temporal_cover` on `memory_observations(status, memory_entity_id, valid_from, valid_until, created_at)` for the temporal channel.
- Resolved windows are echoed as `retrieval.temporal`; documented the feature in `docs/mcp_tools.md`.
- Fixed: migration class name for `change_action_mcp_session_capabilities_to_json_text` so fresh `db:migrate` works under Zeitwerk.
- Fixed: `db/structure.sql` trigger bodies no longer carry `/*application='GraphMem'*/` marginalia — fresh `db:schema:load` on MariaDB 11.8 works again; `db:schema:dump` post-processing strips the tag on future dumps.
- Note: the new covering index requires `db:migrate` on existing databases.
- Changed: temporal-only retrieval and the temporal fallback now treat an active project context as a ranking boost only — `scope: "global"` searches/summaries no longer drop other projects' in-window facts; a hard scope applies only when explicitly requested (`scope_entity_ids` or `scope: "context"`).

## [1.45.0] - 2026-10-08
- Pinned the GitHub-only FastMCP `v1.7.1` release at immutable commit `b10243c218c3d8a1a9f20e033314b647595938ca`, which adds `filter_prompts`.
- MCP prompts now follow connection profiles: prompts declare profiles via `mcp_metadata(profiles: ...)` and a `filter_prompts` block applies them to `prompts/list` and `prompts/get`. All concrete prompts explicitly declare their profiles; `mcp_profiles` inherits from the superclass when unset. The `MCP_PROFILE_NAMES` constant in both base classes now references `GraphMem::McpProfile::NAMES`.
- **Behaviour change on the readonly profile (HTTP and stdio):** `persist` is no longer listed there, and `prompts/get` for `persist` now returns JSON-RPC error `-32602` "Prompt not found: persist". `orient` and `recall` are unchanged; `/mcp` and `/mcp/maintenance` still serve all three prompts. The stdio runner (`GRAPH_MEM_MCP_PROFILE=readonly`) now correctly excludes `persist` at registration time.
- `McpServerPatch` boot-time guard: raises at startup if the fork's `handle_tools_list` signature changes (parameter check + version pin spec).
- Resource registration is now idempotent: `McpToolRegistry.register_with!` clears existing resources before re-registering, preventing duplicates from development code-reload.

## [1.44.0] - 2026-09-18
- Pinned the GitHub-only FastMCP `v1.7.0` release at immutable commit `55bdc57fb2bca88a7c99a0423eee083e912f7519`.

## [1.43.0] - 2026-09-18
- Pinned merged FastMCP `1.7.0.pre.4` with request-scoped in-place tool/resource filtering.
- Removed profile server cloning, filtered-server caches, and the formatter propagation shim; the Streamable HTTP transport now passes its Rack request through FastMCP context.
- Kept compatibility aliases hidden-but-callable while enforcing connection-profile eligibility at `tools/call`.

## [1.42.0]
- Pinned merged FastMCP `1.7.0.pre.3` with JSON-safe legacy results, safe error formatting, and pluggable request authentication.
- Replaced GraphMem's custom tool dispatch/error methods with FastMCP's `error_formatter`; only list visibility and filtered-copy formatter propagation remain patched.

## [1.41.0] - 2026-09-17
- Added an authenticated operator tool-telemetry dashboard with bounded trends, per-tool latency/error metrics, client/error/signature breakdowns, filters, and paginated invocation details.
- Added configurable 90-day telemetry retention, manual pruning, daily garbage-collector integration, and dashboard query indexes.

## [1.40.0] - 2026-09-17
- Pinned FastMCP `1.7.0.pre.2` with opt-in `outputSchema` and dual `structuredContent`/JSON text results.
- Added post-envelope output schemas for all 12 default GraphMem tools.
- Moved composite response routing to FastMCP request context and replaced private Rack cache access with a public API.
- Kept maintenance-only and hidden compatibility tools on their existing text-only output during the staged rollout.

## [1.39.0] - 2026-09-17
- Pinned GraphMem to the tested `steveoro/fast-mcp` fork with native MCP prompts and truthful tool-list notifications.
- Added `orient`, `recall`, and `persist` prompts plus additive version, context, `_meta`, and success `next_move` guidance.
- Folded context clearing into nullable `set_context`; `clear_context` and `get_version` remain hidden callable aliases.
- Standardized entity/relation possible-duplicate responses and added soft type examples with non-blocking typo hints.

## [1.38.0] - 2026-09-17
- Consolidated ten mutation tools into atomic `graph_write`, `graph_edit`, and `graph_delete` operation batches.
- Added shared mutation services with indexed errors, full rollback, Project protection, audit-reason preservation, and merge delegation.
- Added batch-wide entity duplicate preflight: a possible duplicate prevents every write and returns candidate details.
- Kept all prior mutation names callable but hidden from `tools/list`, with compaction-valve and telemetry coverage retained.

## [1.37.0] - 2026-09-17
- Consolidated entity discovery into `search`, with uniform summary, subgraph, and catalog response envelopes.
- Added `get_entities` for one-or-many entity loads with explicit all/internal relation projections.
- Extended `traverse_graph` to cover direct endpoint, type, and global relation queries.
- Kept six legacy read-tool names callable but hidden from `tools/list` so existing clients continue working while telemetry measures alias traffic.

## [1.36.0] - 2026-09-17
- Added explicit MCP annotations and profile membership to all 35 registered tools.
- Added `/mcp/readonly` and `/mcp/maintenance` Streamable HTTP profiles; `/mcp` now hides the 10 maintenance tools.
- Applied profile filtering consistently to `tools/list` and `tools/call`, including the legacy SSE endpoint and stdio runner.
- Added `GRAPH_MEM_MCP_PROFILE` for selecting the stdio catalog.

## [1.35.0] - 2026-09-16
- Added privacy-safe, queryable MCP tool telemetry in `tool_invocations`; only top-level argument keys are stored, never argument values.
- Added `graph_mem:tool_usage` reporting for per-tool traffic share, error categories, p50/p95 latency, and never-called tools.
- Hardened telemetry so database write failures cannot affect MCP tool results.
- Fixed the MCP access-policy CIDR spec to preserve the no-public-unauthenticated invariant.

## [1.34.0] - 2026-09-10
- Improved all tool descriptions.

## [1.33.0] - 2026-08-11
- Added the Project Scan Skill Companion: a dashboard UI for the human-guided, multi-stage `project_scan` skill with deterministic, no-LLM depth scanning.
- New `project_scan_skill` operation type and `ProjectScanSkill` service covering `birds_eye`, `architecture`, `usage`, `ui`, and `tests_and_docs` depths.
- `ProjectScanSkillJob` processes one depth per run, then pauses and broadcasts progress; operators continue or stop from the dashboard.
- New dashboard card shows the depth stepper, live progress, and Continue/Stop actions, reusing `OperationProgressChannel` and the `operation-progress` Stimulus controller.

## [1.32.0] - 2026-08-11
- Added live, real-time progress updates to the Project Scans dashboard card: active scan rows subscribe to `OperationProgressChannel` and update status, phase, percentage, and progress bar via ActionCable without page reloads.
- `ProjectScansController` now creates a pending `OperationProgress` record immediately when a scan is triggered, so the dashboard can subscribe before the background job starts.
- `ProjectScanJob` and `ProjectScanner` broadcast `OperationProgress` snapshots at each phase and on completion/failure.

## [1.31.0] - 2026-08-11
- Added dashboard form to trigger project source scans (`ProjectScanJob`) with project root, mode, dry-run, and optional project name/aliases/file globs.
- Added filesystem-root allow-list validation before enqueuing scans, with the allowed roots configurable by operators via a new **Project Scans** tab in System Settings.
- `ProjectScansController` resolves `project_scan_roots` from `AppSettings` (with `PROJECT_SCAN_ROOTS` env fallback) and rejects paths outside the configured roots.

## [1.30.0] - 2026-08-10
- Added project scan feature + dedicated skill for manual execution without local LLM support for summarization.

## [1.26.0] - 2026-08-10

- Refactor streamable HTTP transport with thread-safe session management and stream lifecycle handling.
- Replace per-session response_queue with per-request thread-local queues to prevent concurrent POST races.
- Introduce session leasing with active_requests counter and last_active_at tracking under @sessions_mutex.
- Implement per-stream state (queue, io, closed flag, mutex) via register_stream/unregister_stream; each GET opens its own stream.
- Add lazy session reaper (60s interval, 30min timeout) to prevent stale sessions to bloat memory.

## [1.25.0] - 2026-08-09

- Implemented Streamable HTTP transport alongside legacy SSE for MCP.

## [1.21.0] - 2026-07-31

- Implement import observation duplicate distance settings and validation; enhance import handling with relation direction support. Vers. 1.21.0.

## [1.20.0] - 2026-07-31

- Improved SummarizeTool with a focused context parameter; bundle updates; enhance data exchange and memory entity handling with new relation validation and improved observation ranking; hardened relation-integrity, context scopes, import matching, ranked and ordered observation limits, dream-state discovery and focused specs

## [1.11.0] - 2026-07-30

- Added entity_type as a parameter for CreateEntityTool, SuggestMergesTool and VectorSearchTool; updated documentation + bundle updates; improved DreamStateCompactor with more strategies from GraphIntegrityService

## [1.10.1] - 2026-07-18

- Added `summary_observations_per_entity` setting to control how many observations are included in each entity summary
- Fixed parameter inversion in a private method call in SummarizeService
- Add compaction review UI with editable suggestions and suppression tracking
- Replace in-memory report items with `MaintenanceReportRow` model for persistent review queue
- Add `MaintenanceReportSuppression` model to track dismissed suggestions and prevent duplicates
- Support editing merge targets, relation endpoints, and parent assignments before applying
- Add status filters (active/dismissed/approved/ignored) and kind filters (entity_merge/relationship_proposal/orphan_parent)
- Implement bulk dismiss


## [1.9.8] - 2026-07-15

- Add `summarize` MCP tool and `POST /api/v1/summarize` for query-scoped summarization with deterministic source-backed evidence
- Add optional LLM synthesis via `SummarizationConfig`, `SummaryGenerationClient`, and operator **System Settings → Summaries** tab
- Deterministic fallback when LLM summarization is disabled, unconfigured, or provider-unavailable; embedding and summary models remain independent
- Documentation: `docs/summarization.md`, updates to MCP tools, REST API reference, and app settings reference

## [1.9.6] - 2026-07-14

- Dream-state compactor: process one entity per batch with per-entity transaction isolation, advance cursor before processing, and skip per-entity errors instead of halting the run
- Harden `tree_walk` vector similarity query by using an in-memory `VEC_FromText` literal instead of a subquery against `memory_entities` and by running merge scan before deduplication
- `GarbageCollectionRunner` now deletes duplicate observations and repairs `memory_observations_count` counters
- `GraphIntegrityService` orchestrates `RelationIntegrityRepairer`, `GarbageCollectionRunner`, and a full counter recount; called by `GarbageCollectionJob` and before each new dream-state run
- Add OperationProgress tracking to import, export, compaction, and garbage collection jobs with real-time broadcasting
- Add CircleCI config

## [1.9.4] - 2026-07-13

- Prevent concurrent compactor runs; compactor review UI; increased concurrent stability

## [1.9.3] - 2026-07-10

- Fixes for multi-agent client tool usage; documentation update; dream state compactor 3rd phase: relationship suggestion + integration tests

## [1.9.1] - 2026-07-10

- Fixes for embeddings generation and connection testing; bundle update

## [1.9.0] - 2026-06-26

- MCP clients dashboard card: per-agent project context, recent activity, and last tool used (via `X-MCP-Client`)
- Embeddings operator dashboard v2: AppSettings-backed config (AppSettings → ENV → defaults) with dedicated Settings tab
- `EmbeddingConfig` module and `EmbeddingService.reset_instance!` for live config reload
- `EmbeddingIndexManager` with operator add/drop ANN index actions (rake tasks delegate to the service)
- `embedding_maintenance` MaintenanceReport from backfill/regenerate jobs; scheduled daily backfill via `EmbeddingScheduledBackfillJob`
- Embeddings page: config source badges, last job report, pending job hints; operator guide at `docs/operator/embeddings.md`

## [1.8.3] - 2026-06-26

- Operator audit log browse page with filters, pagination, and dashboard stat-chip link
- Standalone prune action for audit logs older than 90 days (with confirmation)
- Operator embeddings dashboard: coverage stats, connection test, and background backfill/regenerate jobs

## [1.8.2] - 2026-06-24

- Settings page behind front-end sign-in for operators; API & MCP remain auth-less
- Auto-backup feature

## [1.8.1] - 2026-06-24

- Protect Project nodes from being garbage-collected (urgh! +_+ ): no more "stale" nodes clean-up

## [1.8.0] - 2026-06-24

- Improved dashboard, with compactor run and garbage collector states, plus force run/pause controls

## [1.7.0] - 2026-06-10

- Added support for per-agent project context scoping via `X-MCP-Client` header
- Added "dream state" background job to periodically review knowledge base for "compactification" opportunities

## [1.6.0] - 2026-03-18

- Support for both camelCase and snake_case arguments; support for @modelcontextprotocol/server-memory-like syntax (models have been already trained excessively on that, so graph_mem syntax is prone to misunderstanding); improved ruleset with quick reference; updated docs

## [1.5.0] - 2026-03-12

- Improve search results with more nuanced weighting and ranking (cosine distance + quality gate)

## [1.4.2] - 2026-03-12

- Improved coherence in tool parameters naming; updated default global rules

## [1.4.1] - 2026-03-11

- Full OpenAPI compliance with metadata generation and improved API coherence
- Full CORS support for usage with browser-based UIs (e.g.: OpenWebUI)


## [1.3.0] - 2026-03-05

- Update to Rails 8.1.2
- Context persistance using Mutex (single-user, single conversation, thread-safe)


## [1.2.0] - 2026-03-04

### Added

- **Search box on landing page**: node search with both text & vector based strategy (switchable)

### Improved

- **Container setup**: README notes; simplified update process with just `docker compose up -d --build`; now container uses host network for an easier LAN sharing of the MCP service


## [1.0.0] - 2026-02-27

### Added

- **Vector semantic search**: Native MariaDB 11.8 VECTOR(768) columns with cosine distance indexing for entity and observation embeddings
- **Embedding service**: Configurable `EmbeddingService` using Ollama (or OpenAI-compatible) API via `OLLAMA_URL` env var; supports LAN-wide embedding host architecture
- **Hybrid search**: `HybridSearchStrategy` combining text-based tokenized search with vector similarity using Reciprocal Rank Fusion (RRF)
- **Entity type canonicalization**: `EntityTypeMapping` table normalizes free-text entity types to canonical forms (e.g., "workspace" -> "Project"), preventing graph fragmentation
- **Entity description field**: New `description` column on `memory_entities` for richer semantic context
- **FULLTEXT index**: Combined fulltext index on `(name, aliases)` for faster text search
- **Auto-deduplication**: `CreateEntityTool` checks for similar existing entities via vector search before creating; warns if a close match exists
- **Context scoping**: New `set_context`, `get_context`, `clear_context` tools to scope operations to a specific project
- **Merge suggestions**: New `suggest_merges` tool finds potential duplicate entities using vector similarity
- **Bulk operations**: New `bulk_update` tool for creating multiple entities, observations, and relations in a single atomic transaction
- **Docker Compose**: Production-ready `docker-compose.yml` with MariaDB 11.8 and Rails app; `docker-compose.override.yml` for development with hot reload
- **Docker MCP wrapper**: `bin/docker-mcp` script for stdio MCP transport via containerized graph_mem
- **Embedding backfill**: `rake embeddings:backfill` and `rake embeddings:regenerate` tasks

### Changed

- Upgraded to MariaDB 11.8 (Docker image) for native vector support
- `SearchEntitiesTool` now uses `HybridSearchStrategy` (text + semantic) by default
- `SearchSubgraphTool` merges vector search results with text search results when embeddings are available
- Dockerfile updated: includes MariaDB client libs, exposes port 3030, removes Thruster dependency for flexibility
- All entity-returning tools now include `description` field in responses

### Removed

- Dropped 5 unused `action_mcp_*` tables from the legacy ActionMCP gem

## [0.9.3] - 2026-01-28

### Changes

- Added data-exchange/management feature in graph_mem server landing page, with dedicated clean-up tab for manual node merging/moving/deletion
- Add also missing observations in skipped nodes during data-import
- Added support for relation edit/deletion in context menu
- Bundle update

## [0.8.6] - 2025-12-07

### Changes

- Generalized RVM sourcing in runner script to support multiple installation paths
- Bundle update

## [0.8.5] - 2025-08-02

- Set default value for `memory_observations_count` to 0
- Added tests for `delete_duplicates` API endpoint
- Added "delete duplicates" action to graph visualization in observation details show pop-up menu

## [0.8.4] - 2025-08-01

- Substitute deprecated :unprocessable_content status code with :unprocessable_content; bundle updated
- Fixed merge operation on node-to-node action in graph visualization
- Removed legacy `observations_count` (proper counter cache column: `memory_observations_count`)

## [0.8.3] - 2025-07-18

- Improved "knowledge graph visualization": contextual menu for nodes and edges, with options to navigate to related entities and observations; double-click to close up to a node subgraph; editable entity data

## [0.8.2] - 2025-07-02

- Tokenized search for entities, by name, aliases and entity_type, with overall relevance score (float)

## [0.8.1] - 2025-06-16

- Preliminary graph visualization with Cytoscape.js + Stimulus.js using the localhost Rails server


## [0.8.0] - 2025-06-13

- `update_entity_tool` to update an existing entity
- support for entity names aliases as pipe-separated strings


## [0.7.1] - 2025-06-10

- `db:append_json` task to merge matching objects in legacy memory.json data files into existing database rows
- `db:merge_entity` task to merge a single entity into an existing entity
- `db:project_report` task to generate a consolidated Markdown report with Mermaid diagrams for all projects in the database


## [0.7.0] - 2025-06-09

- MCP Resources for higher-level structured access:
  - `memory_entities` resource with advanced filtering, sorting, and relation inclusion
  - `memory_observations` resource with text search and entity inclusion
  - `memory_relations` resource with bidirectional entity inclusion
  - `memory_graph` resource for graph traversal starting from any entity
- Comprehensive documentation in `/docs` directory
- Support for pagination in all list operations
- Integration with Windsurf via STDIO transport
- Improved error handling with custom error classes

- Refactored MCP tools to use unified application tool base class
- Improved response formatting for better compatibility with Cascade MCP client
- Enhanced JSON serialization for better performance
- Updated README with more detailed installation and usage instructions

### Fixed

- Monkey-patched `FastMcp::Server#handle_tools_call` to fix tool instantiation issue
- Fixed response formatting for Cascade compatibility
- Corrected CORS configuration for cross-origin requests
- Resolved N+1 query issues in relationship traversal

## [0.6.0] - 2025-05-20

- SSE transport for real-time updates
- Support for complex graph traversal operations
- `get_subgraph_by_ids` tool for retrieving connected subgraphs
- Improved entity search with partial name matching

- Updated to fast-mcp 1.4.0
- Enhanced entity serialization with observation counts
- Better error handling and validation for tool parameters

## [0.5.0] - 2025-04-12

- Complete RESTful API at `/api/v1` for non-MCP clients
- Swagger API documentation
- Authentication framework (disabled by default)
- Database indices for improved performance

- Moved to Ruby 3.4.1
- Updated Rails to 8.0.2
- Refactored database schema for better performance
- Enhanced model validations

## [0.4.0] - 2025-03-05

- Relation management tools:
  - `create_relation`
  - `delete_relation`
  - `find_relations`
- Support for typed relationships between entities
- Database migrations for relation model

## [0.3.0] - 2025-02-18

- Observation management tools:
  - `create_observation`
  - `delete_observation`
- Support for attaching multiple observations to entities
- Observation count tracking

### Fixed

- Entity deletion cascade to associated observations
- Proper JSON-RPC error codes for common error scenarios

## [0.2.0] - 2025-01-27

- Entity management tools:
  - `create_entity`
  - `get_entity`
  - `search_entities`
  - `list_entities`
  - `delete_entity`
- Basic entity schema with name and type
- Integration with MariaDB

- Updated project structure to Rails 8.0 conventions
- Enhanced tool parameter validation

## [0.1.0] - 2025-01-06

- Initial project setup
- Basic MCP server implementation
- `version` tool
- Configuration for fast-mcp gem
- Project documentation and license
