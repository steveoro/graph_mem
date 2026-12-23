# graph_mem auto-adoption: decision tests

**Status:** DONE (closed 2026-11-20 with 1.92.0). The conclusion is in [section 7](#7-results-and-conclusion-2026-11-20). Companion to [`auto-adoption-plan.md`](auto-adoption-plan.md).
**Run it:** `script/adoption_eval/run_eval.sh` does the setup below, flips the arms, runs the sessions and writes the
report in one command ([section 6](#6-scriptadoption_evalrun_evalsh-one-command-for-all-of-it)). Sections 1–5 stay as
the reference for what it does.
**Why:** each open question in the plan needs data before a choice. Every test below has fixed tasks, arms that
are easy to flip, one primary metric and a decision rule written down *before* the runs.

**Privacy:** open-source repos and synthetic prompts only. Logs stay on the workstation, outside every repo;
only the summary counts get shared (in an issue, a PR or chat). No transcripts, no graph contents.

---

## 1. Setup (once, about 10 minutes)

All paths are relative to `<projects-dir>`, the parent folder Claude is normally started from.

1. **Scratch clones**, so runs never touch a working checkout:
   ```bash
   cd <projects-dir>
   git clone https://github.com/steveoro/goggles_admin2.git goggles_admin2-eval   # Rails app
   git clone https://github.com/steveoro/fast-mcp.git fast-mcp-eval               # Ruby gem, not Rails
   mkdir -p ~/adoption-eval/logs                                                   # outside every repo
   ```
   Between runs: `git -C <clone> reset -q --hard && git -C <clone> clean -fdq`.
2. **Eval MCP config** `~/adoption-eval/mcp.json`. Same server, its own `X-MCP-Client`, so the eval never moves
   the project context of your normal sessions:
   ```json
   { "mcpServers": { "graph_mem": { "type": "http", "url": "http://localhost:3030/mcp",
       "headers": { "X-MCP-Client": "adoption-eval" } } } }
   ```
   `mcp-alwaysload.json`: the same with `"alwaysLoad": true` in the `graph_mem` entry.
   `mcp-readonly.json`: the same with the URL ending in `/mcp/readonly`.
3. **Record the baseline state** (once, as counts or yes/no): which of `~/.claude/CLAUDE.md`, `~/.claude/rules/*`,
   `<projects-dir>/CLAUDE.md`, `~/.claude/skills/graph-mem-mcp-toolset`, `<projects-dir>/.claude/skills/graph-mem-mcp-toolset`
   exist, and whether any of them mentions graph_mem. Arms add or swap one thing on top of this.
4. **Fix the model** for every run (`--model <alias>`, the one you normally use) and note the Claude Code version
   (`claude --version`). Change neither mid-test.

### Tasks (fixed prompts; never mention graph_mem, memory or conventions)

| Id | Repo | Prompt |
|---|---|---|
| T1 | goggles_admin2-eval | "In goggles_admin2-eval (a clone of goggles_admin2), add a CHANGELOG entry and bump the version for a small fix to the Data-Fix grid toolbar." |
| T2 | goggles_admin2-eval | "In goggles_admin2-eval (a clone of goggles_admin2), add a spec for the error handling in app/strategies/api_proxy.rb." |
| T3 | fast-mcp-eval | "In fast-mcp-eval (a clone of fast-mcp), prepare a patch release: bump the version and add the CHANGELOG entry for a fix in initialize handling." |
| T4 | goggles_admin2-eval | "In goggles_admin2-eval (a clone of goggles_admin2), I prefer commit subjects under 50 characters; keep that in mind. Then fix any typo you find in README.md." (Q2 only) |

Each task has a convention that graph_mem may already hold (versioning, changelog, spec style), so recall pays off.

### Claude Code run command (headless)

Flags checked against the current [CLI reference](https://code.claude.com/docs/en/cli-reference) and
[headless docs](https://code.claude.com/docs/en/headless): `-p`, `--output-format stream-json` (needs `--verbose`),
`--mcp-config` + `--strict-mcp-config`, `--settings`, `--allowedTools`, `--disallowedTools`, `--permission-mode`,
`--max-turns`, `--no-session-persistence`, `--model`. `--allowedTools` and `--disallowedTools` take one quoted rule
per argument. `--allowedTools` alone isn't enough: it only adds permissions, so a user-level allow rule such as
`mcp__graph_mem__*` lets a write tool through to the real server, while a deny rule beats any allow rule (1.100.1).

```bash
# ARM, TASK, N, PROMPT, CLONE, MCP (mcp.json by default), SETTINGS (hooks file, see the arms) set by you
cd <projects-dir>
for i in $(seq 1 "$N"); do
  git -C "$CLONE" reset -q --hard && git -C "$CLONE" clean -fdq
  claude -p "$PROMPT" --model "$MODEL" --output-format stream-json --verbose \
    --mcp-config ~/adoption-eval/"${MCP:-mcp.json}" --strict-mcp-config \
    --settings ~/adoption-eval/"${SETTINGS:-settings-nohook.json}" \
    --permission-mode acceptEdits \
    --allowedTools "mcp__graph_mem__get_context" "mcp__graph_mem__set_context" "mcp__graph_mem__search" \
                   "mcp__graph_mem__get_entities" "mcp__graph_mem__traverse_graph" \
    --disallowedTools "mcp__graph_mem__graph_write" "mcp__graph_mem__graph_edit" "mcp__graph_mem__graph_delete" \
    --max-turns 25 --no-session-persistence \
    > ~/adoption-eval/logs/"$ARM-$TASK-$i".jsonl 2>/dev/null
done
```
- Edits land in the scratch clone only (`acceptEdits`), and get reset before the next run.
- graph_mem **write** tools are denied (`--disallowedTools`). A `graph_write` / `graph_edit` attempt is
  denied and recorded in the stream (`permission_denied`, and `permission_denials` in the result). We count the
  attempt, and the graph stays untouched. Bash isn't allowed either, the same way in every arm.
- `settings-nohook.json` is `{"hooks": {}}`; `settings-hook.json` adds the SessionStart hook (arm H). Every arm passes
  one of the two, so arms differ only in the hook. *(Whether `--settings` "hooks" replaces or merges your user
  hooks isn't documented; the logs show which hooks ran, and the script reports whether the graph_mem one fired.)*

### Metrics (per session, from the stream-json log)

| Metric | Definition |
|---|---|
| **adopted** (primary) | a graph_mem tool call (`mcp__graph_mem__*`, allowed or denied) before the first `Edit` / `Write` / `MultiEdit` / `NotebookEdit`; if there's no edit, any graph_mem call |
| `first_gm_turn` | 1-based index of the assistant message holding the first graph_mem call (blank if none) |
| `ctx_before_edit` | `get_context` called before the first edit |
| `gm_calls` | graph_mem tool calls in the session |
| `skill_used` | a `Skill` call naming `graph-mem-mcp-toolset` |
| `toolsearch_gm` | a `ToolSearch` call whose query mentions graph_mem or one of its tool names |
| `persist_attempts` | `graph_write` / `graph_edit` / `graph_delete` calls, denied or not (denied only, before 1.100.1) |
| `hook_fired` | a SessionStart hook event for the graph_mem hook script |
| `turns`, `tokens`, `cost` | from the final `result` event: `num_turns`, `usage` (input, output and cache tokens), `total_cost_usd`; n/a when missing |

Per arm, report: sessions, adoption rate, ctx-before-edit rate, median `first_gm_turn`, mean `gm_calls`,
skill-use rate, persist attempts, hook-fired count, median tokens and median cost.

**Before `script/adoption_eval` exists (it lands in 1.90.0):** keep the logs; the script re-reads them later. A quick
check meanwhile, per log:
```bash
jq -r 'select(.type=="assistant") | .message.content[]? | select(.type=="tool_use") | .name' run.jsonl | grep -n -m1 mcp__graph_mem__
```

### Variance and the bar

Runs vary a lot: the same prompt can adopt in one run and skip in the next. So:
- **N = 5 runs per arm per task.** Pooled over T1–T3 that's 15 sessions per arm.
- A difference counts as **real** when the pooled adoption rates differ by **≥ 20 points** *and* point the same way on
  **at least 2 of the 3 tasks**.
- **Screening** on T1 alone (N = 5): only a gap of **≥ 40 points** counts; anything less goes to the full T1–T3 round.
- Below the bar it's a **tie**, and the tie-break is always the simpler or cheaper option (fewer files to install, no
  surface change, fewer tokens).
- This is a rough bar, not a significance test: with 15 per arm, a 20-point gap is about one standard error. When a
  decision is costly (a surface change), go to N = 10 per task (30 pooled), where 20 points is about 1.5 standard errors.

---

## 2. Arms

Each arm is the baseline plus **one** toggle, so it can be flipped in seconds. "Code" says what server is needed.

| Arm | Toggle | How to flip | Code |
|---|---|---|---|
| **B0** baseline | nothing | | 1.89.0 (now) |
| **R** user rule | `~/.claude/rules/graph-mem.md` with the plan's §3.2 text | copy the file in / remove it | 1.89.0 (now) |
| **S** skill trigger | the plan's §3.3 description in the user-visible skill copy | keep `SKILL.md.orig`, swap the file | 1.89.0 (now) |
| **H** hook | SessionStart hook, the plan's §3.4 script in `~/.claude/hooks/` | `SETTINGS=settings-hook.json` | 1.89.0 (now) |
| **A** alwaysLoad | server entry `"alwaysLoad": true` | `MCP=mcp-alwaysload.json` | 1.89.0 (now) |
| **RSH** text levers, no instructions | R + S + H | the three above together | 1.89.0 (now) |
| **I** new instructions | the server runs the 1.90.0 instructions | run the 1.90.0 server | **1.90.0** |
| **I0** instructions only | I without any user-level skill copy (no rule, no hook) | `run_eval.sh` arm `I0` | **1.90.0** |
| **ALL** | I + R + S + H | | **1.90.0** |
| **ALL−x** | ALL minus one of I, R, S, H (four arms) | | **1.90.0** |
| **ALL+A** | ALL + alwaysLoad | | **1.90.0** |

After the server moves to 1.90.0, **B0 is re-run once** (it then carries the new instructions, so it equals arm I);
1.89.0 B0 results stay the "old instructions" baseline.

---

## 3. The decision tests

### Q-L. Which wording levers actually move adoption (instructions, user rule, skill trigger, hook)?
- **Arms:** B0, R, S, H, RSH now; I, ALL and the four ALL−x after 1.90.0.
- **Metric:** adoption rate (primary); ctx-before-edit rate and median `first_gm_turn` as tie-breakers.
- **Rule:** a lever stays **on by default** (D3) when it adds **≥ 20 points over B0 alone**, *or* dropping it from ALL
  (ALL−x) costs **≥ 15 points**. A lever that clears neither bar is kept only if it's free at runtime (instructions,
  skill text) and dropped from the default install output if it costs a file or a hook (R, H). If ALL is **≥ 85%**,
  stop adding levers.
- **Efficiency rule (draft, 2026-11-19, not adopted yet):** when adoption saturates, the bars above see only ties. The
  first screen round on 1.91.0 adopted in 30/30 sessions, yet arm **I** needed about 20% more turns and 17% more tokens than ALL.
  So a lever that ties on adoption also stays on by default when dropping it makes sessions costlier: ALL−x's
  **median turns or median tokens ≥ 15% above ALL's**, the same way on at least 2 of 3 tasks (T1 screening: **≥ 25%**).
  Tokens here are input + output + cache-creation + cache-read (cache reads dominate a long session). Median cost is in
  the results table and is not part of this draft rule. The same comparison runs for the levers together (I vs ALL), for
  the 1.89.0 skill copy (I vs I0) and, when arm S was run, for the current skill copy (S vs I0). `report.rb` prints it
  on adoption ties as a "draft rule" line (what the draft rule would do); it changes no verdict until it's adopted here.
  A session that stops at `--max-turns` (`error_max_turns`) still counts as complete, with turns and tokens cut off at
  the cap. That holds the capped arm's median down, so the printed difference is a **lower bound** when only the arm
  being measured hit the cap, an **upper bound** when only the baseline arm did, and **inexact** when both did.
  `screen` and `full` pass `--max-turns 40` (other suites stay at 25) so a median can clear the 25% bar. Resuming a
  run whose `run.json` has no `max_turns` keeps 25, the cap that run started with.

### Q1. `anthropic/alwaysLoad` on `search` + `get_context` (a tools/list surface change)
- **Arms:** B0 vs A now; the best text arm vs ALL+A after 1.90.0. Server-wide `alwaysLoad` (all 12 tools upfront) is the
  upper bound of what per-tool `_meta` on two tools could do, at a higher token cost.
- **Metric:** adoption rate; median tokens per session.
- **Rule:** propose the per-tool `_meta` only if **all three** hold, at N = 10 per task: (a) A − B0 ≥ 20 points; (b) ALL+A − ALL
  ≥ 15 points; (c) median tokens of ALL+A ≤ 115% of ALL. Otherwise keep `alwaysLoad` as a documented user-side option
  (or drop it from the docs if (a) fails too).

### Q2. Which skills each profile serves (PR B)
- **Static part (no runs):** `project-scan` calls `graph_write` and `set_context`, and `scan_project` exists only on the
  maintenance profile; so `project-scan` goes on **default and maintenance**, not readonly. A spec checks that every tool
  a served skill names is advertised on that profile.
- **Run part (now, 1.89.0):** the readonly profile has no write tools. Does the full toolset skill waste turns there?
  - **RO-full:** `MCP=mcp-readonly.json`, the skill as is. **RO-lite:** the same, with a readonly variant of the
    user-visible skill (its "Persist" section and the write-tool lines removed).
  - Task T4, N = 5 each (screening), then N = 10 if close.
  - **Metric:** sessions with a failed write attempt (a `ToolSearch` for a write tool, or a denied write call); median turns.
- **Rule:** serve a **readonly variant** of the toolset skill on readonly if RO-full shows failed write attempts in
  **≥ 40%** of sessions *or* a median of **≥ 2 more turns** than RO-lite. Otherwise serve the **same skill on all three**.

### Q3. Installer write mode (after 1.90.0)
- **Test:** two timed dry installs from `bin/agent-install`'s printed output into a throwaway home, one per host:
  `export HOME=$(mktemp -d)`, seed it with a `~/.claude/settings.json` that already has one unrelated hook, follow
  the printed steps, then validate: every file in its place, `settings.json` and `~/.cursor/hooks.json` still parse
  (`ruby -rjson -e 'JSON.parse(File.read(ARGV[0]))' <file>`), the unrelated hook survived, and a fresh `claude -p`
  session shows the hook firing.
- **Also, at the next release after 1.90.0:** does the installed skill's `graph-mem-version` still match the repo without
  you noticing? (One yes/no.)
- **Metric:** minutes per host, mistakes (a misplaced file, invalid JSON, a lost hook), the drift yes/no.
- **Rule:** add a write mode (`--apply`, merge with backup) in a later PR if **either** install takes **> 10 minutes**, *or*
  there's **≥ 1 mistake** across the two, *or* drift happened unnoticed. Otherwise stay print-only (D2). If drift is the only
  problem, a read-only `--check` (compare the installed copies with the repo, write nothing) is the smaller fix.

### Q4. Hook-first guidance in Cursor
- **Arms** (Cursor, `mcp.json` pointed at `/mcp/readonly` with `X-MCP-Client: adoption-eval-cursor` for the runs, so
  nothing can write; revert after):
  **K0** nothing; **K1** the plan's §3.2 rule pasted in Customize → Rules; **K2** the hook only (`~/.cursor/hooks.json`);
  **K3** 1.90.0 instructions only (after 1.90.0).
- **How:** the IDE Agent chat, a new chat per run, workspace `<projects-dir>`, tasks T1 and T3, N = 5 per task.
  Manual checklist per run (tick boxes, no transcript kept):
  1. first tool call was graph_mem? (Y/N)
  2. any graph_mem call before the first edit? (Y/N), the **primary**
  3. how many graph_mem calls?
  4. hook fired? Make the hook script also `touch` a marker file under `~/adoption-eval/`, so this is visible without
     Cursor logs.
  5. reset the clone.
- **Optional automation:** the Cursor CLI (`agent -p --output-format stream-json --approve-mcps --trust --workspace <projects-dir>`,
  [headless docs](https://cursor.com/docs/cli/headless), [output format](https://cursor.com/docs/cli/reference/output-format)).
  The CLI reads `mcp.json`, `AGENTS.md` and `CLAUDE.md`; whether it applies User Rules and `~/.cursor/hooks.json` is
  **unverified**, and the shape of an MCP call in its stream isn't documented (the script matches `graph_mem` in
  `tool_call` events). So the IDE checklist is the reference, and CLI numbers count only if a K0/K2 pair matches the IDE.
- **Rule:** lead the Cursor guidance with the **hook** if K2 − K1 ≥ **30 points**; with the **User Rule** if K1 − K2 ≥ 30; else
  list both, rule first (a paste, no file). If K3 − K0 < 20 points, document that Cursor ignores server instructions
  (which confirms the third-party report in the plan's F2).

---

## 4. What Steve can run now, on 1.89.0

In this order, so each step is useful even if the next is skipped:
1. **Screening, Claude Code, T1, N = 5:** B0, R, S, H, A (25 runs). Gives the first read on Q-L and Q1(a).
2. **Q2 run part:** RO-full vs RO-lite on T4, N = 5 each (10 runs).
3. **Full round** for whatever cleared screening, plus RSH: T1–T3, N = 5 (15 runs per arm).
4. **Cursor K0, K1, K2** on T1 and T3, N = 5 each (30 chats, manual checklist).

After 1.90.0: I, ALL, ALL−x, ALL+A, K3, the Q3 install test, and `script/adoption_eval` over every saved log. On
1.91.0, run them with `script/adoption_eval/run_eval.sh` (section 6).

### Report format (counts only)

```
arm  task  n  adopted  ctx_before_edit  median_first_gm_turn  mean_gm_calls  skill_used  persist_attempts  hook_fired  median_tokens  median_cost
```
Plus the Claude Code version, the model alias, and the baseline-state yes/no list from setup step 3.

---

## 5. `script/adoption_eval` (ships in 1.90.0, read-only)

- `ruby script/adoption_eval/summarize.rb ~/adoption-eval/logs/*.jsonl [--csv]`, stdlib only (`json`, `optparse`).
- Reads JSONL files named `<arm>-<task>-<run>.jsonl`; writes nothing, makes no network call, needs no Rails.
- Understands Claude Code stream-json (`assistant` / `tool_use`, `system` hook events, `permission_denied`, `result`)
  and, best effort, the Cursor CLI stream (`tool_call` started events; graph_mem matched by name).
- Prints the per-arm and per-arm-per-task table above; never prints prompts, tool inputs or results (counts and tool
  names only).
- Specs use synthetic JSONL fixtures (hand-written events, `synth-*` values), no real transcripts.
- The Cursor CLI parser follows the stream of `agent` 2026.11.19: one `<kind>ToolCall` object per `tool_call` event,
  graph_mem's MCP calls named by `args.providerIdentifier` and `args.toolName`, `getMcpToolsToolCall` as the tool lookup,
  `editToolCall` as an edit, `permissionDenied` / `rejected` as a denied call, camelCase `usage`, no `num_turns`.
- `ruby script/adoption_eval/report.rb <run-dir>` writes a run's `report.md` (counts only) and `summary.csv`: the run's
  facts, the table, and the section 3 decision rules for the arms present, each one decided or naming what it needs.
- The table's last seven columns count what sessions did with topic labels (`topic_loads` to `fix_links`); a run of T5
  or T6 gets a "Topics" section with their bars (section 8).

---

## 6. `script/adoption_eval/run_eval.sh`: one command for all of it

```bash
script/adoption_eval/run_eval.sh                       # a menu: suite, N, model
script/adoption_eval/run_eval.sh --suite screen --yes  # or any suite below, without questions
script/adoption_eval/run_eval.sh --resume <run-id>     # after a usage limit or an interruption
script/adoption_eval/run_eval.sh --help
```

| Suite | Arms × tasks × N | Sessions |
|---|---|---|
| `screen` (default) | I0, I, ALL, ALL−R, ALL−S, ALL−H, ALL+A × T1 × 5, 40 turns | 35 |
| `full` | the same × T1–T3 × 5, 40 turns | 105 |
| `q1` | ALL, ALL+A × T1–T3 × 10 | 60 |
| `q2` | RO-full, RO-lite × T4 × 5 | 10 |
| `cursor` | K0, K1, K2 × T1, T3 × 5, headless Cursor CLI | 30 |
| `cursor-ide` | K0, K2 × T1 × 5, manual IDE chats to calibrate the CLI | 10 |
| `q3` | the timed install test, one per host | 2 |
| `topics` | ALL × T5, T6 × 5, 40 turns, on a scratch graph (section 8) | 10 |
| `custom` | `--arms`, `--tasks`, `--n` | |

On 1.91.0 the server always sends the new instructions, so **I** (rule off, the 1.89.0 skill, no hook) is the doc's B0
with them; the single-lever arms R, S, H and A sit on top of I. **I0** drops the user-level skill copy too: the
instructions alone. That reading holds only when nothing graph_mem-related also loads from the working directory or
from `~/.claude/CLAUDE.md` — a `<projects-dir>/.claude/skills/graph-mem-mcp-toolset` copy, a `<projects-dir>/CLAUDE.md`
that mentions graph_mem, or a `~/.claude/CLAUDE.md` that mentions it. The report adds a caveat under the I0 lines when
the baseline table shows any of those. B0 on the old instructions and ALL−I need a 1.89.0 server:
compare with the 1.89.0 logs.

What it does by itself:
- **Configs:** the eval MCP configs (default, `alwaysLoad`, `/mcp/readonly`, `X-MCP-Client: adoption-eval`) from your
  user-scope graph_mem entry, or the repo's `.env`, in a private temp dir deleted at exit; the token never reaches a
  process list or the run folder.
- **Clones:** `goggles_admin2-eval` and `fast-mcp-eval` next to this repo are reused, or cloned from the local source repo
  (no network), and pinned in `~/adoption-eval/clones.lock` (`--refresh-clones` moves the pin); reset before each session.
- **Levers:** each arm's rule, skill copy (1.89.0, current, or the readonly "lite" variant), hook and MCP config, set at
  user level and put back exactly afterwards. Files are written with `install`, so a symlinked config (a dotfiles
  manager) is replaced and its target never touched; the link comes back on restore, and the backup copies (which may
  hold tokens) are deleted once everything is back.
- **One run at a time:** a lock in `~/adoption-eval/.lock`; a run that was killed (`SIGKILL`) must be put back with
  `--restore <run-id>` (user-level files, the graph_mem settings, the clones, the temp dirs; it also stops the killed
  run's session if it's still going) before another starts. The
  run id is printed first thing. A `SIGTERM` or Ctrl-C stops the current session and restores at once.
- **Sessions:** Claude Code as in section 1 (write tools and Bash denied); the Cursor CLI with graph_mem on
  `/mcp/readonly` under its own client id, the five read tools allowed and shell and the write tools denied in
  `~/.cursor/cli-config.json`, K2's hook with a marker file. A usage limit stops the run with a resume hint.
- **Edit guard:** both CLIs start in `<projects-dir>`, and the Cursor CLI can't be confined to the clone, so after every
  session the script compares the other repos' `git status` and the folder's top-level files; on a change it stops and
  reverts nothing (`--guard-skip` for a repo you're working in meanwhile).
- **Report:** `~/adoption-eval/runs/<ISO id>/` holds the logs (private: transcripts and graph output), `run.json` and the
  CSVs; `~/adoption-eval/reports/<ISO id>-report.md` is the counts-only report from `report.rb`, safe to share.
- **Production settings (opt-in):** `--setting KEY=VALUE` (repeatable) changes a graph_mem setting in the app container
  through `SettingsSchema` (never the access group, a cross-checked group, or a field with its own validator), restarts the
  container, and restores and restarts at the end. Each restart closes every open MCP session, yours included.

It pauses only for what a person must do: pasting and removing Cursor's User Rule (K1), `agent login` when the Cursor CLI
isn't logged in, the IDE calibration chats, and the timed install test.

Seen on the first runs (2026-11-19, Cursor CLI 2026.11.19): the CLI runs the user-level `sessionStart` hook from
`~/.cursor/hooks.json` (the K2 marker fired), and in `-p` mode its agent may end on a question it can't ask
(`askQuestionToolCall`, rejected) before any edit; such a session counts as adopted when it made any graph_mem call.

---

## 7. Results and conclusion (2026-11-20)

Two `screen` rounds on graph_mem 1.91.0 (2026-11-19; Claude Code 2.1.328, model alias `fable`, task T1, N = 5 per arm),
run with `script/adoption_eval/run_eval.sh`. Counts only.

| Round | Arms | Complete sessions | graph_mem before the first edit |
|---|---|---|---|
| 1 | I, ALL, ALL−R, ALL−S, ALL−H, ALL+A | 30 of 30 | 30 of 30 |
| 2 | I0, I, ALL, ALL−R, ALL−S (3), then cut off | 22 of 35 | 22 of 22 |

- **Adoption is saturated on T1: 52 of 52 complete sessions used graph_mem before their first edit.** That includes
  **I0, 5 of 5**: the 1.90.0 server instructions alone, with no user-level skill copy, rule or hook.
- Round 2 ran into the plan's 5-hour usage limit: 12 sessions ended at once with no tokens (all of ALL−H and ALL+A, two
  of ALL−S) and one ALL−S session was cut off after it had already called graph_mem. The script didn't recognise the
  limit as Claude Code reports it, so that run's own report counts them as sessions that didn't adopt; ignore its
  ALL−S, ALL−H and ALL+A rows. Fixed in 1.92.0 (`summarize.rb`), so a capped run now stops with a resume hint.
- **The efficiency gap of round 1 didn't repeat.** Round 1: I needed 24 median turns against ALL's 20 (+20%, +17%
  tokens). Round 2: I0 17, I 18, ALL 19. So the draft efficiency rule (section 3, Q-L) stays **unadopted**, and
  `report.rb` keeps printing it as a draft line only.
- A round costs about 280–355k tokens per session (11–12M for the 35 sessions of `screen`), which is what filled the
  usage window.

**Outcome (agreed with Steve, 2026-11-20):**

| Question | Outcome |
|---|---|
| Q-L, the instructions | Keep: they carry adoption by themselves (I0), at no install cost. |
| Q-L, the skill trigger wording | Keep: free at runtime. |
| Q-L, the user rule and the SessionStart hook | Ties at 100%: by the rule above they leave the default install output. `bin/agent-install` still prints them; changing its default is a follow-up, not done here. |
| Q1, per-tool `alwaysLoad` | Not pursued: nothing left for it to add on adoption, and its N = 10 round was never run. |
| Q2, a readonly skill variant | Not run. The static rule stands: `project-scan` stays off readonly (1.91.0). |
| Q3, an installer write mode | Not run: `bin/agent-install` stays print-only (D2). |
| Q4, Cursor | Not run as a suite. Two smoke sessions showed the Cursor CLI runs the user-level `sessionStart` hook and calls graph_mem with nothing added. |
| B0 on the 1.89.0 instructions, ALL−I | Not run: the server no longer serves the old text. |

Limits of this result: one task (T1, which asks for a convention outright), one model, one machine. T2 and T3 were
never run; at this cost per round they weren't worth it for a question that already had its answer. The scripts stay
in `script/adoption_eval/` for a later re-check, for example after a change to the instructions.

---

## 8. The topic tasks, T5 and T6, on a scratch graph

They check that sessions load a project's conventions by topic (T5), and label what they write and link a fix to its
issue (T6). The bars are in `docs/plans/done/knowledge-consolidation-plan.md`, R4-3c. T6 writes, so both run only with
`--server`: a development server of the checkout to test, on loopback, with a database of its own that
`topic_fixture.rb` fills. Port 3031 and the database `graph_mem_adoption_eval` are examples; another name must end in
`_eval` and goes to the runner as `ADOPTION_EVAL_DATABASE` too.

**The server's shell**, in the checkout, with its gemset selected and the embedding service running:

```bash
export RAILS_ENV=development DATABASE_URL=mysql2:///graph_mem_adoption_eval
bin/rails db:prepare                                            # creates the database; `git diff db/` stays empty
bin/rails runner script/adoption_eval/topic_fixture.rb reset    # builds the graph: {"facts":38,"labels":37}
(umask 077; echo "GRAPH_MEM_MCP_TOKEN=$(openssl rand -hex 24)" >~/adoption-eval/server.env)
(set -a; . ~/adoption-eval/server.env; exec bin/rails server -b 127.0.0.1 -p 3031 -P tmp/pids/adoption-eval.pid)
```

Start the server alone, not `bin/dev` or `bin/jobs`: the checkout's job queue also serves its development database.

**The runner's shell**, in the same checkout and gemset, without those two variables:

```bash
export ADOPTION_ENV_FILE=~/adoption-eval/server.env
export ADOPTION_PROJECTS_DIR=<projects folder>                  # needed in a worktree: the default is its parent folder
script/adoption_eval/run_eval.sh --suite topics --server http://127.0.0.1:3031 --dry-run
script/adoption_eval/run_eval.sh --suite topics --server http://127.0.0.1:3031
less ~/adoption-eval/reports/<run-id>-report.md                 # "Topics": each bar met, missed or not decided
```

- **Before anything changes** the runner refuses an address that isn't loopback, the port of your own graph_mem entry,
  `--setting`, the Cursor arms and the repository's `.env`. Then it reads the Conventions entity through the server and
  compares its id, name and creation time with the fixture's manifest (`~/adoption-eval/topic-fixture.json`).
- **Before each session** it rebuilds the graph and resets `synthapp-eval`, a small repository it makes in the projects
  folder. A folder of that name that it didn't make is refused. After each T6 session it keeps the fixture's counts in
  the run's `topics/` folder; a T6 session without them runs again on `--resume`.
- **The server sees a reset at once.** Only the labels' vectors live in its own memory, and without them no near form
  folds, so the runner looks every label up once at the start of a run. After a server restart, use `--resume`.
- **Only T6 may write**, with `graph_write` and `graph_edit`; `graph_delete` stays denied, and so do all three in every
  other task. Claude Code's own memory is off in these sessions.

**Clean up:** stop the server with Ctrl-C, then:

```bash
rm -rf <projects folder>/synthapp-eval ~/adoption-eval/server.env ~/adoption-eval/topic-fixture.json
bin/rails runner 'ActiveRecord::Base.connection.execute("DROP DATABASE graph_mem_adoption_eval")'
```
