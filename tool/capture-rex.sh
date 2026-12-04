#!/usr/bin/env bash
# Captures what a real rex server answers, as fixtures for the rex backend
# (rust/crates/host/tests/fixtures/rex/): session.bootstrap, session.view,
# the block methods (pwd, title, process, size, program_status, format,
# blob_read) and event streams. `fake-rex` replays them, so the backend is
# tested against rex's own words, not against what we remember of them.
#
#   tool/capture-rex.sh
#
# It starts its OWN rex server on a throwaway socket in a temp directory and
# never touches the owner's. At exit it stops that server (`rex server stop`
# on the throwaway socket, then a kill of the one PID this script started if
# it is still alive) and removes the directory. It never pkills by name.
#
# The scenes are plain `sh` programs that print the OSC 7501 reports an agent
# prints (state=blocked:kind=permission..., `msg` and `title` in base64, as the
# protocol says), so no agent, account or model is involved. What the agents
# really emit (claude-code, omp, pi, codex) was measured by hand and is
# written down in docs/research/rex/spike.md.
#
# Environment:
#   REX_FIXTURES  output directory (default: rust/crates/host/tests/fixtures/rex
#                 next to this script's repository)
#   REX_BIN       the rex binary (default: rex on PATH)
set -euo pipefail

die() {
  echo "capture-rex: $*" >&2
  exit 1
}

rex_bin=${REX_BIN:-rex}
command -v "$rex_bin" >/dev/null || die "rex is not on PATH (set REX_BIN)"
command -v jq >/dev/null || die "jq is required"

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out=${REX_FIXTURES:-$root/rust/crates/host/tests/fixtures/rex}

S=$(mktemp -d)
sock=unix://$S/s.sock
server_pid=""
events_pids=()

R() { "$rex_bin" -S "$sock" --autostart=false "$@"; }

cleanup() {
  local pid
  for pid in "${events_pids[@]:-}"; do
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  done
  R server stop >/dev/null 2>&1 || true
  if [ -n "$server_pid" ]; then
    # Give it a moment to save and exit; then only that PID, never a pattern.
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$server_pid" 2>/dev/null || break
      sleep 0.2
    done
    kill "$server_pid" 2>/dev/null || true
  fi
  rm -rf "$S"
}
trap cleanup EXIT

echo 'return {}' >"$S/init.lua"
"$rex_bin" server run --listen "$sock" --state-dir "$S/state" --config "$S/init.lua" \
  --restore=false </dev/null >"$S/server.log" 2>&1 &
server_pid=$!
for _ in $(seq 1 50); do
  [ -S "$S/s.sock" ] && break
  sleep 0.1
done
[ -S "$S/s.sock" ] || die "the scratch server did not start: $(cat "$S/server.log")"

# --- the scenes ---------------------------------------------------------------
b64() { printf %s "$1" | base64 -w0; }
esc='\033'   # printf escapes, written into the scene scripts as text
st='\033\\'   # ESC \ : the string terminator
osc() { # osc <pairs>: one OSC 7501 report, as a printf line
  printf '%s\n' "printf '$esc]7501;$1$st'"
}
mkdir -p "$S/scripts" "$S/work"

scene() { # scene <name> <body...>: a script that prints, then keeps the block alive
  local name=$1
  shift
  { printf '%s\n' "$@"; echo 'exec sleep 3600'; } >"$S/scripts/$name.sh"
}

scene idle "$(osc 'state=idle:app=claude-code')"
scene working "$(osc "state=working:app=claude-code:msg=$(b64 'Writing x')")"
scene blocked "$(osc "state=blocked:kind=permission:app=claude-code:msg=$(b64 'run rm -rf dist?')")"
scene tree \
  "$(osc 'state=working:app=claude-code')" \
  "$(osc "id=build:state=working:title=$(b64 build):msg=$(b64 orchestrating)")" \
  "$(osc "id=build/test:state=blocked:kind=permission:title=$(b64 test):msg=$(b64 'run rm -rf dist?')")" \
  "$(osc "id=build/test2:state=done:msg=$(b64 'tests passed')")"
scene done "$(osc 'state=done:app=codex')"
scene error "$(osc "state=error:app=claude-code:msg=$(b64 'tool crashed')")"
scene plain \
  "printf '\\033]0;build log\\007'" \
  "printf '$esc]7;file://somehost$S/work/my%%20dir$st'" \
  "printf 'caf\\303\\251 \\033[31mred\\033[0m \\346\\227\\245\\346\\234\\254\\n'" \
  'i=1; while [ $i -le 400 ]; do printf "line %d \033[1;32mok\033[0m\n" $i; i=$((i+1)); done' \
  "printf '\\033[3;10Hgap\\033[44m      \\033[0m|\\n'"

block() { # block <window-label> <script>
  jq -nc --arg l "$1" --arg d "$S/work" --arg s "$S/scripts/$2.sh" '{
    window_label: $l,
    layout: {block: {flavor: "com.superlogical.terminal.shell",
      options: {shell: "none", command: ["sh", $s], cwd: $d}}}}'
}

# The server-wide stream (--all: block events too) starts first, so the session's
# creation is in it. The CLI prints each event's payload; on the wire it is
# `{"type":"event","seq":N,"payload":<that>}`.
R events --all --json >"$S/events_server.raw" 2>/dev/null &
events_pids+=("$!")
sleep 0.3

windows=()
for name in idle working blocked tree done error plain; do
  windows+=("$(block "$name" "$name")")
done
create=$(printf '%s\n' "${windows[@]}" | jq -sc '{label: "work", initial_windows: .}')
created=$(R api call session.create "$create")
sid=$(jq -r .session_id <<<"$created")
[ -n "$sid" ] && [ "$sid" != null ] || die "session.create answered $created"

# Wait until every scene has reported (the shell starts, prints, then sleeps).
view=$(R api call session.view "{\"session_id\":\"$sid\"}")
mapfile -t blocks < <(jq -r '.windows[] | "\(.label) \(.focused_block_id)"' <<<"$view")
bm() { # bm <block> <method> [args-json]
  R api call block.method "$(jq -nc --arg s "$sid" --arg b "$1" --arg m "$2" --argjson a "${3:-{\}}" \
    '{session_id: $s, block_id: $b, method: $m, args: $a}')"
}
for line in "${blocks[@]}"; do
  bid=${line#* }
  for _ in $(seq 1 50); do
    [ "$(bm "$bid" program_status | jq '.records | length')" -gt 0 ] && break
    [ "${line%% *}" = plain ] && [ "$(bm "$bid" title | jq -r '.title // ""')" = "build log" ] && break
    sleep 0.1
  done
done

# --- fixtures -------------------------------------------------------------------
mkdir -p "$out"
tmp=$S/out
mkdir -p "$tmp"
save() { jq -S . >"$tmp/$1"; } # stable key order: a re-run diffs only what changed

R api call server.version | save server_version.json
R api call session.bootstrap '{"event_scope":"all"}' | save bootstrap.json
R api call session.list | save session_list.json
R api call session.view "{\"session_id\":\"$sid\"}" | save session_view.json
for line in "${blocks[@]}"; do
  name=${line%% *}
  bid=${line#* }
  bm "$bid" program_status | save "program_status_$name.json"
done
plain=$(printf '%s\n' "${blocks[@]}" | awk '$1 == "plain" {print $2}')
for m in pwd title process size; do bm "$plain" "$m" | save "block_$m.json"; done
bm "$plain" format '{"format":"text","trim":true}' | save format_text.json
bm "$plain" format '{"format":"vt","trim":true}' | save format_vt.json
probe=$(bm "$plain" format '{"format":"vt","trim":true,"max_bytes":1}')
jq -S . <<<"$probe" >"$tmp/format_probe.json"
total=$(jq .total <<<"$probe")
fid=$(jq .id <<<"$probe")
bm "$plain" blob_read "{\"id\":$fid,\"offset\":$((total - 300)),\"max_bytes\":4096}" | save blob_read_tail.json

# A live block: what the event stream carries while an agent works.
cat >"$S/scripts/live.sh" <<EOF
sleep 0.5
$(osc "state=working:app=claude-code:msg=$(b64 'Writing x')")
sleep 0.5
$(osc "state=blocked:kind=permission:app=claude-code:msg=$(b64 'approve Write: x')")
sleep 0.5
printf '\\033]0;new title\\007'
printf '$esc]7;file://somehost$S/work/sub$st'
printf '\\007'
sleep 0.5
$(osc "state=done:app=claude-code")
exec sleep 3600
EOF
R api call session.new_window "$(block live live | jq -c --arg s "$sid" '. + {session_id: $s}')" >/dev/null
# a second session comes and goes: session_created / session_destroyed
second=$(R api call session.create '{"label":"second"}' | jq -r .session_id)
sleep 3.5
R api call session.destroy "{\"session_id\":\"$second\"}" >/dev/null 2>&1 || true
sleep 0.5

# --- stop the listeners, strip what is personal, write -----------------------
for pid in "${events_pids[@]}"; do
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true # only the listeners: the server runs on
done
events_pids=()
cp "$S/events_server.raw" "$tmp/events_server.ndjson"

host=$(hostname)
for f in "$tmp"/*; do
  sed -i -e "s#$S#/scratch#g" -e "s#$HOME#/home/u#g" -e "s#\\b$USER\\b#u#g" \
    -e "s#\\b$host\\b#host#g" "$f"
done
rm -f "$out"/*.json "$out"/*.ndjson
cp "$tmp"/* "$out"/
echo "wrote $(ls "$out" | wc -l) files to $out"
echo "Check them for paths, names and anything private before committing."
