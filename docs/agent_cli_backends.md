# Agent-CLI backends (opt-in cloud models through your workstation's CLI)

graph_mem normally sends every summary, scan part, fact-supersede judgement and knowledge consolidation
batch (topic labels, since R4-1a) to a local Ollama (or an OpenAI-compatible server). Since 1.71.0 an operator can also route a task to an **agent CLI** (Claude Code
as `claude`, Devin as `devin`) running on their own workstation, behind a small loopback HTTP bridge, with
the data anonymized first and only for projects that allow it. Nothing changes until you configure it: every
chain is `ollama` by default.

How it works in one line: the app masks the prompt (`Llm::CloudCall`), POSTs it to the bridge on
`127.0.0.1`, the bridge runs the CLI with its tools, MCP servers and config files switched off, and the app
restores the answer. Details: [`docs/summarization.md`](summarization.md) ("LLM providers", "Anonymization
and cloud access") and [`script/llm_bridge/README.md`](../script/llm_bridge/README.md).

## 1. What must already exist

**A supported CLI is already installed and logged in on the workstation, under the user that runs the
bridge.** graph_mem never installs a CLI, never logs in, and never stores the CLI's credential. If the CLI
can't answer `claude -p "hi"` (or `devin -p "hi"`) for that user in an empty folder, nothing below will work.

## 2. Setup per profile (`claude`, `devin`)

**The quick way (2026-12-03):** pick the chains and models in **Settings › Summaries** first, then open
**Host setup** in that tab's side column. It shows one command for the current settings, for example
`cd /path/to/graph_mem && script/llm_bridge/setup.sh --profile devin:swe-2.1,swe-2 --profile claude:haiku,sonnet`.
Paste it on the host, as the user who runs the CLIs. It does steps 4 to 6 below and the app side's two
`.env` lines (section 3), skipping whatever is already done:

- checks each CLI (found, and its help lists every lockdown flag);
- creates `bridge.token` when missing, and for `claude` asks you to paste a `claude setup-token` token
  (not echoed) when `claude.token` is missing;
- runs the lockdown gate only for a profile the bridge wouldn't serve now (minutes, with model calls);
- writes, enables and starts the `llm-bridge` systemd user unit, pinning each CLI's path
  (`AGENT_CLI_<NAME>_PATH`), or prints the serve command without `systemctl --user` or with `--no-service`;
  then says whether your user lingers (below), without changing it;
- prints `LLM_BRIDGE_URL` and `LLM_BRIDGE_TOKEN_FILE` (`--write-env` appends the missing ones to the
  checkout's `.env`, never changing an existing line).

`--dry-run` runs only the checks and says what it would do. Run it again after changing a chain or a
model, or when **Check now** says a profile isn't usable. It still needs steps 1 to 3 (an installed,
logged-in CLI). The manual steps:

1. **Install** the CLI as its vendor documents, as the user who will run the bridge (`<user>`). Turn on the
   vendor's data-sharing opt-out where one exists.
2. **Headless login:**
   - `claude`: create a long-lived token with `claude setup-token` and save it as
     `~/.local/state/agent-cli/claude.token`, mode 0600. The bridge passes it to each run, in an empty,
     synthetic home.
   - `devin`: log in once as usual; the bridge uses the login in your data dir (`~/.local/share`).
3. **Verify** in an empty dir: `cd "$(mktemp -d)" && claude -p "Reply with ok"` (or `devin -p …`).
4. **The bridge:** `python3 /path/to/graph_mem/script/llm_bridge/bridge.py init-token` (writes
   `~/.local/state/agent-cli/bridge.token`, 0600), then `python3 /path/to/graph_mem/script/llm_bridge/bridge.py serve`,
   or as a systemd **user** unit from `script/llm_bridge/llm-bridge.service.example` (edit `/path/to/graph_mem`;
   `systemctl --user enable --now llm-bridge`).

   **Lingering:** a user unit runs only while your user's own systemd instance does. Without lingering that is
   from your first login to your last logout, so the bridge stops when you log out and doesn't start at boot,
   and graph_mem's bridge entries fall back (to Ollama when the chain lists it) until you log in again.
   Check with `loginctl show-user "$(id -un)" -p Linger`; turn it on with `loginctl enable-linger`.
   `systemctl --user status llm-bridge` shows whether it runs; the bridge README's
   [Is it running?](../script/llm_bridge/README.md#is-it-running) has the other checks, including the health route.
5. **`AGENT_CLI_<NAME>_PATH`** (`AGENT_CLI_CLAUDE_PATH`, `AGENT_CLI_DEVIN_PATH`) only when the CLI isn't on
   the bridge's `PATH`. (The old `DEVIN_CLI_PATH` is replaced by `AGENT_CLI_DEVIN_PATH`.)
6. **The lockdown gate, per profile:** `sh /path/to/graph_mem/script/llm_bridge/lockdown_test.sh --profile claude --models <model>[,<model>…]`
   (and again for `devin`). The bridge serves a profile only while its gate says PASS for the CLI install
   (its path) and the bridge files it finds now, the CLI's help still lists every flag the lockdown relies on
   (the feature lock), and only for the models the gate tested. A CLI that updates itself needs **no new gate**
   while its help still lists those flags; when a release drops one, that profile answers "features missing"
   and its calls fall back. **Re-run it** after upgrading graph_mem (when the bridge files change), after
   adding a model, after a trip, or on "features missing"; until then that profile answers "gate stale" (or
   "gate missing" for an untested model) and its calls fall back.

## 3. The app side

- `LLM_BRIDGE_URL=http://127.0.0.1:<port>` (default port 8765). Only the literal `127.0.0.1` is accepted.
  The shipped `docker-compose.yml` uses host networking, so the container reaches the host's loopback, and
  passes both variables from the checkout's `.env` to the app (2026-12-03). After changing them, recreate
  the app with `bin/up app`: a plain `docker compose up -d app` falls back to the built-in MCP allowlists,
  which refuse LAN clients by host name ([MCP access control](mcp_access_control.md#starting-with-binup)).
- `LLM_BRIDGE_TOKEN_FILE`: the bridge's token, in a file owned by the app's own user, mode 0600. In the
  container (uid 1000), mount a read-only **copy owned by uid 1000** (or the bridge's own file when `<user>`
  is uid 1000). There is no token environment variable.
- A profile runs one CLI at a time. A call that finds it busy (a background judge call holding it, say) waits
  up to 10 s for its turn, as long as at least 5 s of its own timeout would be left for the run: the wait comes
  off the CLI's timeout, so the call never takes longer than before. Otherwise, or when another call already
  waits, the bridge answers `bridge_busy` at once and the chain moves on (Ollama). The bridge's log line has
  `wait_ms`. After updating graph_mem on the host, restart the bridge to pick the change up
  (`systemctl --user restart llm-bridge`); the lockdown gate stays valid, since `bridge.py` is not part of it,
  so there is no need to run the host setup command again.
- Check it: **System › Settings › Summaries › Host bridge › Check now**, or `bin/rails llm:bridge_probe`. It
  shows whether the bridge answers, each profile's CLI version and the version its gate passed with, why a
  profile isn't usable (no gate, a failed or stale gate, missing lockdown flags, tripped), and each chain's
  configured models, flagging any the gate didn't test. It never shows a path or the token.

## 4. Enabling one task for one project

1. **Projects page → Cloud:** turn the project's switch on. The line under the switch says what may go to
   the cloud: summaries, judge calls and topic labels, and scans only from the recorded folder (the realpath of its last
   completed scan when you turned it on). A project with no completed scan yet keeps its scans local (Ollama);
   after one, **Allow scans from <folder>** records that folder, and does the same after a scan of another
   folder. Projects with the switch off never leave the machine: their calls use Ollama when the chain lists
   it, and go without an LLM otherwise.
2. **Settings › Summaries:**
   - each profile's **model** (one its gate tested) and up to three **backup models** (tried when a model is
     unavailable, over quota, rate limited, needs payment, or untested);
   - the task's **chain**, for example scan = `claude,ollama` (Ollama stays the last fallback) or
     `claude,devin,ollama`;
   - **a budget** for that task: cloud calls per day and estimated tokens per day. `0` means no limit, so set
     one. Over it, the task goes to the next chain entry (Ollama if listed) until the next calendar day. A call
     counts only when a model answered (a stopped bridge or a gate refusal costs nothing). The counters need a
     cache shared by the web and worker processes: production's `solid_cache_store` is; development's
     `memory_store` counts per process.
3. Summaries run inside requests (the `summarize` tool and `POST /api/v1/summaries`), so they use the bridge
   only if you also set **Requests that may use the host bridge** to `summary`. Then each request tries each
   profile of its chain once, in order, primary model only, each attempt waiting at most the configured
   seconds (20 by default, 5 to 60), then Ollama if listed: with `devin,claude,ollama`, devin, then claude,
   then Ollama. Backup models are used by background jobs (scans, judge, consolidation) only.
   `detect_contradictions` never waits on the bridge.
4. Watch **LLM usage** on the same page: calls, errors, fallbacks, refusals and estimated tokens per task and
   provider, today and the previous day, and each budget's remainder.

Only one cloud-using job (a scan, a fact-supersede run or a knowledge consolidation pass whose chain is
cloud) runs at a time; the others wait their turn. A chain change applies to jobs enqueued after it.

The fourth task, **consolidation** (Dream State R4-1a, off until `knowledge_consolidation_enabled`), labels a
project only when its prompts can reach a cloud entry: the project's Cloud switch is on and
`llm_chain_consolidation` names a cloud provider (unless `knowledge_consolidation_local_llm` is on). While that setting
is off, a pass also never falls back to Ollama, in this chain or in the judge's (since 1.102.0). One batch
can take minutes on a cloud model, so its calls wait up to `knowledge_consolidation_timeout` seconds (420 by
default). The bridge's task list includes `consolidation` from the same release: restart the bridge service
after upgrading.

## 5. What leaves the machine, and what is logged

- **Sent to the CLI's vendor:** the masked prompt. Names of projects and their members, people, paths,
  hosts, URLs, e-mails and IPs become tokens like `⟦PRJ_3f9a⟧`, and secrets become `⟦SECRET⟧`. What the
  anonymizer can't hide (code structure, domain vocabulary, numbers, a name fused with other letters, …) is
  listed in [`docs/summarization.md`](summarization.md) under "What still leaks". This is pseudonymization,
  not anonymity: allow Cloud only for projects whose remaining text you are willing to share.
- **Logged:** one `[llm]` line per attempt with sizes, estimated tokens, latency, outcome, profile, model and
  fallback step, the failure class of a call that failed (a code from a fixed list, such as `bridge_unreachable` or
  `agent_cli_timeout`) and the usage counters. Never the prompt, the answer, an error message, a name, a path or
  the token.

## 6. Turning it off

- **Instantly:** set the chains back to `ollama` (Settings › Summaries). The next call uses Ollama.
- **Everything at once:** stop the bridge (`systemctl --user stop llm-bridge`). Every cloud attempt then fails
  as unreachable and falls back to Ollama where the chain lists it.
- Per project: turn **Cloud** off on the Projects page.

## 7. Not supported

- Running a CLI inside the graph_mem container, or bind-mounting the host's CLI into it (the credential would
  be in the image, the uid wouldn't match, and an auto-update would swap the binary under the gate). The host
  bridge is the supported deployment.
- Embeddings: they stay on Ollama (fixed vector dimensions, called on every write).
- Per-model prices or costs in money: the usage card shows estimated tokens only (a lower bound; the CLI's
  own overhead is invisible).
