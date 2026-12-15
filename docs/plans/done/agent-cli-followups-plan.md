# Agent-CLI follow-ups: feature-locked gate, full chain walk, Cloud switch, host setup script

**Written 2026-12-03 (Europe/Rome)** from `main` at `d547ae17` (1.97.0, vector PRs C and E merged). Answers recorded in chat before any code was written.

## Context

On 2026-12-03 a smoke test of the production app (v1.97.0, chains `devin,claude,ollama`) showed that no call reached Devin or Claude:
- every project had Cloud off, so the gate refused (`cloud_not_allowed`);
- `LLM_BRIDGE_URL` was unset;
- no bridge was running;
- both lockdown gates were stale, because both CLIs had auto-updated since Nov 4 (claude 2.1.318 → 2.1.335, devin 3000.11.234 → 3000.16.11).

Steve raised four problems:
1. The gate pins the exact CLI version and realpath. The CLIs update almost daily, so the bridge refuses a profile after every update.
2. A `summarize` request makes one cloud attempt. After Devin fails, Claude is skipped and only Ollama runs. Steve wants three entries to mean three tries, in order.
3. The Projects › Cloud control is an "Allow" button. Its "scans stay local" wording hides that summaries and judge calls do go to the cloud. It also doesn't say why scans don't.
4. Setting up the host takes many manual steps. Steve wants a quick setup built from the current chain settings.

Steve turned Cloud on for the scratch project "LLM Judge Smoke Test" (id 744) for production testing.

## Answers (Steve, 2026-12-03)

- **Gate:** feature lock. Stop comparing the CLI version and realpath. On each new CLI build, check without a model call that every lockdown flag the profile uses is still listed in the CLI's `--help`. A full re-gate is needed only when the wrapper or profile files change, a model is added, or a run trips.
- **Cloud scans:** one switch, plus an "Allow scans from <folder>" button. A line under the switch says what is sent.
- **Setup:** a one-line host script. A new idempotent `script/llm_bridge/setup.sh` does the steps. Settings › Summaries shows the one command built from the settings. This needs one text-only Ruby file added to `llm_bridge_isolation_spec`'s allowlist.
- **Shipping:** one PR, no version bump. CHANGELOG lines go under `[Unreleased]`, and it ships in the vector train's 1.98.0 release (PR I).

**Session decisions (mine, not asked):**
- Request-bound calls try every chain entry once, primary model only, each capped at `llm_inline_cloud_timeout`. Backup models stay background-only, so "3 options = 3 tries".
- An unusable answer (invalid JSON, anonymization round-trip failure) now moves to the next entry instead of skipping every cloud entry.
- `prompt_too_long` and `agent_cli_tool_use` still stop the chain: a scan part must split, and tool use is never hidden by another provider.
- Item 5 below (the judge's single-object parse) was not requested. It is a small, separate commit; strike it if unwanted.

## Hard rules (kept from the agent-CLI plan, docs/plans/done/agent-cli-backend-plan.md)

- No MCP tool, argument or description changes. `spec/fixtures/mcp/snapshots/*.json` stay byte-identical, with 12 / 9 / 22 tools.
- The default chain `ollama` stays byte-identical, so `characterization_spec.rb` is unchanged.
- The Rails app never spawns a process. The setup command is text only.
- Specs and docs use synthetic data only.
- Never decide staleness by age (no timestamps).

## Workflow

- Worktree `.claude/worktrees/acf`, branch `claude/agent-cli-followups`, off `origin/main`.
- Another agent works on vector PR D (#222), so rebase on `origin/main` before pushing. Only `CHANGELOG.md [Unreleased]` should conflict.
- First commit: this plan as `docs/plans/agent-cli-followups-plan.md` (now `docs/plans/done/agent-cli-followups-plan.md`, since 1.100.1), with the answers above. Then one commit per item.
- Open the PR ready for review, not as a draft.
- Commands: `source /usr/share/rvm/scripts/rvm && rvm use ruby-3.4.13@graph_mem && bundle exec …`; specs with `RAILS_ENV=test OLLAMA_URL=http://127.0.0.1:9`.

## 1. Feature-locked gate (script/llm_bridge/, plus the Ruby probe)

**Python:**
- `profile_schema.py`: two optional profile keys.
  - `help_args` (default `["--help"]`).
  - `help_unlisted_flags`: flags the CLI accepts but `--help` doesn't list. claude: `["--max-turns"]`; verified that `claude --help` doesn't list it.
- `agent_cli.py`:
  - `required_flags(profile)` takes every `--flag` token from `base_args`, `trust_args`, `max_turns_args`, `lockdown_args`, `model_flag` and the prompt flags, minus `help_unlisted_flags`. A new lockdown flag is then required automatically.
  - `missing_flags(profile, found)` runs `help_args` in a scratch HOME with a 10 s timeout and checks stdout and stderr. A flag matches only as a whole option (`(?<![\w-])--flag(?![\w-])`). The result is cached exactly like `cli_version` (realpath, device, inode, size, mtime, ctime, args; never expiring: the times are part of the binary's identity, because a renamed-in file can reuse the old inode; Graphy #223 round 1).
  - `check` prints the missing flags.
- `lockdown.py`: the gate FAILs at setup when a flag is missing. The record keeps `cli_version` and `cli_realpath`, now informational, and adds `required_flags`.
- `bridge.py`:
  - `gate_check` compares `cli_path` (the launcher found on PATH, or `AGENT_CLI_<NAME>_PATH`), `wrapper_digest` and `runs_dir`. A mismatch gives `gate_stale`.
  - It no longer compares version or realpath.
  - Then the flags are checked. A missing one gives the new 503 class `features_missing`.
  - Then the model check (`gate_missing`), as before.
  - `health()` adds `reason`, `missing_flags`, and the current versus gated `cli_version`.
  - New subcommand `bridge.py check --profile X --models a,b`: offline, exit 0 when the profile would serve those models. `setup.sh` uses it.
- Existing gate records go stale once anyway, because the profile files change the wrapper digest. `setup.sh` re-gates.

**Ruby:**
- `app/services/llm/bridge_client.rb`: `GATE_CLASSES` gains `features_missing`. `bridge_features_missing` falls through to the next entry, like `gate_stale`.
- `app/services/llm/bridge_probe.rb`:
  - keep `gate_reason`, `missing_flags`, `cli_version` and `gate_cli_version`;
  - widen `SHORT_TEXT`, so a version such as `2.1.335 (Claude Code)` passes;
  - `_bridge_probe.html.haml`, the `bridge:` locale strings and `lib/tasks/llm.rake` say which reason (stale, failed, missing, features missing, tripped) and suggest re-running the setup command. Today they only say "missing, failed or stale gate".

**Tests:**
- `script/llm_bridge/test/`:
  - `fake_cli.py` gains a `--help` listing, and a sidecar option to drop one flag.
  - `test_bridge.py`: a version and realpath change is still served; a `cli_path` change is `gate_stale`; a missing flag is `features_missing` (503); the health key set changes.
  - `test_lockdown.py`: the `FIELDS` set changes; a gate with a missing flag FAILs.
  - `test_agent_cli.py`: the flag cache follows a swapped binary; unlisted flags are ignored.
  - `test_profiles.py`: the schema keys.
- Ruby: `bridge_client_spec`, `bridge_probe_spec`, `bridge_probe_chains_spec`, `spec/requests/system/bridge_probe_spec.rb`, `llm_rake_spec`.

## 2. Every chain entry gets a try (app/services/llm/chain_run.rb)

- Remove `@cloud_over`:
  - drop `@cloud_over = true if request_bound? && !refused` in `cloud`;
  - in `classify`, `CloudCall::UNUSABLE` returns `:next_entry`, which skips this profile's other models but not the next entry;
  - drop the `@cloud_over` guards in `run_profile` and `run_named`.
- Keep `break if index.positive? && request_bound?`: requests use primary models only.
- Keep STAYS and refusals as they are.
- Worst-case wait of a `summarize` request: 2T + S. T is the per-attempt cap (`llm_inline_cloud_timeout`, default 20); S is `summary_timeout` (default 30). So about 75 s by default, against about 55 s today.
- Scan keyword batches (`FactKeywords::LlmWords` inside the reconcile transaction) stay bounded: at most `SCAN_LLM_BATCHES` (3) batches, stopping on failure. Each batch can now wait T longer, which I'll call out in the PR.
- Update the comments in `chain_run.rb`, `cloud_call.rb` and `app_settings.rb` (lines 63-64).
- Locale `system_settings.en.yml`:
  - `llm_inline_cloud_tasks`: "may try each host bridge profile in its chain once, primary model only";
  - `llm_inline_cloud_timeout`: "per attempt".
- Docs: `docs/summarization.md:171`, `docs/agent_cli_backends.md:67-70`.
- Specs:
  - `spec/services/llm/inline_gate_spec.rb:64` becomes "tries each cloud entry once, then Ollama". New examples: devin `bridge_gate_stale` → claude ok, and devin fails → claude fails → Ollama.
  - `inline_gate_spec.rb:77` wording changes to per attempt.
  - New `chain_profiles_spec` example: invalid JSON from devin → claude is tried.
  - Check `json_retry_spec` (single-profile chains, so it shouldn't change).

## 3. Projects › Cloud switch (app/views/projects/index.html.haml, projects.en.yml)

- The cell stays in `index.html.haml`, the only view on `cloud_architecture_spec`'s allowlist. No new partial or helper names the attributes. Locale keys must avoid the strings `cloud_allowed` and `cloud_root`.
- **The switch** is `button_to` styled as a switch (`role="switch"`, `aria-checked`, an aria-label with the project name). It uses CSS only (a new `.ui-switch` in `app/assets/tailwind/application.css`) and no inline JS, because of CSP.
  - Turning it on keeps `turbo_confirm`.
  - Turning it off has no confirm, as today.
- **The line under it**, using the `@scan_roots` already loaded (no per-row query; `projects_spec` pins the query count):
  - Off: "Nothing from this project goes to a cloud model; its LLM calls use Ollama when the chain lists it."
  - On, folder recorded and no different scan since: "Summaries and judge: cloud. Scans: from <folder>."
  - On, no folder recorded: "Summaries and judge: cloud. Scans: local (Ollama), no scanned folder allowed."
  - On, last scan in a different folder: "Scans: from <folder> only; <last folder> stays local."
- **The "Allow scans from <last folder>" button** shows in the last two cases when a completed scan exists, with a confirm. It re-PATCHes `allowed=true` with `root=<last folder>`. `Projects::CloudAccessController` already records the last scan's folder on that path. Two changes there:
  - a distinct notice and ChangeSet summary when Cloud was already on ("allowed cloud scans from …");
  - the `root_changed` guard is unchanged.
- **The turn-on confirm** says what goes: summaries and judge calls; scans only from <folder>, or none yet.
- **The note** replaces the stale "No cloud provider is configured yet". The controller computes from `Llm::Router.cloud_chain?(task)` either "No chain uses a cloud provider (Settings › Summaries), so this has no effect" or "Used by: summary, scan, judge chains".
- Docs: `docs/agent_cli_backends.md` §4 ("Projects page → Cloud → Allow") and `docs/summarization.md` "Turning it on".
- Specs: update `spec/requests/projects/cloud_access_spec.rb` and `cloud_access_realpath_spec.rb` (they read `cell form` and its confirm). New examples:
  - the switch's aria state;
  - each of the four lines;
  - the allow-scans button with no folder recorded and with a different folder, and its PATCH;
  - the note's two variants.

## 4. Host setup script, plus the one-line command in Settings › Summaries

**`script/llm_bridge/setup.sh`** (POSIX sh; shellcheck and `sh -n` in the `llm_bridge` CI job):
- `setup.sh --profile devin:swe-2.1,swe-2 --profile claude:haiku,sonnet [--port 8765] [--dry-run] [--write-env] [--no-service]`
- Idempotent steps:
  1. Preflight: python3 ≥ 3.9, and `agent_cli.py check` per profile (CLI found, flags present).
  2. `bridge.py init-token` when `bridge.token` is missing.
  3. claude only, when `claude.token` is missing: ask the operator to run `claude setup-token` and paste the token (no echo, written 0600 under umask 077).
  4. Per profile: `bridge.py check --profile X --models …`. Skip if it would serve; otherwise run `lockdown_test.sh` with those models, warning that it takes minutes and makes model calls.
  5. Systemd user unit: render `llm-bridge.service.example` with the checkout path and port into `~/.config/systemd/user/llm-bridge.service`, then `daemon-reload`, `enable --now` and `restart`. Without `systemctl --user`, print the `bridge.py serve` command instead.
  6. Print the `.env` lines `LLM_BRIDGE_URL=http://127.0.0.1:<port>` and `LLM_BRIDGE_TOKEN_FILE=<state>/bridge.token`, then `docker compose up -d app`. `--write-env` appends the missing lines to the checkout's `.env`.
  7. "Open Settings › Summaries › Check now."
- `--dry-run` prints the plan only.

**`docker-compose.yml`** (app service): add `LLM_BRIDGE_URL: ${LLM_BRIDGE_URL:-}` and `LLM_BRIDGE_TOKEN_FILE: ${LLM_BRIDGE_TOKEN_FILE:-}`. A blank value is `url_unset`, checked in `BridgeClient#reason`. The home mount already makes the token readable at its host path.

**Rails:**
- New `app/services/llm/host_setup.rb` (`Llm::HostSetup`), text only, with YARD comments:
  - the profiles and models of every chain, in order, deduplicated, reusing `Llm::Chain.models` / `Llm::BridgeProbe.configured_models`, with `agent_cli` resolved to `llm_agent_cli_profile`;
  - `#command`: the shell-escaped one-liner, with `cd <Rails.root> &&` when not in the container (`ScanRootPolicy.container?`), else "run from your graph_mem checkout";
  - `#warnings`:
    - a chain names a profile with a blank model;
    - the summary chain is cloud but `llm_inline_cloud_tasks` is blank;
    - no project has Cloud on, via a new `MemoryEntity.cloud_projects` scope in `memory_entity.rb` (already allowlisted).
- View `app/views/system/settings/_host_setup.html.haml`, rendered from `_summaries_panel.html.haml`'s aside: a `<details>` "Host setup". It shows the command in `%pre.system-code` with a copy button, the `.env` lines and the warnings. When no chain uses the bridge, it says so and shows nothing else. The view holds no bridge path literal.
- New Stimulus `app/javascript/controllers/clipboard_controller.js` (`navigator.clipboard.writeText`, then a toast).
- `spec/llm_bridge_isolation_spec.rb`: add `app/services/llm/host_setup.rb` to the allowlist. Exempt only that file from the `"llm_bridge"` string-literal rule, with a comment saying why (it prints a host command and never loads or runs it). Add it to the process-spawn ban list. I'll call out this lockdown-spec change in the PR.

**Specs:**
- `spec/services/llm/host_setup_spec.rb`: `devin,claude,ollama` → both profiles with their models; `agent_cli` resolution; backups deduplicated; escaping; each warning.
- `spec/requests/system/host_setup_spec.rb`: the accordion only for a cloud chain; the guest gets 403.
- Python: `test_setup.py` runs `setup.sh --dry-run` against `fake_cli`.

**Docs:**
- `script/llm_bridge/README.md` Install: `setup.sh` first, the manual steps kept below it.
- `docs/agent_cli_backends.md` §2-3.

## 5. (Not requested) Judge: accept a single verdict object

`FactSupersede::Judge#answer_list` (`app/services/fact_supersede/judge.rb`) also accepts a bare Hash that has an `id` key. On 2026-12-03, Ollama's `gemma3:4b` answered a one-candidate batch with `{"id":4592,"verdict":"superseded","confidence":0.95,…}`, and the row was stored `unjudged`. Add a spec in `spec/services/fact_supersede/judge_spec.rb`.

## Release

No bump. The CHANGELOG `[Unreleased]` gets a bold summary paragraph plus Changed, Added and Fixed lines, including:
- re-run `setup.sh` once after upgrading, because the wrapper digest changed;
- the new `features_missing` class;
- the per-attempt timeout.

## Verification

1. **Python:** `python3 -m unittest discover -s script/llm_bridge/test -v`, plus `sh -n` and `shellcheck` on `setup.sh`.
2. **Ruby:**
   - the touched specs first, then the full `bundle exec rspec` (MariaDB 11.8.10);
   - `bundle exec rubocop`;
   - the MCP snapshots must stay unchanged.
3. **UI:**
   - screenshots at 1280 and 390 px of the Projects switch in all four states and of the Settings › Summaries accordion, using a throwaway system spec as in graph_mem observation 4557;
   - `spec/system/content_security_policy_spec.rb` passes.
4. **Host dry run:** `sh script/llm_bridge/setup.sh --dry-run --profile devin:swe-2.1,swe-2 --profile claude:haiku,sonnet` on the workstation (no model calls).
5. **Production, after Steve merges and rebuilds:**
   - Steve runs the command from Settings, sets the `.env` lines and recreates the app container;
   - "Check now" shows both profiles usable;
   - `summarize` scoped to project 744, and a source-fact write there, show Devin answering in the `[llm]` lines of `docker logs graph_mem-app-1`. Stopping the bridge's devin path should show Claude, then Ollama.
6. **graph_mem:** supersede observations 4594 and 4596, which describe the old gate and chain rules, once merged.

## As built (2026-12-03)

- **CI:** no `ci.yml` change. The `llm_bridge` job already runs `sh -n` and `shellcheck` on `script/llm_bridge/*.sh` and discovers `test_setup.py`. That test's two full-run cases need a private `XDG_RUNTIME_DIR`: in a child process the scripts refuse a state dir under the shared `/tmp`, where the in-process `TRUSTED_ANCESTORS` patch doesn't reach. They are skipped where there is none (likely CI); the dry-run, preflight and argument cases run everywhere.
- **`setup.sh` additions:**
  - `--env-file PATH`, so the tests never write the checkout's `.env`;
  - the unit pins `AGENT_CLI_<NAME>_PATH` to the launcher path the preflight found, because a systemd user manager's `PATH` may not hold `~/.local/bin`, and the gate compares that path;
  - a path holding `"`, `\`, `%`, `$` or a control character isn't written into the unit (use `--no-service`);
  - the previous unit is kept as `.bak`.
- **`--dry-run`** also runs `bridge.py check` when the state dir exists. It reads the gate records and changes no setup.
- **Host setup:** one more warning, `bridge_unset` (graph_mem has no `LLM_BRIDGE_URL`), which was the production gap of 2026-12-03. When no chain uses the bridge, the block is a one-line note, not an accordion.
