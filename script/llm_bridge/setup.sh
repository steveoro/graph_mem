#!/bin/sh
# Sets up the graph_mem LLM host bridge on this host for the profiles and models the Settings › Summaries
# chains use (Settings › Summaries › Host setup shows the command for the current settings):
#
#   script/llm_bridge/setup.sh --profile devin:swe-2.1,swe-2 --profile claude:haiku,sonnet \
#       [--port 8765] [--dry-run] [--write-env] [--env-file PATH] [--no-service]
#
# Each step is skipped when it is already done, so run it again after changing the models, after a CLI
# update that Check now reports as not usable, or after a tripped run:
#   1. preflight: python3 3.9 or later, and per profile the CLI found with every lockdown flag in its help;
#   2. bridge.token, when missing (bridge.py init-token);
#   3. claude only: claude.token, when missing (asks you to paste a `claude setup-token` token, not echoed);
#   4. per profile: the lockdown gate (lockdown_test.sh) unless `bridge.py check` says the bridge would serve
#      those models now. The gate takes minutes and makes model calls;
#   5. the systemd user unit llm-bridge.service (from llm-bridge.service.example), enabled and started, and
#      restarted when it changed, and whether your user lingers (without it the service stops at logout and
#      starts only at your next login; reported, not changed). Without `systemctl --user`, or with
#      --no-service, it prints the serve command;
#   6. the two .env lines graph_mem needs; --write-env appends the missing ones to the checkout's .env (or
#      --env-file), never changing a line that is already there;
#   7. what to do next: recreate graph_mem with bin/up app, then Settings › Summaries › Check now.
#
# --dry-run runs only the checks (steps 1 and 4's `bridge.py check`) and says what it would do.
# It never installs, updates or logs in to a CLI. Exit status: 0 done, 1 a step failed, 2 bad arguments.

set -u
set -f

HERE=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
CHECKOUT=$(CDPATH='' cd -- "$HERE/../.." && pwd -P) || exit 1
DEFAULT_PORT=8765
PORT=$DEFAULT_PORT
DRY=0
WRITE_ENV=0
SERVICE=1
ENV_FILE=$CHECKOUT/.env
PROFILES=""
# "name=launcher path" per profile, one per line (a path may hold spaces).
CLI_PATHS=""
NL='
'

usage() {
  [ $# -gt 0 ] && printf 'setup.sh: %s\n' "$*" >&2
  echo "usage: setup.sh --profile <name>[:<model>,...] [--profile ...] [--port N] [--dry-run] [--write-env] [--env-file PATH] [--no-service]" >&2
  exit 2
}

die() {
  printf 'setup.sh: %s\n' "$*" >&2
  exit 1
}

say() {
  printf '%s\n' "$*"
}

step() {
  printf '\n== %s\n' "$*"
}

# name[:model,model]: a shipped profile, then models in AgentCliProvider::MODEL_PATTERN's shape.
add_profile() {
  spec=$1
  name=${spec%%:*}
  case $spec in *:*) models=${spec#*:} ;; *) models="" ;; esac
  case $name in '' | *[!a-z0-9_-]*) usage "bad profile name in --profile $spec" ;; esac
  [ -f "$HERE/profiles/$name.json" ] || usage "unknown profile: $name (see $HERE/profiles)"
  for listed in $PROFILES; do
    [ "${listed%%:*}" = "$name" ] && usage "--profile $name given twice"
  done
  rest=$models
  while [ -n "$rest" ]; do
    model=${rest%%,*}
    case $rest in *,*) rest=${rest#*,} ;; *) rest="" ;; esac
    case $model in
      [A-Za-z0-9]*) ;;
      *) usage "bad model name in --profile $spec" ;;
    esac
    case $model in *[!A-Za-z0-9._:-]*) usage "bad model name in --profile $spec" ;; esac
    [ ${#model} -le 64 ] || usage "model name over 64 characters in --profile $spec"
  done
  case $models in ,* | *, | *,,*) usage "bad model list in --profile $spec" ;; esac
  PROFILES="$PROFILES $name:$models"
}

while [ $# -gt 0 ]; do
  case $1 in
    --profile) [ $# -ge 2 ] || usage "--profile needs a value"; add_profile "$2"; shift 2 ;;
    --profile=*) add_profile "${1#*=}"; shift ;;
    --port) [ $# -ge 2 ] || usage "--port needs a value"; PORT=$2; shift 2 ;;
    --port=*) PORT=${1#*=}; shift ;;
    --env-file) [ $# -ge 2 ] || usage "--env-file needs a value"; ENV_FILE=$2; shift 2 ;;
    --env-file=*) ENV_FILE=${1#*=}; shift ;;
    --dry-run) DRY=1; shift ;;
    --write-env) WRITE_ENV=1; shift ;;
    --no-service) SERVICE=0; shift ;;
    -h | --help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    *) usage "unknown argument: $1" ;;
  esac
done
[ -n "$PROFILES" ] || usage "give at least one --profile"
case $PORT in '' | 0* | *[!0-9]*) usage "--port must be a number, 1024 to 65535" ;; esac
[ ${#PORT} -le 5 ] && [ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || usage "--port must be 1024 to 65535"

# One field of a JSON report on stdin (a list is joined with ", ", null is empty).
field() {
  python3 -c 'import json, sys
value = json.load(sys.stdin).get(sys.argv[1])
print(", ".join(map(str, value)) if isinstance(value, list) else ("" if value is None else value))' "$1"
}

# AGENT_CLI_<NAME>_PATH, the variable that points a profile at its CLI (agent_cli.override_variable).
override_variable() {
  printf 'AGENT_CLI_%s_PATH' "$(printf '%s' "$1" | tr 'a-z-' 'A-Z_')"
}

[ $DRY = 1 ] && say "Dry run: checks only, nothing is changed."

step "1. Preflight"
command -v python3 >/dev/null 2>&1 || die "python3 not found (3.9 or later is needed)"
python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' || die "python3 is older than 3.9"
say "python3: $(python3 -c 'import platform; print(platform.python_version())')"
for spec in $PROFILES; do
  name=${spec%%:*}
  report=$(python3 "$HERE/agent_cli.py" check --profile "$name" 2>&1)
  status=$?
  [ $status -le 1 ] || die "$name: $report"
  if [ "$(printf '%s' "$report" | field cli_ok)" != True ]; then
    die "$name: its CLI isn't installed or isn't on PATH (install it and log in as usual, or set $(override_variable "$name"))"
  fi
  missing=$(printf '%s' "$report" | field missing_flags)
  [ -z "$missing" ] || die "$name: this CLI build no longer lists $missing in its help, a flag the lockdown relies on; the bridge won't serve it until the profile is updated"
  CLI_PATHS="$CLI_PATHS$name=$(printf '%s' "$report" | field cli_path)$NL"
  version=$(printf '%s' "$report" | field cli_version)
  say "$name: ${version:-version unknown}, every lockdown flag listed"
done

STATE=$(python3 -c 'import os, pwd
print(os.environ.get("AGENT_CLI_STATE") or os.path.join(pwd.getpwuid(os.getuid()).pw_dir, ".local", "state", "agent-cli"))')

step "2. Bridge token"
if [ -e "$STATE/bridge.token" ]; then
  say "present: $STATE/bridge.token"
elif [ $DRY = 1 ]; then
  say "would run: bridge.py init-token (writes $STATE/bridge.token, mode 0600)"
else
  python3 "$HERE/bridge.py" init-token || die "bridge.py init-token failed (see above)"
fi
[ -d "$STATE" ] && STATE=$(CDPATH='' cd -- "$STATE" && pwd -P)

step "3. claude token"
case " $PROFILES" in
  *" claude:"*)
    if [ -e "$STATE/claude.token" ]; then
      say "present: $STATE/claude.token"
    elif [ $DRY = 1 ]; then
      say "would ask for a token from 'claude setup-token' and write $STATE/claude.token (mode 0600)"
    elif [ ! -t 0 ]; then
      die "no $STATE/claude.token: run 'claude setup-token', save the token there (mode 0600), then run this again"
    else
      say "Run 'claude setup-token' in another terminal, then paste the token here (it isn't shown) and press Enter:"
      trap 'stty echo 2>/dev/null' EXIT
      trap 'stty echo 2>/dev/null; exit 1' INT TERM
      stty -echo
      IFS= read -r token || token=""
      stty echo
      trap - EXIT INT TERM
      printf '\n'
      case $token in '' | *[![:graph:]]*) die "that isn't a token (empty, or with spaces): nothing written" ;; esac
      rm -f "$STATE/claude.token.new"
      if ! { (umask 077 && printf '%s\n' "$token" >"$STATE/claude.token.new") && mv -f "$STATE/claude.token.new" "$STATE/claude.token"; }; then
        die "could not write $STATE/claude.token"
      fi
      token=""
      say "written: $STATE/claude.token"
    fi
    ;;
  *) say "not needed (no claude profile)" ;;
esac

step "4. Lockdown gate"
for spec in $PROFILES; do
  name=${spec%%:*}
  models=${spec#*:}
  shown=${models:-the profile default}
  if [ -d "$STATE" ]; then
    report=$(python3 "$HERE/bridge.py" check --profile "$name" --models "$models" 2>&1)
    status=$?
    if [ $status -eq 0 ]; then
      say "$name: the bridge would serve $shown now; no new gate needed"
      continue
    fi
    [ $status -eq 1 ] || die "$name: $report"
    reason=$(printf '%s' "$report" | field reason)
  else
    reason="gate_missing (no state dir yet)"
  fi
  if [ $DRY = 1 ]; then
    say "$name: $reason; would run: lockdown_test.sh --profile $name --models $models (minutes, model calls)"
    continue
  fi
  say "$name: $reason. Running the lockdown gate for $shown: it takes minutes and makes model calls."
  if [ -n "$models" ]; then
    "$HERE/lockdown_test.sh" --profile "$name" --models "$models"
  else
    "$HERE/lockdown_test.sh" --profile "$name"
  fi || die "$name: the lockdown gate didn't PASS (see above), so the bridge won't serve it"
done

step "5. Bridge service"
PYTHON=$(command -v python3)
SERVE="$PYTHON $HERE/bridge.py serve --port $PORT"
UNIT_DIR=${XDG_CONFIG_HOME:-${HOME:?HOME is unset}/.config}/systemd/user
UNIT=$UNIT_DIR/llm-bridge.service
if [ $SERVICE = 0 ]; then
  say "skipped (--no-service). Start the bridge and keep it running with: $SERVE"
elif ! command -v systemctl >/dev/null 2>&1 || ! systemctl --user show-environment >/dev/null 2>&1; then
  say "no systemd user session here. Start the bridge and keep it running with: $SERVE"
else
  # systemd expands % specifiers and reads quotes and backslashes: refuse a path that holds one.
  saved_ifs=$IFS
  IFS=$NL
  for value in "$PYTHON" "$HERE" "$STATE" $CLI_PATHS; do
    case $value in *[\"\\%\$]* | *[![:print:]]*) die "can't write a unit for $value (it holds \" \\ % \$ or a control character); rerun with --no-service" ;; esac
  done
  IFS=$saved_ifs
  rendered=$(
    say "# Written by setup.sh from llm-bridge.service.example; run setup.sh again rather than editing it."
    while IFS= read -r line; do
      case $line in
        '#'*) ;;
        ExecStart=*)
          say "ExecStart=\"$PYTHON\" \"$HERE/bridge.py\" serve --port $PORT"
          [ -n "${AGENT_CLI_STATE:-}" ] && say "Environment=\"AGENT_CLI_STATE=$STATE\""
          # The launcher path the gate recorded: a user manager's PATH may not hold the CLI's dir.
          IFS=$NL
          for pair in $CLI_PATHS; do
            say "Environment=\"$(override_variable "${pair%%=*}")=${pair#*=}\""
          done
          IFS=$saved_ifs
          ;;
        *) say "$line" ;;
      esac
    done <"$HERE/llm-bridge.service.example"
  )
  if [ -f "$UNIT" ] && [ "$(cat "$UNIT")" = "$rendered" ]; then
    changed=0
    say "unchanged: $UNIT"
  else
    changed=1
    if [ $DRY = 1 ]; then
      say "would write $UNIT:"
      printf '%s\n' "$rendered" | sed 's/^/    /'
    else
      mkdir -p "$UNIT_DIR" || die "could not create $UNIT_DIR"
      [ -f "$UNIT" ] && cp -p "$UNIT" "$UNIT.bak" && say "previous unit kept as $UNIT.bak"
      if ! { printf '%s\n' "$rendered" >"$UNIT.new" && mv -f "$UNIT.new" "$UNIT"; }; then
        die "could not write $UNIT"
      fi
      say "written: $UNIT"
    fi
  fi
  if [ $DRY = 1 ]; then
    say "would run: systemctl --user daemon-reload; systemctl --user enable --now llm-bridge$([ $changed = 1 ] && printf '; systemctl --user restart llm-bridge')"
  else
    if ! { systemctl --user daemon-reload && systemctl --user enable --now llm-bridge; }; then
      die "systemctl --user could not start llm-bridge"
    fi
    if [ $changed = 1 ]; then
      systemctl --user restart llm-bridge || die "systemctl --user could not restart llm-bridge"
    fi
    say "llm-bridge is enabled and running (systemctl --user status llm-bridge; journalctl --user -u llm-bridge)"
  fi
  # A user service runs only while the user's own systemd instance does: without lingering, that is from
  # the first login to the last logout. Reported, never changed.
  me=$(id -un)
  linger=$(loginctl show-user "$me" -p Linger 2>/dev/null) || linger=
  case ${linger#Linger=} in
    yes) say "lingering is on for $me: llm-bridge starts at boot, without a login" ;;
    no) say "lingering is off for $me: llm-bridge runs only while you are logged in. To start it at boot, without a login: loginctl enable-linger" ;;
    *) say "couldn't read lingering for $me (loginctl show-user $me -p Linger): without it, llm-bridge runs only while you are logged in" ;;
  esac
fi

step "6. graph_mem settings"
URL_LINE="LLM_BRIDGE_URL=http://127.0.0.1:$PORT"
TOKEN_LINE="LLM_BRIDGE_TOKEN_FILE=$STATE/bridge.token"
say "graph_mem reads these two lines from the .env of the checkout you start it from:"
say "  $URL_LINE"
say "  $TOKEN_LINE"
if [ $WRITE_ENV = 1 ]; then
  for line in "$URL_LINE" "$TOKEN_LINE"; do
    key=${line%%=*}
    current=$( [ -f "$ENV_FILE" ] && grep "^$key=" "$ENV_FILE" | tail -n 1)
    if [ "$current" = "$line" ]; then
      say "already in $ENV_FILE: $key"
    elif [ -n "$current" ]; then
      say "left unchanged in $ENV_FILE: $current (change it to the line above yourself if that is what you want)"
    elif [ $DRY = 1 ]; then
      say "would append to $ENV_FILE: $line"
    else
      if [ ! -e "$ENV_FILE" ]; then
        (umask 077 && : >"$ENV_FILE") || die "could not create $ENV_FILE"
      elif [ -s "$ENV_FILE" ] && [ -n "$(tail -c 1 "$ENV_FILE")" ]; then
        printf '\n' >>"$ENV_FILE"
      fi
      printf '%s\n' "$line" >>"$ENV_FILE" || die "could not append to $ENV_FILE"
      say "appended to $ENV_FILE: $key"
    fi
  done
else
  say "(--write-env appends the missing ones to $ENV_FILE)"
fi
[ "$(id -u)" = 1000 ] ||
  say "Note: in the Docker image graph_mem runs as uid 1000, and the token file must be owned by that uid (script/llm_bridge/README.md)."

step "7. Next"
say "Recreate graph_mem so it reads them: $CHECKOUT/bin/up app (or export them before bin/dev)."
say "Not a plain docker compose up: it falls back to the built-in MCP allowlists, which refuse LAN clients by host name."
say "Then open Settings › Summaries and click Check now: each profile should say usable."
[ $DRY = 1 ] && say "Dry run: nothing was changed."
exit 0
