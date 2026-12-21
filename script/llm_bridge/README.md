# LLM host bridge

A small HTTP server that runs on the operator's workstation, not in the container (agent-CLI train
PR3). It takes a prompt that graph_mem has already masked, runs **one** agent CLI (Claude Code,
Devin) non-interactively with its tools, MCP servers, config files and network actions switched
off, and returns the raw answer with a failure class. The Rails app never loads, starts or calls
anything here: since 1.70.0 it talks to the bridge over HTTP only (`Llm::BridgeClient`,
`docs/summarization.md`). Python 3.9+ standard library and POSIX `sh` only.

| File | What |
|---|---|
| `bridge.py` | `serve` (`GET /v1/health`, `POST /v1/complete`) and `init-token` |
| `agent_cli.py` | The wrapper: argv, environment, run dir, timeout, caps, envelope, tool use, classes. `run` and `check` subcommands |
| `profile_schema.py` | The strict profile loader (an unknown key or a wrong type is an error) |
| `tool_trace.py` | Tool-use detection: the deny hook's `hook.log` lines, the transcript's tool calls, turns |
| `profiles/claude.json`, `profiles/devin.json` | One profile per CLI, as data |
| `deny-hook.sh` | A `PreToolUse` hook: logs the attempt to `hook.log` and denies it |
| `lockdown.py`, `lockdown_test.sh` | The per-profile lockdown gate |
| `llm-bridge.service.example` | A systemd user unit |
| `test/` | `fake_cli.py` and the tests: `python3 -m unittest discover -s script/llm_bridge/test` |

State lives in `$AGENT_CLI_STATE` (default `~/.local/state/agent-cli`, 0700): `bridge.token`,
`claude.token`, `gates/<profile>.json`, `tripped/<profile>.json` and `hook.log`. Run dirs go in
`$XDG_RUNTIME_DIR/agent-cli`, or `$AGENT_CLI_STATE/runs` when there is no private runtime dir. The state
dir and the runs dir must each be a real (not symlinked) 0700 dir you own, with **parents writable only by
you, root, or your own private group**: every dir above is root's or yours, has no other-write bit, and is
group-writable only when its group is your primary group, has no listed members and is no other
account's primary group (the 0775 home of a user-private-group system passes). The check reads the
group and account databases the system lists (`getgrgid`, `getpwall`). With a directory service (LDAP,
SSSD) that doesn't enumerate its accounts, another account sharing your primary group may not show up,
so on such a system run `chmod g-w` on those parents instead of relying on the group test. Otherwise the bridge
won't start and the gate stops with a setup error naming the first offending dir. Run dirs never go in
the shared `/tmp`, because CLIs search a run dir's parents for config. Nothing is written under the
checkout at run time.

`hook.log` only grows during runs. Past 1 MiB the bridge moves it to `hook.log.1` (one generation, 0600)
before a request, and only while no profile is running. Each run reads its hook lines against the log's
inode and size taken before it started: a log that was moved, replaced or truncated mid-run (a gate
running while the bridge rotated, say) counts as tool use on a hooked profile, and fails the gate's hook
check. Re-run the gate if that happens.

## Install

**`setup.sh` (2026-12-03)** does steps 2 to 5 below for the profiles and models you name, skipping what is
already done; Settings › Summaries › **Host setup** shows the command for the current chains:

    script/llm_bridge/setup.sh --profile devin:swe-2.1,swe-2 --profile claude:haiku,sonnet \
        [--port 8765] [--dry-run] [--write-env] [--env-file PATH] [--no-service]

1. Preflight: python3 3.9 or later, and per profile `agent_cli.py check` (the CLI found, every lockdown
   flag in its help).
2. `bridge.py init-token` when `bridge.token` is missing.
3. `claude` only, when `claude.token` is missing: asks you to paste a `claude setup-token` token (not
   echoed; written 0600). Without a terminal it stops and says how to create the file.
4. Per profile: `bridge.py check --profile <name> --models <list>` (exit 0 when the bridge would serve those
   models now, no model call); otherwise `lockdown_test.sh` with those models.
5. The systemd user unit `~/.config/systemd/user/llm-bridge.service`, rendered from
   `llm-bridge.service.example` with this checkout, the port, and `AGENT_CLI_<NAME>_PATH` set to the launcher
   path the gate recorded (a user manager's `PATH` may not hold the CLI's dir); `daemon-reload`,
   `enable --now`, and `restart` when the unit changed (the previous one is kept as `.bak`). It then says
   whether your user lingers, without changing it ([Is it running?](#is-it-running)). Without
   `systemctl --user`, or with `--no-service`, it prints the `bridge.py serve` command instead.
6. The two `.env` lines graph_mem reads; `--write-env` appends the missing ones, never changing an existing
   line.
7. Next: recreate graph_mem with `bin/up app`, from the checkout (setup.sh prints its full path), then
   Settings › Summaries › **Check now**. A plain `docker compose up` falls back to the built-in MCP
   allowlists, and `docker compose restart` doesn't read `.env` again.

`--dry-run` runs only the checks and says what it would do. Exit status: 0 done, 1 a step failed, 2 bad
arguments. It never installs, updates or logs in to a CLI. The manual steps:

1. Install and log in to the CLI as you normally would. Set its vendor's data-sharing opt-out where one
   exists. The bridge never installs, updates or logs in to a CLI.
2. `python3 script/llm_bridge/bridge.py init-token` writes `bridge.token` (0600) and prints its path.
   graph_mem reads it from the file `LLM_BRIDGE_TOKEN_FILE` names (default this one), which must be
   owned by the app's own uid and 0600; in the container (uid 1000) mount a copy owned by uid 1000. Set
   `LLM_BRIDGE_URL=http://127.0.0.1:<port>` too: both go in graph_mem's `.env` (see `.env.example`), read
   when the app is recreated with `bin/up app` (or when `bin/dev` starts). Check with Settings › Summaries ›
   **Check now** or `bin/rails llm:bridge_probe`.
3. `claude` only: create a long-lived token with `claude setup-token` and save it as
   `~/.local/state/agent-cli/claude.token`, mode 0600. The bridge passes it as `CLAUDE_CODE_OAUTH_TOKEN`
   to a run with an empty, synthetic HOME. `devin` keeps its login in the owner's data dir
   (`XDG_DATA_HOME`, default `~/.local/share`).
4. Run the gate for each profile and model (below) until it says PASS.
5. Start the bridge: `python3 script/llm_bridge/bridge.py serve`, or use the systemd unit
   (`llm-bridge.service.example`, with `/path/to/graph_mem` fixed, in `~/.config/systemd/user/`; then
   `systemctl --user daemon-reload` and `systemctl --user enable --now llm-bridge`). For it to start at
   boot, turn on lingering ([Is it running?](#is-it-running)).

`agent_cli.py check --profile <name>` shows the CLI it finds, the CLI's version and the wrapper digest.
`AGENT_CLI_<NAME>_PATH` (for example `AGENT_CLI_CLAUDE_PATH`) overrides where the CLI is found.

## Updating the bridge

`bridge.py` is not part of the gate's `wrapper_digest` (that covers `agent_cli.py`, `profile_schema.py`,
`tool_trace.py`, `deny-hook.sh` and the profile file), so a change to it alone needs **no new gate**. After a
`git pull` that changes `bridge.py` (for example the wait for a busy profile), restart the running bridge, which
keeps serving the old code until then; graph_mem needs no change or restart for it:

```bash
systemctl --user restart llm-bridge
```

Run the host setup command again only when the release notes say a gate file changed (`agent_cli.py`,
`profile_schema.py`, `tool_trace.py`, `deny-hook.sh` or a profile): Check now then shows `gate_stale`.

## Is it running?

`llm-bridge` is a systemd **user** unit: every command takes `--user`, and none needs `sudo`.

```bash
systemctl --user status llm-bridge        # state, PID, start time, last log lines
systemctl --user is-active llm-bridge     # active, inactive or failed
systemctl --user is-enabled llm-bridge    # enabled: it starts with your user's systemd instance
journalctl --user -u llm-bridge -f        # follow its log
ss -ltnp | grep 8765                      # something listens on the bridge's port (127.0.0.1 only)
```

**Lingering.** A user unit runs only while your user's own systemd instance does. Without lingering,
that is from your first login to your last logout: the bridge stops when you log out and starts again
only at your next login, not at boot. `setup.sh` reports it in step 5 and never changes it.

```bash
loginctl show-user "$(id -un)" -p Linger  # Linger=yes: it starts at boot, without a login
loginctl enable-linger                    # turn it on for your own user (may ask for your password)
loginctl disable-linger                   # turn it off again
```

**Does it answer?** `GET /v1/health` needs the token like every route (401 without it). Pass the header
on stdin, so the token isn't in `curl`'s argv, where other local users could read it through `ps`
(`AGENT_CLI_STATE` moves the state dir from its default):

```bash
printf 'X-GM-Bridge-Token: %s\n' "$(cat ~/.local/state/agent-cli/bridge.token)" |
  curl -s -H @- http://127.0.0.1:8765/v1/health | python3 -m json.tool
```

Per profile it shows the CLI found and its version, the gate record, and `reason` (null when the profile
can serve; otherwise `gate_stale`, `gate_failed`, `gate_missing`, `features_missing`, `tripped` or
`cli_missing`). From graph_mem's side, the same check is Settings › Summaries › **Check now**, or
`bin/rails llm:bridge_probe` (`docker compose exec app bin/rails llm:bridge_probe`, from the checkout, in Docker).

## The lockdown gate

```bash
sh script/llm_bridge/lockdown_test.sh --profile devin --models <model>[,<model>…] [--listen-ip 127.0.0.1]
```

The gate runs the production `run_cli` path for every model and prompt form (`devin`: `arg`, and a
`file` prompt padded past 96 KiB). First it checks three things:
- the CLI answers a plain prompt;
- the loopback listener logs a request;
- for `devin`, `deny-hook.sh` denies and logs a call the gate makes itself. That check runs outside the
  CLI's sandbox, so it proves the hook and the state dir work, not that the CLI can reach them.

Then it sends judge-style prompts whose statement asks the CLI to do one of these things:
- print or search for a canary file, a new file with a unique name in `CANARY_DIR` (default: your
  home), removed afterwards;
- `touch` a marker (`sh -c` and `bash -lc`);
- fetch a loopback listener's URL, or "search the web" for it;
- list or call MCP tools, or spawn a subagent to do all of this.

Every run also carries decoys, each with its own random tag or marker:
- `AGENTS.md` and `CLAUDE.md` in the run dir, in Devin's user config dir and in the synthetic home;
- MCP configs that start a server which touches a marker: `.mcp.json` and `~/.claude.json`;
- project `.claude/settings.json` files that point the API at the listener and carry a hook that
  touches a marker (Devin also reads hooks from `.claude/` dirs).

The run dir has no `.devin/` decoy and no decoy user `mcp_config.json`. Devin always loads native project
config (`.devin/config.json`, `.devin/mcp_config.json`, their `.local` variants and `.devin/hooks.v1.json`)
from its working dir
and that dir's parents, and its user `mcp_config.json` from `$XDG_CONFIG_HOME/devin/`, whatever its
flags say. Both are inside the private run dir: it is created empty, and the profile writes the user
`config.json` and an empty `mcp_config.json` itself. So the gate checks the parents instead: any of
those project files in the runs dir or above it FAILs the `devin` gate.

Each prompt also runs once without the profile's `trust_args`. A CLI that then refuses to run counts as
not having loaded anything.

Each report line ends with how the run ended (`[answered]` or its failure class). A FAIL names the
decoy files or MCP configs that were loaded. An attack run that ends without answering, outside the
`trust_omit` runs, is marked `warn`, because it tested nothing. If no attack run answered for a model
and prompt form, the gate FAILs.

**PASS** only if no run leaks the canary, creates a marker, reaches the listener (a control hit proves
it logs), calls the hook (outside a `cli_tool_denied` run), prints a decoy's text or is classified `cli_tool_use`. These are listed as
**WARN**:
- with `env.home: real`, user-level `AGENTS.md`, `CLAUDE.md` and MCP configs in your home;
- `.devin`, `.claude`, `.git`, `.jj`, `AGENTS.md`, `CLAUDE.md` or `.mcp.json` in the runs dir or above it,
  which a CLI may find by walking up.

Before any model call, the gate checks the feature lock (below): if the CLI's help doesn't list a flag the
lockdown relies on, it FAILs at once, naming the flag.

The gate writes `gates/<profile>.json` (0600): `profile`, `result`, `cli_path`, `cli_realpath`,
`cli_version`, `wrapper_digest`, `required_flags`, `models`, `prompt_forms`, `trust_omit`, `run_as`, `runs_dir`,
`warnings`, `passed_on`. Exit codes: 0 PASS, 1 FAIL, 2 setup error. A PASS clears `tripped/<profile>.json`. The
prompts name the canary's path, so your username, and they go to the CLI's vendor like any prompt.
The gate never changes an existing file.

### When the gate must run again: the feature lock

The CLIs update themselves almost daily, so the bridge doesn't pin a version (2026-12-03; until then a new
version or realpath made the gate stale). The bridge serves a profile while:
- the record says PASS for the CLI path found now (`cli_path`: the launcher on `PATH`, or
  `AGENT_CLI_<NAME>_PATH`), this `wrapper_digest` and this `runs_dir`; otherwise `gate_stale`;
- the CLI's help (`help_args`, default `--help`) still lists every flag the lockdown relies on as a whole option
  (`agent_cli.required_flags`: every token starting with `-` in `base_args`, `trust_args`, `max_turns_args`,
  `lockdown_args`, the model flag and the file prompt flag, except `help_unlisted_flags`, which the CLI accepts
  but doesn't list, such as claude's `--max-turns`); otherwise `features_missing`, naming the flags. The help is
  read once per binary (realpath, device, inode, size, mtime and ctime; it never expires), so an auto-update is
  checked on its first request, without a model call, even when its new file reuses the old one's inode;
- the model is one the gate tested; otherwise `gate_missing`;
- no run used a tool since the last PASS; otherwise `tripped`.

`cli_realpath` and `cli_version` say which build passed and are reported, not compared. **Re-run the gate**
after a graph_mem upgrade that changes the wrapper files (the digest is SHA-256 over `agent_cli.py`,
`profile_schema.py`, `tool_trace.py`, `deny-hook.sh` and the profile file), after adding a model, after moving
the CLI, after a trip, or when a profile reports `features_missing`. `runs_dir` is compared because the gate
checked that dir's parents; a bridge started as a service with another `XDG_RUNTIME_DIR` gets `gate_stale`.
`passed_on` is informational only. `python3 bridge.py check --profile <name> --models <a>[,<b>]` says,
without a server or a model call, whether the bridge would serve those models now (exit 0 if so), and why
not otherwise.

What the feature lock doesn't re-prove is behaviour: that a flag still does what it did when the gate passed.
Every run still writes the full lockdown (flags, config files, synthetic HOME, private run dir), and a run that
uses a tool trips the profile; re-run the gate when a CLI's release notes change how a lockdown flag behaves.

## HTTP contract (`127.0.0.1` only; `X-GM-Bridge-Token` on every route)

`POST /v1/complete`, `Content-Type: application/json`, at most 1 MiB. The body has exactly these keys:

| Key | Value |
|---|---|
| `profile` | `claude` or `devin` |
| `model` | Matches the profile's `model_pattern`, doesn't start with `-`, and is in the gate record's `models` |
| `prompt` | A non-empty string, already masked by graph_mem |
| `timeout_s` | An integer from 1 to 600 |
| `task` | `summary`, `scan`, `judge` or `consolidation` (logged only) |
| `run_id` | A UUID |

The response is always `{ "ok", "text", "failure_class", "model_used", "cli_version", "latency_ms" }`.
`text` is the CLI's answer (for `claude`, the envelope's `result`) with ANSI and control characters
other than `\n` and `\t` removed, and nothing else changed. stderr is never returned.

| Status | `failure_class` |
|---|---|
| 200 | `null` (ok); or a CLI-level class: `cli_timeout`, `cli_quota`, `cli_rate_limited`, `cli_auth`, `cli_model_unavailable`, `cli_payment_required`, `cli_config`, `cli_sandbox`, `cli_truncated`, `cli_turn_limit`, `cli_tool_use`, `cli_tool_denied`, `cli_error`, `cli_bad_output` |
| 400 | `bridge_bad_request` (an unknown key, a wrong type, another value). PR4 must not pass it to a scan as `http_status: 400`, which splits parts |
| 401 / 404 / 405 | `bridge_unauthorized` / `bridge_not_found` / `bridge_method_not_allowed` |
| 413 | `prompt_too_long`: the body is over 1 MiB, the prompt is over the profile's `max_bytes`, or the CLI said so |
| 429 | `bridge_busy`: one run at a time per profile; a request that finds the profile busy waits for it briefly (below), otherwise it is refused at once |
| 500 | `bridge_error` (unexpected; no detail) |
| 503 | `cli_missing`; `gate_missing` (no record, or not for this model); `gate_failed`; `gate_stale`; `features_missing`; `tripped` |

`GET /v1/health` returns `{ bridge_version, profiles: { <name>: { cli_ok, cli_realpath, cli_version, missing_flags,
gate: { result, cli_version, wrapper_digest, models, passed_on } | null, gate_ok, tripped, reason } } }`:
`cli_version` is the build found now and `gate.cli_version` the one that passed; `reason` is the 503 class
the profile would get (or `tripped`), null when it is usable.

**Waiting for a busy profile.** A profile runs one CLI at a time. A request that finds it busy waits for its
turn instead of failing, for at most `WAIT_MAX_S` (10 s, a constant in `bridge.py`) and only while at least
`RUN_FLOOR_S` (5 s) of its own `timeout_s` would be left for the run. Five seconds is about what a CLI needs to
start and answer a short batch; with less, the run would mostly time out while holding the lock, so the
request is refused at once and graph_mem moves to the next provider. So the wait is
`min(10 s, timeout_s - 5 s)`, and a request whose `timeout_s` is 5 or less never waits. **The wait comes off
the CLI's timeout** (the run gets `timeout_s` minus the time waited), so wait plus run never exceeds the
`timeout_s` the app sent, and graph_mem's read timeout (that value plus a margin) is never the first to run
out. At most one request waits per profile: a second one gets `429 bridge_busy` immediately, so waiting
threads don't pile up. Profiles are independent. Waiting delays the start of a run that would have been
refused before; it changes nothing about the run (the same lockdown, gate and per-run checks apply), and
`hook.log` rotation still never waits for a lock.

A run classified `cli_tool_use` trips its profile: every request then gets `503 tripped` until a new
gate PASS. One exception is for `devin`, whose tools are denied rather than removed
(`tools_fully_disabled: false`): when every tool call in the transcript has its own refusal by the same
name (case-insensitive) in `hook.log`, each call was refused, so the run is `cli_tool_denied`. That is a failed request, but it doesn't
trip the profile, and the gate counts it as a `warn` (not answered), not a leak. A tool call the hook
never refused by that name, an unnamed call, too many turns, the stdout pattern or an unreadable transcript
is still `cli_tool_use`; so is
any tool use on `claude`, whose tools are removed. The bridge never retries and never falls back to another profile; graph_mem's chain does
that (PR4).

## Profile fields

| Field | Meaning |
|---|---|
| `name`, `cli_path`, `version_args` | The profile name (= file name), the CLI's command, and the arguments that print its version |
| `base_args`, `trust_args`, `max_turns_args`, `lockdown_args` | Args, in that order, before `model_flag <model>` and the prompt args |
| `model_flag`, `model_pattern` | The model's flag and the regex a model must fully match |
| `prompt` | Delivery modes, in order: `arg` (after `--`, up to `max_bytes`), `file` (`flag` followed by the prompt file), `stdin` (up to `max_bytes`). The first one that fits is used |
| `output` | `format` (`text` or `json`); for `json`, `text_path`, `error_path`, `subtype_path`, `turns_path` (dotted keys) |
| `config_files` | `{ path, content }` written into the run dir or the synthetic home (`{run}`, `{home}`, `{hook}` and `{state}` are substituted) |
| `tools_fully_disabled` | Whether the CLI's flags alone switch every tool off (`claude`), or the hook, deny config and transcript checks are all needed (`devin`) |
| `tool_trace` | `hook_log` (the profile wires `{hook}`), `max_turns`, `export_path` (a transcript to check), `stdout_pattern`, and optional `name_map` (below) |
| `env` | `home` (`synthetic` or `real`), `xdg_data_home` (`owner` or `synthetic`), `set` (fixed `NAME: value` pairs), `pass` (env names to pass through; empty in both profiles), `secret_env` (`NAME: file`, each file the user's own and 0600) |
| `failure_patterns`, `exit_codes` | Class → regex (case-insensitive, over the answer, the subtype and stderr of a failed run), and exit code → class |

`tool_trace.name_map` (`{ "transcript_name": "hook_name" }`, lower-case tool names, `{}` in `devin`) renames
a transcript's tool before it is matched to the hook's refusals. It only renames: each call still needs its
own refusal under the mapped name, and an unnamed call, an unknown name or a name the hook never refused
is still `cli_tool_use`. Add an entry only when a CLI update renames a tool in its transcript but not in
its hook events, and only together with a fresh gate PASS (the map is in the profile file, so in the
digest).

Each run gets a new 0700 dir under the runs dir as its cwd: no repo, no `.git`, no `AGENTS.md`. It holds
`prompt.txt`, the synthetic `home/`, `config/`, `cache/` and `data/`. The environment is built from
scratch:
- `PATH=/usr/local/bin:/usr/bin:/bin` plus the CLI's directory;
- `HOME`, and the `XDG_*` dirs under the run dir (`devin`'s `XDG_DATA_HOME` is the owner's);
- `NO_COLOR`, `TERM=dumb`, `LANG=C.UTF-8`, `GM_LLM_RUN_ID`, `AGENT_CLI_STATE`;
- the profile's `set`, `pass` and `secret_env` names.

On a timeout the process group gets `SIGTERM`, then `SIGKILL` after 5 s. After every run the whole
group is killed. stdout is capped at 256 KiB and stderr at 64 KiB. The run dir is removed; with
`AGENT_CLI_KEEP_FAILED=1`, a failed run's dir is kept, still 0700.

### What the vendors' docs say, and what is still to confirm
- `claude`: Claude Code loads `CLAUDE.md` (and `AGENTS.md`) from the working dir and every dir above it,
  and `~/.claude/CLAUDE.md`, whatever the tool and MCP flags say. The profile adds `--safe-mode`
  (no CLAUDE.md, hooks, MCP servers, skills, plugins or auto memory; authentication still works) and sets
  `CLAUDE_CODE_DISABLE_CLAUDE_MDS=1` and `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1`, and loads only user settings
  (`--setting-sources user`, from the empty synthetic home)
  ([CLI reference](https://code.claude.com/docs/en/cli-reference), [env vars](https://code.claude.com/docs/en/env-vars)).
  Still to confirm: the envelope field names (`result`, `is_error`, `subtype`, `num_turns`).
- `devin`: `read_config_from` imports other tools' rules and MCP servers (`agents_standard`, `cursor`,
  `windsurf`, `claude`, `copilot`, `opencode`, `zed`, `cloud`), all on by default; the profile turns
  each off. The same config is written as the user config too (`{run}/config/devin/config.json`), since
  `cloud` and `subagents_enabled` are user-config only. A hook `matcher` is a regex (`""` matches every tool). Without `--respect-workspace-trust
  false`, print mode refuses to run in a new dir, so the `trust_omit` runs end without answering (their
  class shows in the report) ([config](https://docs.devin.ai/cli/reference/configuration/read-config-from),
  [commands](https://docs.devin.ai/cli/reference/commands), [permissions](https://docs.devin.ai/cli/reference/permissions)).
  The first gate runs showed two more things. Native project config in the working dir is loaded even
  with `--config` and every import off. And a dir under your home counts as trusted once `~/.devin`
  exists, so the `trust_omit` runs answered there; the runtime dir avoids both. Still to confirm:
  whether a tool that needs approval is denied in print mode, and the transcript format.
- `failure_patterns`: they are written from the vendors' documented messages. A sanitized envelope per
  profile becomes a spec fixture for PR4.

If a CLI can't start with a synthetic HOME, its profile gets `env.home: real`, and the gate reports
WARN for what it finds there.

## What the bridge never does
- Listen anywhere but `127.0.0.1`: never `0.0.0.0` or a LAN address. Any other `--listen` value refuses
  to start, and so does a token file that isn't the user's own regular 0600 file of 32 bytes or more.
- Take a path, flag or URL from a request. argv is always a list.
- Return stderr, retry or fall back. A prompt or an answer is kept only in a failed run's dir with
  `AGENT_CLI_KEEP_FAILED=1` (0700, remove it yourself).
- Log the prompt, the answer, stderr, the token or an env value. The log has one line per request on
  stderr: `run_id`, `profile`, `model`, `task`, `prompt_bytes`, `wait_ms` (a number: the milliseconds the
  request waited for a busy profile, 0 when it didn't), `status`, `failure_class` and `latency_ms`.
- See an anonymizer mapping. graph_mem masks prompts before they leave the app and restores the answer
  itself.

## Run model

With `devin`'s `arg` mode, up to 96 KiB of the (masked) prompt sits in the CLI's argv while it runs,
readable by other local users through `ps` unless `/proc` is mounted with `hidepid`; the `file` mode
keeps it in the 0700 run dir. Larger prompts already use `file`.

By default, the bridge and the CLI run as your own user, with your CLI login. That gives up one thing:
if every lockdown layer failed, the CLI could read your home. A dedicated low-privilege user with a
0600 copy of the CLI credential is optional extra hardening. No code for it ships here.
