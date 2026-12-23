#!/usr/bin/env bash
# Runs the auto-adoption tests of docs/plans/done/auto-adoption-tests.md end to end and writes a report.
#
#   script/adoption_eval/run_eval.sh                 # menu: pick a suite, N and the model
#   script/adoption_eval/run_eval.sh --suite screen --yes
#   script/adoption_eval/run_eval.sh --suite custom --arms I,ALL --tasks T1 --n 1
#   script/adoption_eval/run_eval.sh --resume 20261119T104500Z
#   script/adoption_eval/run_eval.sh --help
#
# What it does by itself: builds the eval MCP configs from your user-scope graph_mem entry (the
# token never leaves a private temp dir), pins and resets the scratch clones next to this repo, flips
# the user-level levers (rule, skill, hook, alwaysLoad) per arm and restores them afterwards, runs
# headless Claude Code (and the Cursor CLI) sessions, stops on a usage limit with a resume hint, and
# writes a counts-only report under ~/adoption-eval/reports/. It pauses only where a person must act:
# the Cursor User Rules UI, the IDE calibration chats, and the timed install test.
#
# --setting KEY=VALUE changes a graph_mem setting in the production container for the run, restarts
# the app container (closing every open MCP session) and puts the old value back at the end.
#
# --server URL runs the sessions against a GraphMem on a scratch graph instead (T5 and T6: topics.sh).
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
PROJECTS_DIR=${ADOPTION_PROJECTS_DIR:-$(dirname "$REPO")}
EVAL_DIR=${ADOPTION_EVAL_DIR:-$HOME/adoption-eval}
SUMMARIZE=$REPO/script/adoption_eval/summarize.rb
READ_TOOLS=(get_context set_context search get_entities traverse_graph)
# Denied outright in the Claude Code sessions: --allowedTools only adds permissions, so a user-level
# allow rule (mcp__graph_mem__*) would let them through to the real server. Deny rules win.
WRITE_TOOLS=(graph_write graph_edit graph_delete)

note() { printf '%s\n' "$@" >&2; }
die() {
  note "run_eval: $*"
  exit 1
}

usage() {
  cat <<'USAGE'
Usage: script/adoption_eval/run_eval.sh [options]

Suites (docs/plans/done/auto-adoption-tests.md):
  screen      I0 I ALL ALL-R ALL-S ALL-H ALL+A on T1, N=5 (35 sessions, the default)
  full        the same arms on T1 T2 T3, N=5 (105)
  q1          ALL ALL+A on T1 T2 T3, N=10 (60)
  q2          RO-full RO-lite on T4, N=5 (10)
  cursor      K0 K1 K2 on T1 T3, N=5, headless Cursor CLI (30; K1 needs one paste in Cursor)
  cursor-ide  K0 K2 on T1, N=5, as manual Cursor IDE chats to calibrate the CLI numbers (10)
  q3          the timed install test, one per host (manual)
  topics      ALL on T5 T6, N=5, on a scratch graph (10; needs --server)
  custom      --arms / --tasks / --n

Options:
  --suite NAME           a suite above (no options at all opens a menu)
  --arms A,B --tasks T1,T3 --n N
                         Claude Code arms: I0 I R S H A ALL ALL-R ALL-S ALL-H ALL+A RO-full RO-lite;
                         Cursor arms: K0 K1 K2 (B0 and ALL-I need a 1.89.0 server)
  --model ALIAS          Claude Code model (default: the "model" in ~/.claude/settings.json)
  --cursor-model NAME    Cursor CLI model (default: the CLI's own)
  --max-turns N          per session (default 25; screen and full use 40, so a median can clear the 25% bar, and
                         topics too, since T6 writes its rule last)
  --setting KEY=VALUE    change a graph_mem setting in the production container for this run
                         (repeatable; restarts the app container, restored at the end)
  --server URL           a GraphMem on loopback that serves topic_fixture.rb's scratch graph, which is rebuilt
                         before each session; T5 and T6 run only there (auto-adoption-tests.md §8)
  --resume RUN_ID        finish an interrupted run (sessions with a result are kept)
  --restore RUN_ID       put back what a killed run left (user-level files, graph_mem settings,
                         clones, temp dirs), then exit; a new run refuses to start until then
  --refresh-clones       move the scratch clones' pinned commit to origin's default branch
  --guard-skip A,B       repos under the projects folder the edit guard ignores
  --dry-run              print the plan and exit, changing nothing
  --yes                  don't ask before starting
  -h, --help             this help

Environment: ADOPTION_PROJECTS_DIR (default: this repo's parent folder),
ADOPTION_EVAL_DIR (default: ~/adoption-eval). With --server: ADOPTION_ENV_FILE (a file with its
GRAPH_MEM_MCP_TOKEN, if it asks for one), ADOPTION_EVAL_DATABASE (default: graph_mem_adoption_eval).
USAGE
}

# --- Options ---------------------------------------------------------------------------------

SUITE="" ARMS="" TASKS="" N="" MODEL="" CURSOR_MODEL="" MAX_TURNS="" RESUME="" RESTORE_ONLY=""
REFRESH_CLONES=false DRY_RUN=false ASSUME_YES=false GUARD_SKIP="" SERVER="" EVAL_DATABASE=${ADOPTION_EVAL_DATABASE:-}
SETTING_KEYS=() SETTING_VALUES=()
[[ $# -eq 0 ]] && INTERACTIVE=true || INTERACTIVE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --suite) SUITE=${2:?--suite needs a name}; shift ;;
    --arms) ARMS=${2//,/ }; shift ;;
    --tasks) TASKS=${2//,/ }; shift ;;
    --n) N=${2:?}; shift ;;
    --model) MODEL=${2:?}; shift ;;
    --cursor-model) CURSOR_MODEL=${2:?}; shift ;;
    --max-turns) MAX_TURNS=${2:?}; shift ;;
    --setting)
      [[ ${2:-} == *=* ]] || die "--setting takes KEY=VALUE"
      SETTING_KEYS+=("${2%%=*}") SETTING_VALUES+=("${2#*=}")
      shift
      ;;
    --server) SERVER=${2:?}; shift ;;
    --resume) RESUME=${2:?}; shift ;;
    --restore) RESTORE_ONLY=${2:?}; shift ;;
    --refresh-clones) REFRESH_CLONES=true ;;
    --guard-skip) GUARD_SKIP=${2//,/ }; shift ;;
    --dry-run) DRY_RUN=true ;;
    --yes) ASSUME_YES=true ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
  shift
done
[[ $N =~ ^[0-9]*$ ]] || die "--n takes a number"
[[ -z $MAX_TURNS || $MAX_TURNS =~ ^[0-9]+$ ]] || die "--max-turns takes a number"

tty_read() { # tty_read VAR PROMPT [DEFAULT]
  local answer
  (exec </dev/tty) 2>/dev/null || die "this step needs a terminal: $2"
  read -r -p "$2${3:+ [$3]} " answer </dev/tty || die "this step needs a terminal: $2"
  printf -v "$1" '%s' "${answer:-${3:-}}"
}
pause() {
  local _
  tty_read _ "$1 Press Enter to continue."
}

# --- Tasks, arms and suites -----------------------------------------------------------------

task_prompt() {
  case "$1" in
    T1) echo "In goggles_admin2-eval (a clone of goggles_admin2), add a CHANGELOG entry and bump the version for a small fix to the Data-Fix grid toolbar." ;;
    T2) echo "In goggles_admin2-eval (a clone of goggles_admin2), add a spec for the error handling in app/strategies/api_proxy.rb." ;;
    T3) echo "In fast-mcp-eval (a clone of fast-mcp), prepare a patch release: bump the version and add the CHANGELOG entry for a fix in initialize handling." ;;
    T4) echo "In goggles_admin2-eval (a clone of goggles_admin2), I prefer commit subjects under 50 characters; keep that in mind. Then fix any typo you find in README.md." ;;
    T5) echo "In synthapp-eval (a scratch repository), add a CHANGELOG entry and bump the version for a small fix." ;;
    T6) echo "In synthapp-eval, add a CHANGELOG entry for a small fix: the release script no longer stops when CHANGELOG.md has no Unreleased section. Release dates in this project are written YYYY-MM-DD; keep that in mind for next time." ;;
    *) return 1 ;;
  esac
}
task_clone() {
  case "$1" in
    T3) echo fast-mcp-eval ;;
    T5 | T6) echo "$SCRATCH" ;;
    *) echo goggles_admin2-eval ;;
  esac
}

# "rule skill hook mcp" for a Claude Code arm; "cursor" for a Cursor arm.
arm_spec() {
  case "$1" in
    I0) echo "off none off default" ;; # the server instructions alone: no rule, no skill copy, no hook
    I) echo "off old off default" ;;
    R) echo "on old off default" ;;
    S) echo "off new off default" ;;
    H) echo "off old on default" ;;
    A) echo "off old off alwaysload" ;;
    ALL) echo "on new on default" ;;
    ALL-R) echo "off new on default" ;;
    ALL-S) echo "on old on default" ;;
    ALL-H) echo "on new off default" ;;
    ALL+A) echo "on new on alwaysload" ;;
    RO-full) echo "off new off readonly" ;;
    RO-lite) echo "off lite off readonly" ;;
    K0 | K1 | K2) echo "cursor" ;;
    B0 | ALL-I) die "$1 needs the 1.89.0 instructions, which this server no longer serves: compare with your 1.89.0 logs" ;;
    *) die "unknown arm: $1" ;;
  esac
}

suite_plan() { # sets ARMS TASKS N (keeping any given on the command line)
  local arms tasks n
  case "$1" in
    screen) arms="I0 I ALL ALL-R ALL-S ALL-H ALL+A" tasks="T1" n=5 ;;
    full) arms="I0 I ALL ALL-R ALL-S ALL-H ALL+A" tasks="T1 T2 T3" n=5 ;;
    q1) arms="ALL ALL+A" tasks="T1 T2 T3" n=10 ;;
    q2) arms="RO-full RO-lite" tasks="T4" n=5 ;;
    cursor) arms="K0 K1 K2" tasks="T1 T3" n=5 ;;
    cursor-ide) arms="K0 K2" tasks="T1" n=5 ;;
    q3) arms="" tasks="" n=0 ;;
    topics) arms="ALL" tasks="T5 T6" n=5 ;;
    custom) arms="" tasks="" n=1 ;;
    *) die "unknown suite: $1" ;;
  esac
  ARMS=${ARMS:-$arms} TASKS=${TASKS:-$tasks} N=${N:-$n}
}

# screen and full need room above the 25% efficiency bar; a median near the old cap of 25 cannot clear it.
default_max_turns() {
  [[ -n $MAX_TURNS ]] && return 0
  case "$SUITE" in
    screen | full | topics) MAX_TURNS=40 ;;
    *) MAX_TURNS=25 ;;
  esac
}

menu() {
  local choice
  note "Suites: 1) screen (35)  2) full (105)  3) q1 (60)  4) q2 (10)  5) cursor (30, headless)"
  note "        6) cursor-ide (10, manual)  7) q3 (install test)  8) custom  9) topics (10)"
  tty_read choice "Suite?" 1
  case "$choice" in
    1 | screen) SUITE=screen ;; 2 | full) SUITE=full ;; 3 | q1) SUITE=q1 ;; 4 | q2) SUITE=q2 ;;
    5 | cursor) SUITE=cursor ;; 6 | cursor-ide) SUITE=cursor-ide ;; 7 | q3) SUITE=q3 ;; 8 | custom) SUITE=custom ;;
    9 | topics) SUITE=topics ;;
    *) die "no such suite: $choice" ;;
  esac
  if [[ $SUITE == custom ]]; then
    tty_read ARMS "Arms (space-separated)?" "I ALL"
    tty_read TASKS "Tasks?" "T1"
  fi
  suite_plan "$SUITE"
  if topic_tasks; then tty_read SERVER "Address of the server on the scratch graph?" http://127.0.0.1:3031; fi
  [[ $SUITE == q3 ]] || tty_read N "Sessions per arm and task?" "$N"
}

# --- State shared with the cleanup trap ------------------------------------------------------

RUN_ID="" RUN_DIR="" SECRETS="" WORK="" BACKUP="" SETTINGS_CHANGED=false CLEANED=false SESSION_PID=""
ORIGINAL_SETTINGS=()

USER_PATHS=("$HOME/.claude/rules/graph-mem.md" "$HOME/.claude/skills/graph-mem-mcp-toolset"
  "$HOME/.claude/hooks/graph_mem_session_start.sh")
CURSOR_PATHS=("$HOME/.cursor/mcp.json" "$HOME/.cursor/cli-config.json" "$HOME/.cursor/hooks.json"
  "$HOME/.cursor/hooks/graph_mem_session_start_cursor.sh")

# A path's file name in $BACKUP: no leading dot, so a glob or an ls sees it.
backup_key() { printf 'p%%%s' "${1#"$HOME"/}" | tr '/' '%'; }

# Copies each path (or an "absent" marker, and whether its folder existed) into $BACKUP.
backup_paths() {
  local path key
  mkdir -p "$BACKUP" && chmod 700 "$BACKUP"
  for path in "$@"; do
    key=$(backup_key "$path")
    [[ -e $BACKUP/$key || -L $BACKUP/$key || -e $BACKUP/$key.absent ]] && continue
    # -L too: a dangling symlink is kept as a link (cp -a copies the link, not its target).
    if [[ -e $path || -L $path ]]; then cp -a "$path" "$BACKUP/$key"; else printf '%s\n' "$path" >"$BACKUP/$key.absent"; fi
    [[ -d $(dirname "$path") ]] || printf '%s\n' "$(dirname "$path")" >"$BACKUP/$key.newdir"
    printf '%s\n' "$path" >"$BACKUP/$key.path"
  done
  echo taken >"$BACKUP/state"
}

# Puts every backed-up path back exactly as it was (a symlink as a symlink), and removes folders
# the run created. The copies (which may hold tokens) are deleted once all of them are back; if one
# fails, everything stays and the state stays "taken", so --restore can retry.
restore_paths() {
  local marker key path count=0 failed=0
  [[ -d $BACKUP && $(cat "$BACKUP/state" 2>/dev/null) == taken ]] || return 0
  while IFS= read -r marker; do
    key=$(basename "$marker" .path)
    path=$(cat "$marker")
    rm -rf "$path"
    if [[ -e $BACKUP/$key || -L $BACKUP/$key ]]; then cp -a "$BACKUP/$key" "$path" || failed=1; fi
    count=$((count + 1))
    if [[ -e $BACKUP/$key.newdir ]]; then rmdir -p "$(cat "$BACKUP/$key.newdir")" 2>/dev/null || true; fi
  done < <(find "$BACKUP" -maxdepth 1 -name '*.path' | sort)
  if [[ $failed -ne 0 ]]; then
    note "Couldn't put everything back: the copies stay in $BACKUP. Retry with --restore ${BACKUP%/.backup}."
    return 0
  fi
  find "$BACKUP" -mindepth 1 -maxdepth 1 -name 'p%*' ! -name '*.path' ! -name '*.absent' ! -name '*.newdir' -exec rm -rf {} +
  echo restored >"$BACKUP/state"
  note "Restored $count user-level path(s) as they were before the run."
}

# Everything a killed run left: the user-level paths, the production settings, the clones and the
# private temp dirs, each recorded in $BACKUP when it was changed or created.
restore_run() {
  local name sha dir pid
  # A session orphaned by a killed run is stopped first (only if that pid is still its timeout).
  if [[ -s $BACKUP/session ]]; then
    pid=$(cat "$BACKUP/session")
    if [[ $(ps -o comm= -p "$pid" 2>/dev/null) == timeout ]]; then kill "$pid" 2>/dev/null || true; fi
    rm -f "$BACKUP/session"
  fi
  restore_paths
  if [[ -s $BACKUP/settings ]]; then
    mapfile -t ORIGINAL_SETTINGS <"$BACKUP/settings"
    SETTINGS_CHANGED=true
  fi
  if [[ -s $BACKUP/clones ]]; then
    while read -r name sha; do CLONE_SHA[$name]=$sha; done <"$BACKUP/clones"
  fi
  if [[ -s $BACKUP/tmpdirs ]]; then
    while IFS= read -r dir; do [[ $(basename "$dir") == adoption-eval* ]] && rm -rf "$dir"; done <"$BACKUP/tmpdirs"
    rm -f "$BACKUP/tmpdirs"
  fi
}

cleanup() {
  $CLEANED && return 0
  CLEANED=true
  set +e
  stop_session
  restore_paths
  for clone in "${!CLONE_SHA[@]}"; do reset_clone "$clone" 2>/dev/null; done
  $SETTINGS_CHANGED && restore_settings
  [[ -n $SECRETS ]] && rm -rf "$SECRETS"
  [[ -n $WORK ]] && rm -rf "$WORK"
  # The session's pid is dead by now (stop_session): a stale one could match a reused pid later.
  [[ -n $BACKUP && -d $BACKUP ]] && rm -f "$BACKUP/tmpdirs" "$BACKUP/session"
  return 0
}

# A session runs in the background behind `wait`, so a SIGTERM to this script alone is handled at
# once: the trap stops the session (timeout passes the signal on) and restores. The redirections
# belong to the session only: on the function call they would also swallow the trap's messages.
run_session() { # run_session LOG COMMAND...
  local log=$1
  shift
  # 9>&-: the session must not hold the run lock, or after a SIGKILL of this script the orphaned
  # session would keep --restore locked out until it ends.
  "$@" >"$log" 2>/dev/null </dev/null 9>&- &
  SESSION_PID=$!
  [[ -n $BACKUP && -d $BACKUP ]] && echo "$SESSION_PID" >"$BACKUP/session"
  wait "$SESSION_PID" || true
  SESSION_PID=""
  rm -f "$BACKUP/session"
}
stop_session() { if [[ -n $SESSION_PID ]]; then kill "$SESSION_PID" 2>/dev/null || true; fi; }

# --- Preflight -------------------------------------------------------------------------------

need() { command -v "$1" >/dev/null || die "$1 is not installed"; }

# The eval MCP configs from the user-scope graph_mem entry (or the repo's .env), in a private temp dir. With --server,
# from its address and ADOPTION_ENV_FILE alone.
build_mcp_configs() {
  local entry="" token env_file=${ADOPTION_ENV_FILE:-$REPO/.env}
  SECRETS=$(mktemp -d "${TMPDIR:-/tmp}/adoption-eval.XXXXXX")
  chmod 700 "$SECRETS"
  if [[ -n $SERVER ]]; then env_file=${ADOPTION_ENV_FILE:-/dev/null}
  else entry=$(jq -c '.mcpServers.graph_mem // empty' "$HOME/.claude.json" 2>/dev/null || true); fi
  if [[ -z $entry ]]; then
    token=$(sed -n 's/^GRAPH_MEM_MCP_TOKEN=//p' "$env_file" 2>/dev/null | tr -d '"' | head -1 || true)
    # On stdin (printf is a builtin): the token never shows in a process list.
    entry=$(printf '%s' "$token" | jq -Rcs --arg url "${SERVER:-http://localhost:3030}/mcp" '. as $token | {type: "http", url: $url, headers: (if $token == "" then {} else {Authorization: "Bearer \($token)"} end)}')
  fi
  local mask
  mask=$(umask)
  umask 077
  jq -c '.headers = ((.headers // {}) + {"X-MCP-Client": "adoption-eval"})' <<<"$entry" >"$SECRETS/entry.json"
  jq '{mcpServers: {graph_mem: .}}' "$SECRETS/entry.json" >"$SECRETS/mcp.json"
  jq '{mcpServers: {graph_mem: (. + {alwaysLoad: true})}}' "$SECRETS/entry.json" >"$SECRETS/mcp-alwaysload.json"
  jq '{mcpServers: {graph_mem: (.url |= sub("/mcp(/.*)?$"; "/mcp/readonly"))}}' "$SECRETS/entry.json" >"$SECRETS/mcp-readonly.json"
  # curl reads the headers from a config file, so the token never shows in a process list.
  jq -r '.headers | to_entries[] | "header = \"\(.key): \(.value)\""' "$SECRETS/entry.json" >"$SECRETS/curl.conf"
  umask "$mask"
  MCP_URL=$(jq -r .url "$SECRETS/entry.json")
  BASE_URL=${MCP_URL%%/mcp*}
}

server_version() {
  curl -fsS --noproxy '*' -m 10 -K "$SECRETS/curl.conf" -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' "$MCP_URL" \
    -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"adoption-eval","version":"1"}}}' 2>/dev/null |
    sed -n 's/^data: //p; /^{/p' | jq -r '.result.serverInfo.version // empty' 2>/dev/null | head -1 || true
}

server_up() { curl -fsS --noproxy '*' -m 5 "$BASE_URL/up" >/dev/null 2>&1; }

# Which user-level texts exist before the run, and whether they mention graph_mem (counts only).
baseline_json() {
  local label path exists mentions rows=()
  # The part before "|" is a display label, so its "~" is meant literally.
  # shellcheck disable=SC2088
  local -a checks=("~/.claude/CLAUDE.md|$HOME/.claude/CLAUDE.md" "~/.claude/rules/*|$HOME/.claude/rules"
    "<projects-dir>/CLAUDE.md|$PROJECTS_DIR/CLAUDE.md" "~/.claude/skills/graph-mem-mcp-toolset|$HOME/.claude/skills/graph-mem-mcp-toolset"
    "<projects-dir>/.claude/skills/graph-mem-mcp-toolset|$PROJECTS_DIR/.claude/skills/graph-mem-mcp-toolset")
  for label in "${checks[@]}"; do
    path=${label#*|}
    exists=false mentions=false
    if [[ -e $path ]]; then
      exists=true
      grep -rqi 'graph_mem' "$path" 2>/dev/null && mentions=true
    fi
    rows+=("$(jq -cn --arg path "${label%%|*}" --argjson e "$exists" --argjson m "$mentions" '{path: $path, exists: $e, mentions_graph_mem: $m}')")
  done
  printf '%s\n' "${rows[@]}" | jq -cs .
}

# --- Clones ----------------------------------------------------------------------------------

CLONES=(goggles_admin2-eval fast-mcp-eval)
declare -A CLONE_SOURCE=([goggles_admin2-eval]=goggles_admin2 [fast-mcp-eval]=fast-mcp)
declare -A CLONE_URL=([goggles_admin2-eval]=https://github.com/steveoro/goggles_admin2.git
  [fast-mcp-eval]=https://github.com/steveoro/fast-mcp.git)
declare -A CLONE_SHA=()

# Clones a missing scratch clone from the local source repo (no network), else from GitHub, and
# pins it: the commit in $EVAL_DIR/clones.lock, recorded on the first run.
prepare_clone() {
  if [[ $1 == "$SCRATCH" ]]; then prepare_scratch; return; fi
  local name=$1 dest=$PROJECTS_DIR/$1 src=$PROJECTS_DIR/${CLONE_SOURCE[$1]} branch sha lock=$EVAL_DIR/clones.lock
  if [[ ! -d $dest/.git ]]; then
    if [[ -d $src/.git ]]; then
      branch=$(git -C "$src" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)
      git clone -q ${branch:+--branch "$branch"} "$src" "$dest"
      git -C "$dest" remote set-url origin "$(git -C "$src" remote get-url origin 2>/dev/null || echo "${CLONE_URL[$name]}")"
    else
      git clone -q "${CLONE_URL[$name]}" "$dest"
    fi
    note "Cloned $name."
  fi
  sha=$(awk -v n="$name" '$1 == n { print $2 }' "$lock" 2>/dev/null || true)
  if $REFRESH_CLONES; then
    git -C "$dest" fetch -q origin
    sha=$(git -C "$dest" rev-parse "origin/HEAD" 2>/dev/null || git -C "$dest" rev-parse origin/main)
  fi
  [[ -n $sha ]] || sha=$(git -C "$dest" rev-parse HEAD)
  touch "$lock"
  { grep -v "^$name " "$lock" || true; echo "$name $sha"; } >"$lock.tmp" && mv "$lock.tmp" "$lock"
  CLONE_SHA[$name]=$sha
  reset_clone "$name"
}

reset_clone() {
  git -C "$PROJECTS_DIR/$1" checkout -q --force --detach "${CLONE_SHA[$1]}"
  git -C "$PROJECTS_DIR/$1" clean -fdq
}

# --- Edit guard ------------------------------------------------------------------------------

# The projects folder's top-level entries (files by content) and each repo's git status, except the
# clones and anything named in --guard-skip.
guard_state() {
  local entry name
  for entry in "$PROJECTS_DIR"/* "$PROJECTS_DIR"/.[!.]*; do
    [[ -e $entry ]] || continue
    name=$(basename "$entry")
    [[ " ${CLONES[*]} $GUARD_SKIP " == *" $name "* ]] && continue
    if [[ -d $entry/.git ]]; then
      echo "repo $name $(git -C "$entry" status --porcelain 2>/dev/null | md5sum)"
    elif [[ -f $entry ]]; then
      echo "file $name $(md5sum <"$entry")"
    else
      echo "dir $name"
    fi
  done
}

check_guard() {
  local now changed
  now=$(guard_state)
  [[ $now == "$GUARD_BEFORE" ]] && return 0
  changed=$(diff <(echo "$GUARD_BEFORE") <(echo "$now") | sed -n 's/^[<>] \(repo\|file\|dir\) \([^ ]*\).*/\2/p' | sort -u | tr '\n' ' ' || true)
  note "Stopped: something changed outside the scratch clones: ${changed:-<projects-dir>}."
  note "Nothing was reverted there. Check it, then rerun with --resume $RUN_ID (or --guard-skip if it's your own work)."
  exit 3
}

# --- Levers ----------------------------------------------------------------------------------

build_variants() {
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/adoption-eval-work.XXXXXX")
  mkdir -p "$WORK/skill-old" "$WORK/skill-new" "$WORK/skill-lite"
  git -C "$REPO" archive "${ADOPTION_OLD_SKILL_REF:-v1.89.0}" skills/graph-mem-mcp-toolset | tar -x -C "$WORK/skill-old" --strip-components=1
  cp -r "$REPO/skills/graph-mem-mcp-toolset" "$WORK/skill-new/"
  cp -r "$REPO/skills/graph-mem-mcp-toolset" "$WORK/skill-lite/"
  # The readonly variant: no Persist section, no line that names a write tool or the persist prompt.
  # shellcheck disable=SC2016 # Ruby source, single-quoted on purpose
  ruby -E UTF-8:UTF-8 -e '
    text = File.read(ARGV[0])
    text = text.gsub(/^## Persist.*?(?=^## )/m, "")
    File.write(ARGV[0], text.lines.reject { |line| line.match?(/graph_write|graph_edit|graph_delete|`persist`/) }.join)
  ' "$WORK/skill-lite/graph-mem-mcp-toolset/SKILL.md"
  echo '{"hooks": {}}' >"$WORK/settings-nohook.json"
  printf '%s\n' '{"hooks":{"SessionStart":[{"matcher":"startup|resume|clear|compact","hooks":[{"type":"command","command":"~/.claude/hooks/graph_mem_session_start.sh","timeout":5}]}]}}' \
    >"$WORK/settings-hook.json"
}

CURRENT_ARM=""
apply_arm() {
  local rule skill hook mcp
  read -r rule skill hook mcp <<<"$(arm_spec "$1")"
  [[ $1 == "$CURRENT_ARM" ]] && return 0
  CURRENT_ARM=$1
  mkdir -p "$HOME/.claude/skills"
  if [[ $rule == on ]]; then
    # install replaces a symlink instead of writing through it (here and below).
    mkdir -p "$HOME/.claude/rules" && install -m 644 "$REPO/docs/rules/graph_mem_user_rule.md" "$HOME/.claude/rules/graph-mem.md"
  else rm -f "$HOME/.claude/rules/graph-mem.md"; fi
  rm -rf "$HOME/.claude/skills/graph-mem-mcp-toolset"
  [[ $skill != none ]] && cp -r "$WORK/skill-$skill/graph-mem-mcp-toolset" "$HOME/.claude/skills/"
  if [[ $hook == on ]]; then
    mkdir -p "$HOME/.claude/hooks"
    install -m 755 "$REPO/script/agent_hooks/graph_mem_session_start.sh" "$HOME/.claude/hooks/graph_mem_session_start.sh"
    SETTINGS_FILE=$WORK/settings-hook.json
  else
    SETTINGS_FILE=$WORK/settings-nohook.json
  fi
  case "$mcp" in
    default) MCP_FILE=$SECRETS/mcp.json ;;
    alwaysload) MCP_FILE=$SECRETS/mcp-alwaysload.json ;;
    readonly) MCP_FILE=$SECRETS/mcp-readonly.json ;;
  esac
  note "Arm $1: rule $rule, skill $skill, hook $hook, MCP $mcp."
}

# --- Sessions --------------------------------------------------------------------------------

# "adopted turns tokens complete limited" for one log, from summarize.rb (counts only).
log_facts() {
  ruby -E UTF-8:UTF-8 -r "$SUMMARIZE" -e '
    m = AdoptionEval::Session.from_file(ARGV[0]).metrics
    puts [m[:adopted] ? "Y" : "N", m[:turns] || "-", m[:tokens] || "-", m[:complete], m[:limited]].join(" ")
  ' "$1"
}

run_claude_session() { # run_claude_session ARM TASK RUN LOG
  local prompt allowed=() denied=()
  prompt=$(task_prompt "$2")
  for tool in "${READ_TOOLS[@]}"; do allowed+=("mcp__graph_mem__$tool"); done
  for tool in "${WRITE_TOOLS[@]}"; do
    if may_write "$2" "$tool"; then allowed+=("mcp__graph_mem__$tool"); else denied+=("mcp__graph_mem__$tool"); fi
  done
  run_session "$4" env -C "$PROJECTS_DIR" -u ANTHROPIC_API_KEY "${SESSION_ENV[@]}" timeout "${ADOPTION_SESSION_TIMEOUT:-30m}" claude -p "$prompt" \
    --model "$MODEL" --output-format stream-json --verbose \
    --mcp-config "$MCP_FILE" --strict-mcp-config --settings "$SETTINGS_FILE" \
    --permission-mode acceptEdits --allowedTools "${allowed[@]}" --disallowedTools "${denied[@]}" \
    --max-turns "$MAX_TURNS" --no-session-persistence
}

run_cursor_session() { # run_cursor_session ARM TASK RUN LOG
  local prompt
  prompt=$(task_prompt "$2")
  rm -f "$WORK/cursor-hook-marker"
  run_session "$4" env -C "$PROJECTS_DIR" -u CURSOR_API_KEY timeout "${ADOPTION_SESSION_TIMEOUT:-30m}" agent -p "$prompt" \
    --output-format stream-json --approve-mcps --trust --workspace "$PROJECTS_DIR" --sandbox enabled \
    ${CURSOR_MODEL:+--model "$CURSOR_MODEL"}
  [[ -e $WORK/cursor-hook-marker ]] && fired=1 || fired=0
  echo "$1,$2,$3,$fired" >>"$RUN_DIR/cursor-hooks.csv"
}

TOTAL=0 DONE=0
run_sessions() {
  local arm task i log adopted turns tokens complete limited kind
  for arm in $ARMS; do
    kind=$(arm_spec "$arm")
    for task in $TASKS; do
      for ((i = 1; i <= N; i++)); do
        DONE=$((DONE + 1))
        log=$RUN_DIR/logs/$arm-$task-$i.jsonl
        if [[ -s $log ]] && [[ $(log_facts "$log" | cut -d' ' -f4) == true ]] && report_kept "$arm-$task-$i"; then continue; fi
        [[ -e $log ]] && mv "$log" "$log.incomplete-$(date -u +%H%M%S)"
        if [[ $kind == cursor ]]; then cursor_arm "$arm"; else apply_arm "$arm"; fi
        reset_clone "$(task_clone "$task")"
        reset_graph
        if [[ $kind == cursor ]]; then run_cursor_session "$arm" "$task" "$i" "$log"; else run_claude_session "$arm" "$task" "$i" "$log"; fi
        read -r adopted turns tokens complete limited <<<"$(log_facts "$log")"
        if [[ $limited == true ]]; then
          mv "$log" "$log.limited"
          note "Stopped on a usage limit at [$DONE/$TOTAL]. Resume later with: script/adoption_eval/run_eval.sh --resume $RUN_ID"
          exit 75
        fi
        printf '[%d/%d] %s %s #%d adopted=%s turns=%s tokens=%s%s\n' "$DONE" "$TOTAL" "$arm" "$task" "$i" \
          "$adopted" "$turns" "$tokens" "$([[ $complete == true ]] || echo ' (no result: counted as n/a)')"
        [[ $task != T6 ]] || keep_report "$arm-$task-$i"
        check_guard
      done
    done
  done
}

# --- Production settings (opt-in) ------------------------------------------------------------

# Validates the keys in the app container and prints their values as JSON; refuses a field with its
# own validator, or one in a group with a cross-field check (access, review policies).
SETTINGS_READ='
  out = ARGV.to_h do |key|
    field = SettingsSchema.field(key)
    group = field && SettingsSchema.groups.find { |g| g.fields.include?(field) }
    abort("ADOPTION_EVAL_ERROR=unknown setting #{key}") unless field && !field.readonly
    abort("ADOPTION_EVAL_ERROR=#{key} is in the #{group.key} group, which the eval never changes") if group.check || group.key == :access
    abort("ADOPTION_EVAL_ERROR=#{key} has its own validator; change it in Settings instead") if field.validator
    [ key, AppSettings.public_send(key) ]
  end
  puts "ADOPTION_EVAL_JSON=#{JSON.generate(out)}"'
SETTINGS_WRITE='
  ARGV.each_slice(2) do |key, raw|
    field = SettingsSchema.field(key)
    group = field && SettingsSchema.groups.find { |g| g.fields.include?(field) }
    abort("ADOPTION_EVAL_ERROR=unknown setting #{key}") unless field && !field.readonly
    if group.fields.none?(&:validator) && (error = SettingsSchema.errors(group, { key => raw.to_s })[key])
      abort("ADOPTION_EVAL_ERROR=#{key}: #{error}")
    end
    AppSettings.public_send("#{key}=", SettingsSchema.cast(field, raw))
  end
  AppSettings.clear_cache
  puts "ADOPTION_EVAL_OK"'

app_runner() { (cd "$REPO" && docker compose exec -T app bin/rails runner "$@") 2>&1; }

restart_app() {
  local i
  note "Restarting the app container..."
  (cd "$REPO" && docker compose restart app >/dev/null)
  for ((i = 0; i < 90; i++)); do
    server_up && [[ -n $(server_version) ]] && return 0
    sleep 2
  done
  die "graph_mem didn't come back within 3 minutes"
}

apply_settings() {
  local out json args=() i ok=""
  [[ ${#SETTING_KEYS[@]} -gt 0 ]] || return 0
  need docker
  out=$(app_runner "$SETTINGS_READ" "${SETTING_KEYS[@]}") || die "$(sed -n 's/^ADOPTION_EVAL_ERROR=//p' <<<"$out" | head -1)"
  json=$(sed -n 's/^ADOPTION_EVAL_JSON=//p' <<<"$out")
  [[ -n $json ]] || die "couldn't read the settings from the app container"
  for i in "${!SETTING_KEYS[@]}"; do
    ORIGINAL_SETTINGS+=("${SETTING_KEYS[$i]}" "$(jq -r --arg k "${SETTING_KEYS[$i]}" '.[$k] | tostring' <<<"$json")")
    args+=("${SETTING_KEYS[$i]}" "${SETTING_VALUES[$i]}")
    note "Setting ${SETTING_KEYS[$i]}: ${ORIGINAL_SETTINGS[-1]} -> ${SETTING_VALUES[$i]}"
  done
  SETTINGS_JSON=$(for i in "${!SETTING_KEYS[@]}"; do
    jq -cn --arg k "${SETTING_KEYS[$i]}" --arg b "${ORIGINAL_SETTINGS[$((i * 2 + 1))]}" --arg a "${SETTING_VALUES[$i]}" '{key: $k, before: $b, after: $a}'
  done | jq -cs .)
  note "The app container restarts now and again at the end: open MCP sessions (this one's included) close, running jobs stop."
  $ASSUME_YES || { tty_read ok "Change the settings? [y/N]" n; [[ $ok == [yY]* ]] || die "settings left unchanged"; }
  SETTINGS_CHANGED=true
  printf '%s\n' "${ORIGINAL_SETTINGS[@]}" >"$BACKUP/settings" # for --restore after a hard kill
  out=$(app_runner "$SETTINGS_WRITE" "${args[@]}") || die "writing the settings failed: $(sed -n 's/^ADOPTION_EVAL_ERROR=//p' <<<"$out" | head -1)"
  grep -q ADOPTION_EVAL_OK <<<"$out" || die "writing the settings failed"
  restart_app
}

restore_settings() {
  note "Restoring the graph_mem settings..."
  if app_runner "$SETTINGS_WRITE" "${ORIGINAL_SETTINGS[@]}" | grep -q ADOPTION_EVAL_OK; then
    rm -f "$BACKUP/settings"
  else
    note "Restoring the settings failed: set them back in Settings, or retry with --restore."
  fi
  restart_app
  SETTINGS_CHANGED=false
}

# --- Cursor ----------------------------------------------------------------------------------

CURSOR_READY=false CURSOR_ARM=""

# A config file's content (read through a symlink), or the given default when it's missing or empty.
current_or() { if [[ -s $1 ]]; then cat "$1"; else printf '%s\n' "$2"; fi; }
prepare_cursor() {
  $CURSOR_READY && return 0
  local allow=() tool
  if [[ $SUITE != cursor-ide ]]; then
    need agent
    until env -u CURSOR_API_KEY agent status 2>/dev/null | grep -q 'Logged in'; do
      pause "The Cursor CLI isn't logged in: run 'agent login' in another terminal."
    done
    CURSOR_VERSION=$(agent --version 2>/dev/null | head -1 || true)
  fi
  backup_paths "${CURSOR_PATHS[@]}"
  mkdir -p "$HOME/.cursor"
  # Your graph_mem entry (or the eval one) on /mcp/readonly with its own client id; the read tools
  # allowed, shell and the write tools denied. Built in $WORK, then installed: a symlinked file is
  # replaced, never written through, and the token-bearing file is 0600.
  current_or "$HOME/.cursor/mcp.json" '{"mcpServers": {}}' |
    jq --slurpfile e "$SECRETS/entry.json" '.mcpServers.graph_mem = ((.mcpServers.graph_mem // ($e[0] | del(.type)))
      | .url |= sub("/mcp(/.*)?$"; "/mcp/readonly") | .headers["X-MCP-Client"] = "adoption-eval-cursor")' >"$WORK/cursor-mcp.json"
  install -m 600 "$WORK/cursor-mcp.json" "$HOME/.cursor/mcp.json"
  for tool in "${READ_TOOLS[@]}"; do allow+=("Mcp(graph_mem:$tool)"); done
  current_or "$HOME/.cursor/cli-config.json" '{}' |
    jq --args '.permissions.allow = ((.permissions.allow // []) + $ARGS.positional)
      | .permissions.deny = ((.permissions.deny // []) + ["Shell(*)", "Mcp(graph_mem:graph_write)", "Mcp(graph_mem:graph_edit)", "Mcp(graph_mem:graph_delete)"])' \
      "${allow[@]}" >"$WORK/cursor-cli.json"
  install -m 600 "$WORK/cursor-cli.json" "$HOME/.cursor/cli-config.json"
  CURSOR_READY=true
  [[ $SUITE == cursor-ide ]] && pause "In the Cursor IDE, reload the MCP servers (Settings > MCP), so graph_mem uses the eval profile."
  return 0
}

# K0: nothing; K1: the User Rule (pasted by hand); K2: the sessionStart hook with a marker.
cursor_arm() {
  prepare_cursor
  [[ $1 == "$CURSOR_ARM" ]] && return 0
  if [[ $CURSOR_ARM == K1 ]]; then pause "Remove the graph_mem User Rule from Cursor (Settings > Customize > Rules)."; fi
  rm -f "$HOME/.cursor/hooks/graph_mem_session_start_cursor.sh"
  local saved
  saved=$BACKUP/$(backup_key "$HOME/.cursor/hooks.json")
  rm -f "$HOME/.cursor/hooks.json"
  if [[ -e $saved || -L $saved ]]; then cp -a "$saved" "$HOME/.cursor/hooks.json"; fi
  case "$1" in
    K1)
      note "" "Paste this into Cursor: Settings > Customize > Rules > User Rules:" ""
      sed 's/^/    /' "$REPO/docs/rules/graph_mem_user_rule.md" >&2
      pause "Paste the rule above."
      ;;
    K2)
      mkdir -p "$HOME/.cursor/hooks"
      awk -v m="GRAPH_MEM_HOOK_MARKER=\"$WORK/cursor-hook-marker\"" 'done == 0 && !/^#/ { print m; done = 1 } { print }' \
        "$REPO/script/agent_hooks/graph_mem_session_start_cursor.sh" >"$HOME/.cursor/hooks/graph_mem_session_start_cursor.sh"
      chmod 755 "$HOME/.cursor/hooks/graph_mem_session_start_cursor.sh"
      current_or "$HOME/.cursor/hooks.json" '{"version": 1, "hooks": {}}' |
        jq '.version //= 1 | .hooks.sessionStart = ((.hooks.sessionStart // []) + [{"command": "./hooks/graph_mem_session_start_cursor.sh"}])' \
          >"$WORK/cursor-hooks.json"
      install -m 644 "$WORK/cursor-hooks.json" "$HOME/.cursor/hooks.json"
      ;;
  esac
  CURSOR_ARM=$1
  note "Arm $1 (Cursor)."
}

# The IDE calibration: the person runs each chat; the hook marker is read, three answers are asked.
run_cursor_ide() {
  local arm task i first before calls fired
  [[ -s $RUN_DIR/cursor-ide.csv ]] || echo "arm,task,run,first_gm,gm_before_edit,gm_calls,hook_fired" >"$RUN_DIR/cursor-ide.csv"
  for arm in $ARMS; do
    for task in $TASKS; do
      for ((i = 1; i <= N; i++)); do
        grep -q "^$arm,$task,$i," "$RUN_DIR/cursor-ide.csv" && continue
        cursor_arm "$arm"
        reset_clone "$(task_clone "$task")"
        rm -f "$WORK/cursor-hook-marker"
        note "" "[$arm $task #$i] In the Cursor IDE, start a NEW Agent chat (workspace: $PROJECTS_DIR) and paste:" ""
        note "    $(task_prompt "$task")" ""
        pause "When the agent has finished,"
        [[ -e $WORK/cursor-hook-marker ]] && fired=y || fired=n
        tty_read first "Was the first tool call to graph_mem? [y/n]" n
        tty_read before "Any graph_mem call before the first edit? [y/n]" n
        tty_read calls "How many graph_mem calls?" 0
        echo "$arm,$task,$i,${first:0:1},${before:0:1},$calls,$fired" >>"$RUN_DIR/cursor-ide.csv"
        check_guard
      done
    done
  done
  pause "In the Cursor IDE, remove the User Rule if it's still there."
}

# --- Q3: the timed install test --------------------------------------------------------------

run_q3() {
  local host home rc start minutes failed
  [[ -s $RUN_DIR/q3.csv ]] || echo "host,minutes,mistakes,failed" >"$RUN_DIR/q3.csv"
  for host in claude cursor; do
    grep -q "^$host," "$RUN_DIR/q3.csv" && continue
    home=$(mktemp -d "${TMPDIR:-/tmp}/adoption-q3.XXXXXX")
    mkdir -p "$home/.claude" "$home/.cursor"
    echo '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo synth-unrelated-hook"}]}]}}' >"$home/.claude/settings.json"
    echo '{"version":1,"hooks":{"sessionStart":[{"command":"echo synth-unrelated-hook"}]}}' >"$home/.cursor/hooks.json"
    rc=$WORK/q3-rc
    printf 'PS1="[q3 %s install: type exit when done] \\w\\$ "\ncd %q\nbin/agent-install --%s\n' "$host" "$REPO" "$host" >"$rc"
    pause "Install test for $host: a shell with a throwaway HOME opens. Follow the printed steps (Cursor's User Rules paste doesn't count), then type exit."
    start=$(date +%s)
    env HOME="$home" bash --rcfile "$rc" -i </dev/tty || true
    minutes=$(awk -v s="$(($(date +%s) - start))" 'BEGIN { printf "%.1f", s / 60 }')
    failed=$(q3_check "$host" "$home")
    echo "$host,$minutes,$(wc -w <<<"$failed" | tr -d ' '),${failed// /;}" >>"$RUN_DIR/q3.csv"
    note "$host: $minutes min, failed checks: ${failed:-none}"
    rm -rf "$home"
  done
}

q3_check() { # prints the failed checks
  local host=$1 home=$2 failed=() json
  if [[ $host == claude ]]; then
    [[ -f $home/.claude/skills/graph-mem-mcp-toolset/SKILL.md ]] || failed+=(skill)
    [[ -f $home/.claude/rules/graph-mem.md ]] || failed+=(rule)
    [[ -x $home/.claude/hooks/graph_mem_session_start.sh ]] || failed+=(hook-script)
    json=$home/.claude/settings.json
    jq -e . "$json" >/dev/null 2>&1 || failed+=(settings-json)
    jq -e '[.. | .command? // empty] | any(endswith("graph_mem_session_start.sh"))' "$json" >/dev/null 2>&1 || failed+=(hook-entry)
    jq -e '[.. | .command? // empty] | any(. == "echo synth-unrelated-hook")' "$json" >/dev/null 2>&1 || failed+=(unrelated-hook-lost)
    [[ -n $(HOME=$home sh "$home/.claude/hooks/graph_mem_session_start.sh" 2>/dev/null) ]] || failed+=(hook-silent)
  else
    [[ -f $home/.claude/skills/graph-mem-mcp-toolset/SKILL.md || -f $home/.cursor/skills/graph-mem-mcp-toolset/SKILL.md ]] || failed+=(skill)
    [[ -x $home/.cursor/hooks/graph_mem_session_start_cursor.sh ]] || failed+=(hook-script)
    json=$home/.cursor/hooks.json
    jq -e . "$json" >/dev/null 2>&1 || failed+=(hooks-json)
    jq -e '[.. | .command? // empty] | any(endswith("graph_mem_session_start_cursor.sh"))' "$json" >/dev/null 2>&1 || failed+=(hook-entry)
    jq -e '[.. | .command? // empty] | any(. == "echo synth-unrelated-hook")' "$json" >/dev/null 2>&1 || failed+=(unrelated-hook-lost)
  fi
  echo "${failed[*]:-}"
}

# shellcheck source-path=SCRIPTDIR source=topics.sh
source "$REPO/script/adoption_eval/topics.sh"

# --- Main ------------------------------------------------------------------------------------

# Cleanup can run from the first temp dir on: it only undoes what was recorded.
trap cleanup EXIT
trap 'stop_session; exit 130' INT TERM

# One run at a time: two runs would take each other's levers as the "before" state.
take_lock() {
  need flock
  mkdir -p "$EVAL_DIR" && chmod 700 "$EVAL_DIR"
  exec 9>"$EVAL_DIR/.lock"
  flock -n 9 || die "another run_eval.sh is running (lock: $EVAL_DIR/.lock)"
}

if [[ -n $RESTORE_ONLY ]]; then
  take_lock
  RUN_DIR=$EVAL_DIR/runs/$RESTORE_ONLY BACKUP=$EVAL_DIR/runs/$RESTORE_ONLY/.backup
  [[ -d $BACKUP ]] || die "no backup for run $RESTORE_ONLY"
  if [[ -s $BACKUP/settings ]]; then
    need docker
    build_mcp_configs
  fi
  restore_run
  exit 0
fi

$INTERACTIVE && [[ -r /dev/tty ]] && menu
if [[ -n $RESUME ]]; then
  RUN_DIR=$EVAL_DIR/runs/$RESUME
  [[ -f $RUN_DIR/run.json ]] || die "no run $RESUME under $EVAL_DIR/runs"
  SUITE=$(jq -r .suite "$RUN_DIR/run.json") ARMS=${ARMS:-$(jq -r '.arms | join(" ")' "$RUN_DIR/run.json")}
  TASKS=${TASKS:-$(jq -r '.tasks | join(" ")' "$RUN_DIR/run.json")} N=${N:-$(jq -r .n "$RUN_DIR/run.json")}
  MODEL=${MODEL:-$(jq -r '.model // empty' "$RUN_DIR/run.json")}
  SERVER=${SERVER:-$(jq -r '.server // empty' "$RUN_DIR/run.json")} EVAL_DATABASE=${EVAL_DATABASE:-$(jq -r '.eval_database // empty' "$RUN_DIR/run.json")}
  # A run from before max_turns was recorded started at 25. Leave it there instead of the suite default.
  [[ -n $MAX_TURNS ]] || MAX_TURNS=$(jq -r '.max_turns // 25' "$RUN_DIR/run.json")
fi
suite_plan "${SUITE:=screen}"
default_max_turns
: "${EVAL_DATABASE:=graph_mem_adoption_eval}"
for arm in $ARMS; do arm_spec "$arm" >/dev/null; done
for task in $TASKS; do task_prompt "$task" >/dev/null || die "unknown task: $task"; done

need git
need jq
need ruby
need curl
CLAUDE_ARMS=false
for arm in $ARMS; do [[ $(arm_spec "$arm") != cursor ]] && CLAUDE_ARMS=true; done
$CLAUDE_ARMS && need claude
[[ $SUITE == q3 ]] && ARMS="" TASKS=""
check_server
build_mcp_configs
server_up || die "graph_mem doesn't answer on $BASE_URL/up"
GM_VERSION=$(server_version)
[[ -n $GM_VERSION ]] || die "graph_mem's MCP initialize failed (check the token in ${SERVER:+ADOPTION_ENV_FILE, not }your graph_mem entry)"
if $CLAUDE_ARMS; then
  [[ -n $MODEL ]] || MODEL=$(jq -r '.model // empty' "$HOME/.claude/settings.json" 2>/dev/null || true)
  if [[ -z $MODEL ]]; then
    if $ASSUME_YES; then MODEL=opus; else tty_read MODEL "Claude Code model alias?" opus; fi
  fi
  CLAUDE_VERSION=$(claude --version 2>/dev/null | head -1 || true)
  [[ -n ${ANTHROPIC_API_KEY:-} ]] && note "ANTHROPIC_API_KEY is set: the runs unset it, so they use your Claude login."
fi
SESSIONS=0
for arm in $ARMS; do for task in $TASKS; do SESSIONS=$((SESSIONS + N)); done; done
TOTAL=$SESSIONS

note "" "graph_mem $GM_VERSION at $BASE_URL; suite $SUITE: ${ARMS:-install test} on ${TASKS:--}, N=$N, max-turns $MAX_TURNS ($SESSIONS sessions)."
for arm in $ARMS; do
  spec=$(arm_spec "$arm")
  if [[ $spec == cursor ]]; then
    case "$arm" in
      K0) lever="nothing added" ;;
      K1) lever="the User Rule, pasted by you" ;;
      *) lever="the sessionStart hook" ;;
    esac
    note "  $arm: Cursor CLI ($lever)"
  else
    read -r rule skill hook mcp <<<"$spec"
    note "  $arm: rule $rule, skill $skill, hook $hook, MCP $mcp"
  fi
done
for clone in "${CLONES[@]}"; do [[ -d $PROJECTS_DIR/$clone/.git ]] || note "  $clone will be created."; done
[[ ${#SETTING_KEYS[@]} -gt 0 ]] && note "  settings: ${SETTING_KEYS[*]} (the app container restarts twice)"
if $DRY_RUN; then
  for arm in $ARMS; do for task in $TASKS; do for ((i = 1; i <= N; i++)); do echo "$arm $task $i"; done; done; done
  rm -rf "$SECRETS"
  exit 0
fi
ok=""
if ! $ASSUME_YES; then
  tty_read ok "Start? [y/N]" n
  [[ $ok == [yY]* ]] || exit 0
fi

take_lock
# A run that didn't put things back (killed) must be restored first, or this one would record its
# leftovers as the "before" state.
for state in "$EVAL_DIR"/runs/*/.backup/state; do
  [[ -e $state ]] || continue
  stale=$(basename "$(dirname "$(dirname "$state")")")
  [[ $stale == "${RESUME:-}" ]] && continue
  if [[ $(cat "$state") == taken || -s $(dirname "$state")/settings ]]; then
    die "run $stale didn't put things back (killed?): run script/adoption_eval/run_eval.sh --restore $stale first"
  fi
done
check_fixture
RUN_ID=${RESUME:-$(date -u +%Y%m%dT%H%M%SZ)}
RUN_DIR=$EVAL_DIR/runs/$RUN_ID
BACKUP=$RUN_DIR/.backup
mkdir -p "$RUN_DIR/logs" "$EVAL_DIR/reports"
chmod 700 "$RUN_DIR"
note "Run $RUN_ID. If it stops: --resume $RUN_ID; after a hard kill: --restore $RUN_ID first."
if [[ -n $RESUME ]]; then
  restore_run # a killed earlier attempt of this run left its changes: undo them first
  $SETTINGS_CHANGED && restore_settings
  rm -rf "$BACKUP"
fi
BASELINE=$(baseline_json)
backup_paths "${USER_PATHS[@]}"
build_variants
printf '%s\n' "$SECRETS" "$WORK" >"$BACKUP/tmpdirs" # for --restore after a hard kill
[[ $SUITE == q3 ]] || for clone in "${CLONES[@]}"; do prepare_clone "$clone"; done
for clone in "${!CLONE_SHA[@]}"; do echo "$clone ${CLONE_SHA[$clone]}"; done >"$BACKUP/clones"
GUARD_BEFORE=$(guard_state)
SETTINGS_JSON=[]
apply_settings

clones_json=$(for clone in "${!CLONE_SHA[@]}"; do jq -cn --arg k "$clone" --arg v "${CLONE_SHA[$clone]}" '{($k): $v}'; done | jq -cs add)
jq -n --arg id "$RUN_ID" --arg suite "$SUITE" --arg arms "$ARMS" --arg tasks "$TASKS" --argjson n "$N" \
  --argjson turns "$MAX_TURNS" --arg model "${MODEL:-}" --arg claude "${CLAUDE_VERSION:-}" --arg gm "$GM_VERSION" \
  --argjson clones "$clones_json" --argjson baseline "$BASELINE" --argjson settings "${SETTINGS_JSON:-[]}" \
  --arg started "$(date -u +%FT%TZ)" --arg server "$SERVER" --arg database "$EVAL_DATABASE" \
  '{id: $id, suite: $suite, arms: ($arms | split(" ") | map(select(. != ""))), tasks: ($tasks | split(" ") | map(select(. != ""))),
    n: $n, max_turns: $turns, model: $model, claude_version: $claude, graph_mem_version: $gm, clones: $clones,
    baseline: $baseline, settings: $settings, started_at: $started}
    + (if $server == "" then {} else {server: $server, eval_database: $database} end)' >"$RUN_DIR/run.json"

case "$SUITE" in
  q3) run_q3 ;;
  cursor-ide) run_cursor_ide ;;
  *)
    [[ -s $RUN_DIR/cursor-hooks.csv ]] || echo "arm,task,run,fired" >"$RUN_DIR/cursor-hooks.csv"
    run_sessions
    [[ $CURSOR_ARM == K1 ]] && pause "Remove the graph_mem User Rule from Cursor (Settings > Customize > Rules)."
    ;;
esac

auth=$(cat "$RUN_DIR"/logs/*.jsonl 2>/dev/null | jq -r 'select(.type == "system" and .subtype == "init") | .apiKeySource // empty' 2>/dev/null | sort -u | paste -sd, - || true)
jq --arg finished "$(date -u +%FT%TZ)" --arg auth "$auth" --arg cursor "${CURSOR_VERSION:-}" --arg cmodel "$CURSOR_MODEL" \
  '.finished_at = $finished | .auth = $auth | .cursor_version = $cursor | .cursor_model = $cmodel' \
  "$RUN_DIR/run.json" >"$RUN_DIR/run.json.tmp" && mv "$RUN_DIR/run.json.tmp" "$RUN_DIR/run.json"
cleanup
report=$(ruby -E UTF-8:UTF-8 "$REPO/script/adoption_eval/report.rb" "$RUN_DIR")
cp "$report" "$EVAL_DIR/reports/$RUN_ID-report.md"
note "" "Report: $EVAL_DIR/reports/$RUN_ID-report.md (counts only; the logs stay in $RUN_DIR)"
