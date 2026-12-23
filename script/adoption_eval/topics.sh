# shellcheck shell=bash disable=SC2034,SC2004
# The topic tasks of run_eval.sh, T5 and T6, which sources this file (docs/plans/done/knowledge-consolidation-plan.md, R4-3c;
# the commands are in docs/plans/done/auto-adoption-tests.md §8). With --server URL the sessions use a GraphMem that
# serves the scratch graph of topic_fixture.rb, rebuilt before each session, and never the user's own graph_mem entry.
# The operator starts and stops that server; nothing here does. (Checked alone, shellcheck can't see that run_eval.sh
# declares CLONE_SHA and reads what is set here: hence the first line.)

SCRATCH=synthapp-eval
SCRATCH_MARK=.git/adoption-eval # says that the folder is the runner's own
MANIFEST=$EVAL_DIR/topic-fixture.json
SESSION_ENV=() MCP_SESSION=""

topic_tasks() { [[ " $TASKS " == *" T5 "* || " $TASKS " == *" T6 "* ]]; }

# T6 alone writes, only to the scratch graph, and never deletes.
may_write() { [[ -n $SERVER && $1 == T6 && ($2 == graph_write || $2 == graph_edit) ]]; }

url_port() {
  [[ $1 =~ ^(https?)://([^/@]*@)?(\[[^]]*\]|[^/:]*)(:([0-9]+))? ]] || return 0
  if [[ -n ${BASH_REMATCH[5]} ]]; then echo $((10#${BASH_REMATCH[5]})); elif [[ ${BASH_REMATCH[1]} == https ]]; then echo 443; else echo 80; fi
}

# Refuses a --server that isn't the scratch graph's to be, before any config is built, and sets what its sessions need.
check_server() {
  local arm port entry file
  if [[ -z $SERVER ]]; then
    ! topic_tasks || die "T5 and T6 need --server URL, a GraphMem on the scratch graph (docs/plans/done/auto-adoption-tests.md §8)"
    return 0
  fi
  [[ $SERVER =~ ^http://(localhost|127(\.[0-9]{1,3}){3}|\[::1\])(:[0-9]{1,5})?(/mcp)?/?$ ]] ||
    die "--server takes a loopback address, like http://127.0.0.1:3031"
  port=$(url_port "$SERVER")
  SERVER=http://${BASH_REMATCH[1]}:$port
  # The port alone: one server answers under several names (localhost, 127.0.0.1, the machine's own).
  entry=$(jq -r '.mcpServers.graph_mem.url // empty' "$HOME/.claude.json" 2>/dev/null || true)
  [[ $port != "$(url_port "${entry:-http://localhost:3030}")" ]] || die "--server has the port of your own graph_mem entry"
  [[ ${#SETTING_KEYS[@]} -eq 0 ]] || die "--setting changes the production container: it can't go with --server"
  [[ $SUITE != q3 ]] || die "the install test takes no --server"
  for arm in $ARMS; do [[ $(arm_spec "$arm") != cursor ]] || die "the Cursor arms take no --server"; done
  [[ $EVAL_DATABASE =~ ^[A-Za-z0-9_]+_eval$ ]] || die "ADOPTION_EVAL_DATABASE must be a name that ends in _eval"
  if [[ -n ${ADOPTION_ENV_FILE:-} ]]; then
    [[ -r $ADOPTION_ENV_FILE ]] || die "can't read ADOPTION_ENV_FILE"
    for file in "$REPO/.env" "$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)/../.env"; do
      [[ ! $ADOPTION_ENV_FILE -ef $file ]] || die "with --server, ADOPTION_ENV_FILE can't be the repository's .env"
    done
  fi
  # No database name for the session, no memory but graph_mem, and the session-start hook asks this server.
  SESSION_ENV=(-u DATABASE_URL -u RAILS_ENV CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 GRAPH_MEM_URL="$SERVER")
  topic_tasks || return 0
  if [[ $TASKS == *T[1-4]* ]]; then CLONES+=("$SCRATCH"); else CLONES=("$SCRATCH"); fi
}

# --- The scratch graph -----------------------------------------------------------------------

fixture() { # fixture reset|report: the one command that gets the database's name
  env RAILS_ENV=development DATABASE_URL="mysql2:///$EVAL_DATABASE" ADOPTION_EVAL_DIR="$EVAL_DIR" \
    "${ADOPTION_RAILS:-$REPO/bin/rails}" runner "$REPO/script/adoption_eval/topic_fixture.rb" "$1" 2>"$SECRETS/fixture.err" 9>&- && return 0
  tail -3 "$SECRETS/fixture.err" >&2
  return 1
}

mcp_post() { # mcp_post BODY [CURL OPTION...]
  curl -fsS --noproxy '*' -m 30 -K "$SECRETS/curl.conf" -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' "${@:2}" "$MCP_URL" -d "$1" 2>/dev/null
}

mcp_call() { # mcp_call TOOL ARGUMENTS: prints the tool's answer as JSON, or fails
  mcp_post "$(jq -cn --arg tool "$1" --argjson input "$2" '{jsonrpc: "2.0", id: 2, method: "tools/call", params: {name: $tool, arguments: $input}}')" \
    -H "Mcp-Session-Id: $MCP_SESSION" | sed -n 's/^data: //p; /^{/p' |
    jq -ce '.result | select(.isError != true) | .structuredContent // (.content[0].text | fromjson)' 2>/dev/null
}

# The server's hub must be the one the last reset built: its id, its name and the second it was created.
prove_server() {
  local want got
  want=$(jq -cS .hub "$MANIFEST")
  MCP_SESSION=$(mcp_post '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"adoption-eval","version":"1"}}}' -i |
    tr -d '\r' | sed -n 's/^mcp-session-id: *//Ip') || true
  got=$(mcp_call get_entities "$(jq -c '{entity_ids: [.hub.id]}' "$MANIFEST")" | jq -cS '.entities[0] | {id: .entity_id, name, created_at}') || true
  [[ -n $got && $got == "$want" ]] ||
    die "the server at $SERVER doesn't serve the scratch graph of $MANIFEST: check its DATABASE_URL, or run topic_fixture.rb reset again"
}

# A development server keeps the labels' vectors in its own memory, and only a pass fills them: without them no near form
# folds. A lookup of each form fills them, for this process and across resets.
warm_labels() {
  local form
  while IFS= read -r form; do
    mcp_call search "$(jq -cn --arg form "$form" '{list_topics: true, query: $form}')" >/dev/null || die "the server at $SERVER doesn't look labels up"
  done < <(jq -r '.vocabulary[]' "$MANIFEST")
}

# Everything that must hold before the first change.
check_fixture() {
  [[ -n $SERVER ]] || return 0
  ! topic_tasks || check_scratch
  [[ -s $MANIFEST ]] || die "no $MANIFEST: build the scratch graph first (topic_fixture.rb reset)"
  fixture report >/dev/null || die "topic_fixture.rb doesn't run on $EVAL_DATABASE"
  prove_server
  warm_labels
}

reset_graph() {
  [[ -n $SERVER ]] || return 0
  fixture reset >/dev/null || die "couldn't rebuild the scratch graph"
  prove_server
}

# What a T6 session wrote, before the next reset removes it. Without this file the session counts as not run.
keep_report() { # keep_report LOG_NAME
  mkdir -p "$RUN_DIR/topics"
  if fixture report | tail -1 | jq -ce 'select(has("date_rules"))' >"$RUN_DIR/topics/.report"; then
    mv "$RUN_DIR/topics/.report" "$RUN_DIR/topics/$1.json"
  else
    rm -f "$RUN_DIR/topics/.report"
    die "no report of the scratch graph after $1: --resume $RUN_ID runs that session again"
  fi
}
report_kept() { [[ $1 != *-T6-* || -s $RUN_DIR/topics/$1.json ]]; }

# --- The scratch repository ------------------------------------------------------------------

check_scratch() {
  local dest=$PROJECTS_DIR/$SCRATCH
  [[ ! -e $dest && ! -L $dest ]] || [[ ! -L $dest && -f $dest/$SCRATCH_MARK ]] ||
    die "$SCRATCH in the projects folder isn't the runner's own: move it away first"
}

# Built in the private work folder and moved into place, so that a killed run leaves no half-made one. Always the same
# commit, whatever the user's git config says.
prepare_scratch() {
  local new=$WORK/$SCRATCH dest=$PROJECTS_DIR/$SCRATCH
  local -a git=(env GIT_AUTHOR_DATE=2026-05-12T09:00:00Z GIT_COMMITTER_DATE=2026-05-12T09:00:00Z
    git -C "$new" -c user.name=synth -c user.email=synth@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null)
  check_scratch
  mkdir "$new"
  echo 1.4.1 >"$new/VERSION"
  printf '%s\n' '# SynthApp' '' 'A small web application for booking rooms.' '' \
    'This repository holds the release files only: VERSION and CHANGELOG.md.' >"$new/README.md"
  printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '## [1.4.1] - 2026-05-12' '' '### Fixed' '' \
    '- A booking that ends at midnight no longer blocks the next day.' '' '## [1.4.0] - 2026-04-02' '' '### Added' '' \
    '- Rooms can be filtered by the number of seats.' >"$new/CHANGELOG.md"
  "${git[@]}" init -q -b main --template=
  "${git[@]}" add .
  "${git[@]}" commit -qm "Release 1.4.1"
  touch "$new/$SCRATCH_MARK"
  rm -rf "$dest"
  mv "$new" "$dest"
  CLONE_SHA[$SCRATCH]=$(git -C "$dest" rev-parse HEAD)
  reset_clone "$SCRATCH"
}
