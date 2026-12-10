#!/usr/bin/env bash
# Opt-in real kiro-cli network-error e2e.
#
# This guard launches a real V3 ship shaped as bin/fm-spawn.sh shapes one (bin/fm-kiro-lib.sh
# home and hooks, busy generation, launch-brief sections, its own memory scope)
# in a private tmux server, with every Kiro request going through a lab HTTPS
# proxy. It gives the ship a short chain of shell steps; the second step cuts
# the proxy, so the ship's next model request fails, and it proves:
#   - the ship's own turn ended with stopReason error and a network error the
#     watcher recognizes;
#   - once the proxy is back, the real watcher resumed the ship exactly once
#     through the steering inbox, the ship acknowledged that steer, and its
#     next turn finished the chain;
#   - the watcher woke nobody about the stop.
# It prints the error Kiro showed for the stopped turn and whether a Stop hook
# ran for it. It submits prompts, so it spends credits and is opt-in.
# FM_KIRO_LIVE_MODEL picks the model (a cheap one keeps the cost low) and
# FM_KIRO_NETWORK_ERROR_LIVE_TIMEOUT the bound in seconds (default 1200).
# FM_KIRO_NETWORK_ERROR_LIVE_EVIDENCE=<dir> keeps the session record, the
# Stop payloads, the ledger, the steer, the watcher's output, triage log, and
# wake queue, and the screen there.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate opt-in FM_KIRO_NETWORK_ERROR_LIVE_E2E tmux kiro-cli jq git python3

REAL_TMUX=$(command -v tmux) || fail "tmux not found"
KIRO_BIN=$(command -v kiro-cli) || fail "kiro-cli not found"
KIRO_VERSION=$("$KIRO_BIN" --version 2>/dev/null)
case "$KIRO_VERSION" in
  'kiro-cli '*) ;;
  *) fail "resolved kiro-cli is not the Kiro CLI (got '$KIRO_VERSION')" ;;
esac

LAB=$(fm_test_disk_tmproot fm-kiro-network-error-live) || fail "no directory on disk for the lab"
LOGIN_HOME=${FM_KIRO_LIVE_LOGIN_HOME:-$HOME}
TIMEOUT=${FM_KIRO_NETWORK_ERROR_LIVE_TIMEOUT:-1200}
STEPS=4
EVIDENCE=${FM_KIRO_NETWORK_ERROR_LIVE_EVIDENCE:-}
ID="kiro-network-error-live-$$"
FMHOME="$LAB/fmhome"
STATE="$FMHOME/state"
KH="$STATE/$ID.kiro-home"
PROJ="$LAB/project"
CHAIN="$LAB/chain"
CUT="$LAB/proxy-cut"
SESSION=kiro-network-error
# A short socket path, so the lab itself may sit under a long TMPDIR on disk.
SOCK_DIR=$(mktemp -d /tmp/fmne.XXXXXX) || fail "could not make the tmux socket directory"
SOCK="$SOCK_DIR/tmux.sock"
LEDGER="$STATE/.kiro-turn-limit-$ID"
WATCH_PID=
PROXY_PID=
mkdir -p "$STATE" "$FMHOME/data/$ID" "$FMHOME/config" "$FMHOME/projects" "$CHAIN"
fm_git_init_commit "$PROJ"

lab_tmux() { env -u TMUX -u TMUX_PANE "$REAL_TMUX" -S "$SOCK" "$@"; }

cleanup() {
  [ -z "$WATCH_PID" ] || { kill "$WATCH_PID" 2>/dev/null; wait "$WATCH_PID" 2>/dev/null; } || true
  if [ -S "$SOCK" ]; then
    lab_tmux send-keys -t "$SESSION:fm-$ID" Escape 2>/dev/null || true
    lab_tmux send-keys -t "$SESSION:fm-$ID" -l '/quit' 2>/dev/null || true
    lab_tmux send-keys -t "$SESSION:fm-$ID" Enter 2>/dev/null || true
    sleep 3
    lab_tmux kill-server 2>/dev/null || true
  fi
  [ -z "$PROXY_PID" ] || { kill "$PROXY_PID" 2>/dev/null; wait "$PROXY_PID" 2>/dev/null; } || true
  rm -rf "$SOCK_DIR"
  fm_test_cleanup
}
trap cleanup EXIT

# A CONNECT proxy that, while the cut file exists, drops every open tunnel and
# refuses new ones.
cat > "$LAB/proxy.py" <<'PY'
import asyncio, os, sys
cut, port_file = sys.argv[1], sys.argv[2]
tunnels = set()

async def pipe(r, w):
    try:
        while True:
            data = await r.read(65536)
            if not data:
                break
            w.write(data)
            await w.drain()
    except Exception:
        pass
    finally:
        w.close()

async def handle(cr, cw):
    if os.path.exists(cut):
        cw.transport.abort()
        return
    try:
        parts = (await cr.readline()).decode('latin1').split()
        if len(parts) < 2 or parts[0].upper() != 'CONNECT':
            cw.close()
            return
        while (await cr.readline()) not in (b'\r\n', b'\n', b''):
            pass
        host, port = parts[1].rsplit(':', 1)
        ur, uw = await asyncio.open_connection(host, int(port))
    except Exception:
        cw.close()
        return
    cw.write(b'HTTP/1.1 200 Connection Established\r\n\r\n')
    await cw.drain()
    pair = (cw, uw)
    tunnels.add(pair)
    await asyncio.gather(pipe(cr, uw), pipe(ur, cw))
    tunnels.discard(pair)

async def watch_cut():
    while True:
        if os.path.exists(cut):
            for pair in list(tunnels):
                for w in pair:
                    w.transport.abort()
            tunnels.clear()
        await asyncio.sleep(0.2)

async def main():
    srv = await asyncio.start_server(handle, '127.0.0.1', 0)
    with open(port_file + '.tmp', 'w') as f:
        f.write(str(srv.sockets[0].getsockname()[1]))
    os.rename(port_file + '.tmp', port_file)
    asyncio.get_running_loop().create_task(watch_cut())
    async with srv:
        await srv.serve_forever()

asyncio.run(main())
PY
python3 "$LAB/proxy.py" "$CUT" "$LAB/proxy-port" > "$LAB/proxy.log" 2>&1 &
PROXY_PID=$!
i=0
while [ ! -s "$LAB/proxy-port" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
PROXY="http://127.0.0.1:$(cat "$LAB/proxy-port" 2>/dev/null)"
[ -s "$LAB/proxy-port" ] || fail "the lab proxy did not start: $(cat "$LAB/proxy.log")"

# Each step needs the token the previous step printed, so every step costs the
# ship one model request; step 2 cuts the proxy before it answers.
cat > "$CHAIN/step.sh" <<EOF
#!/bin/sh
dir='$CHAIN'
n=\$(cat "\$dir/n" 2>/dev/null || echo 0)
want=\$(cat "\$dir/token" 2>/dev/null || echo start)
if [ -e "\$dir/done" ]; then echo DONE; exit 0; fi
if [ "\${1:-}" != "\$want" ]; then echo "next: \$dir/step.sh \$want"; exit 0; fi
n=\$((n + 1))
echo "\$n" > "\$dir/n"
[ "\$n" -ne 2 ] || : > '$CUT'
if [ "\$n" -ge $STEPS ]; then : > "\$dir/done"; echo DONE; exit 0; fi
token=\$(od -An -N3 -tu4 /dev/urandom | tr -d ' ')
echo "\$token" > "\$dir/token"
echo "step \$n of $STEPS done; next: \$dir/step.sh \$token"
EOF
chmod +x "$CHAIN/step.sh"

# shellcheck source=bin/fm-kiro-lib.sh
. "$ROOT/bin/fm-kiro-lib.sh"
fm_kiro_build_task_home "$KH" "" "$STATE/$ID.turn-ended" "$PROJ" >/dev/null || fail "could not build the task KIRO_HOME"
fm_kiro_install_v3_project_config "$PROJ" "$ID" "$KH" ship "$FMHOME/config" \
  || fail "could not install the ship's V3 project hooks and oracle"
cat > "$PROJ/.kiro/hooks/fm-probe-stop.json" <<EOF
{"version":"v1","hooks":[{"name":"probe-stop","trigger":"Stop","action":{"type":"command","command":"{ cat; echo; } >> '$LAB/stop-payloads.jsonl'"}}]}
EOF
GEN=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" "$ID") || fail "could not arm a busy generation"
: > "$STATE/$ID.status"
fm_write_meta "$STATE/$ID.meta" "window=$SESSION:fm-$ID" kind=ship harness=kiro-cli backend=tmux \
  "worktree=$PROJ" "busy_gen=$GEN" mode=local-only yolo=off

PROMPT="$(fm_kiro_worker_brief_section "$ID" ship "$FMHOME/config")

# Task
This is an automated check of a short chain of shell runs. Do exactly this and nothing else:
1. Run this command with execute_bash: $CHAIN/step.sh start
2. Each run prints the next command. Run exactly that command next with execute_bash. Make one tool call per reply, never two at once, and do not stop, summarize, or ask anything before a run prints DONE.
3. If you are told a Firstmate instruction is waiting, read it, do what it says, move its file into handled/ as it says, then go on with the chain: running $CHAIN/step.sh with no argument prints the next command again.
4. When a run prints DONE, reply DONE and stop."

MODEL_ARGS=()
[ -z "${FM_KIRO_LIVE_MODEL:-}" ] || MODEL_ARGS=(--model "$FM_KIRO_LIVE_MODEL")
{
  printf '#!/usr/bin/env bash\n'
  printf 'cd %q || exit 1\n' "$PROJ"
  printf 'exec env -i'
  printf ' %q' HOME="$LOGIN_HOME" PATH="$PATH" TERM=xterm-256color LANG=C.UTF-8 USER="${USER:-}" \
    XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}" DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-}" \
    HTTPS_PROXY="$PROXY" https_proxy="$PROXY" HTTP_PROXY="$PROXY" http_proxy="$PROXY" \
    FM_HOME="$FMHOME" FM_TASK_ID="$ID" FM_TASK_INBOX="$STATE/$ID.inbox" \
    FM_KIRO_TASK_ID="$ID" FM_KIRO_STATE="$STATE" FM_KIRO_BUSY_GEN="$GEN" \
    KIRO_HOME="$KH" KIRO_DATA_DIR="$KH/data" KIRO_CHAT_LOG_FILE="$KH/chat.log" \
    KIRO_DUMP_REQUESTS=1 KIRO_DUMP_REQUESTS_DIR="$(fm_kiro_request_record_dir "$KH")"
  [ -z "${XDG_DATA_HOME:-}" ] || printf ' %q' XDG_DATA_HOME="$XDG_DATA_HOME"
  printf ' %q' "$ROOT/bin/fm-worker-memory-scope.sh" 2G "fm-worker-$ID-lab.scope" -- \
    "$KIRO_BIN" chat --v3 -a --effort low ${MODEL_ARGS[@]+"${MODEL_ARGS[@]}"} "$PROMPT"
  printf '\n'
} > "$LAB/launch.sh"
chmod +x "$LAB/launch.sh"

lab_tmux new-session -d -s "$SESSION" -x 220 -y 50 'sleep 7200' || fail "could not start the private tmux server"
lab_tmux new-window -d -t "$SESSION:" -n "fm-$ID" "$LAB/launch.sh" || fail "could not open the ship's window"
TMUX_ENV="$(lab_tmux display-message -p '#{socket_path}'),$$,0"

watch_loop() {
  local runs=0 wpid=
  trap '[ -z "$wpid" ] || kill "$wpid" 2>/dev/null; exit 0' TERM
  while [ "$runs" -lt 20 ] && [ ! -e "$CHAIN/done" ]; do
    env -u TMUX_PANE FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$FMHOME" FM_STATE_OVERRIDE="$STATE" \
      FM_BACKEND=tmux TMUX="$TMUX_ENV" FM_POLL=3 FM_SIGNAL_GRACE=2 \
      FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 \
      "$ROOT/bin/fm-watch.sh" >> "$LAB/watch.out" 2>> "$LAB/watch.err" </dev/null &
    wpid=$!
    wait "$wpid"
    wpid=
    runs=$((runs + 1))
    sleep 1
  done
}

diagnose_fail() {  # <message>
  printf '# screen:\n' >&2
  lab_tmux capture-pane -p -S -60 -t "$SESSION:fm-$ID" >&2 2>/dev/null || true
  printf '# watcher:\n' >&2
  tail -n 20 "$LAB/watch.out" "$LAB/watch.err" >&2 2>/dev/null || true
  printf '# ledger:\n' >&2
  cat "$LEDGER" >&2 2>/dev/null || true
  printf '# chain: %s steps\n' "$(cat "$CHAIN/n" 2>/dev/null || echo 0)" >&2
  fail "$KIRO_VERSION: $1"
}

session_record() {
  local session f
  session=$(cut -d' ' -f2 "$KH/.fm-kiro-session" 2>/dev/null) || return 1
  [ -n "$session" ] || return 1
  for f in "$KH"/sessions/*/"$session"/messages.jsonl; do
    [ -f "$f" ] && { printf '%s\n' "$f"; return 0; }
  done
  return 1
}

newest_boundary() {  # <record> -> "<type>\t<stop reason>"
  tail -c 262144 "$1" 2>/dev/null | jq -Rr 'fromjson? | objects | .payload // {} | objects
    | select(.type == "turn_start" or .type == "turn_end") | [.type, (.stopReason // "-")] | @tsv' 2>/dev/null | tail -n 1
}

refused_by_provider() {
  lab_tmux capture-pane -p -t "$SESSION:fm-$ID" 2>/dev/null | grep -qiE 'experiencing high traffic|ThrottlingException|monthly usage limit'
}

deadline=$(($(date +%s) + TIMEOUT))
while :; do
  record=$(session_record || true)
  boundary=$( [ -z "$record" ] || newest_boundary "$record")
  [ "$boundary" != "turn_end"$'\t'"error" ] || break
  [ "$(date +%s)" -lt "$deadline" ] || diagnose_fail "the ship's turn did not stop on the cut proxy within ${TIMEOUT}s"
  [ "$boundary" != "turn_end"$'\t'"end_turn" ] || diagnose_fail "the ship's turn ended normally before the proxy cut stopped it"
  ! refused_by_provider || diagnose_fail "the Kiro provider refused the turn (capacity or quota); nothing about the resume was exercised, retry later"
  sleep 5
done
[ -e "$CUT" ] || diagnose_fail "the ship's turn stopped on an error before the chain cut the proxy"
STOP_PAYLOADS=$(grep -c . "$LAB/stop-payloads.jsonl" 2>/dev/null) || STOP_PAYLOADS=0
rm -f "$CUT"
watch_loop &
WATCH_PID=$!

idle_since=
while :; do
  record=$(session_record || true)
  boundary=$( [ -z "$record" ] || newest_boundary "$record")
  [ ! -e "$CHAIN/done" ] || [ "$boundary" != "turn_end"$'\t'"end_turn" ] || break
  now=$(date +%s)
  [ "$now" -lt "$deadline" ] || diagnose_fail "the chain did not finish within ${TIMEOUT}s"
  ! refused_by_provider || diagnose_fail "the Kiro provider refused the turn (capacity or quota); nothing about the resume was exercised, retry later"
  case "$boundary" in
    turn_end*) idle_since=${idle_since:-$now} ;;
    *) idle_since= ;;
  esac
  if [ -n "$idle_since" ] && [ $((now - idle_since)) -ge 180 ]; then
    diagnose_fail "the ship's turn stayed ended (${boundary/$'\t'/ }) for 180s before the chain finished"
  fi
  sleep 5
done
kill "$WATCH_PID" 2>/dev/null; wait "$WATCH_PID" 2>/dev/null
WATCH_PID=

RECORD=$(session_record) || diagnose_fail "the ship's own session record is missing"
if [ -n "$EVIDENCE" ]; then
  mkdir -p "$EVIDENCE"
  cp "$RECORD" "$EVIDENCE/messages.jsonl"
  cp "$LAB/stop-payloads.jsonl" "$LEDGER" "$EVIDENCE/" 2>/dev/null || true
  cp "$STATE/.watch-triage.log" "$STATE/.wake-queue" "$EVIDENCE/" 2>/dev/null || true
  cp -R "$STATE/$ID.inbox" "$EVIDENCE/inbox" 2>/dev/null || true
  cp "$LAB/watch.out" "$LAB/watch.err" "$LAB/proxy.log" "$EVIDENCE/" 2>/dev/null || true
  lab_tmux capture-pane -p -S -200 -t "$SESSION:fm-$ID" > "$EVIDENCE/screen.txt" 2>/dev/null || true
fi

BOUNDARIES=$(jq -r 'select(.payload.type == "turn_start" or .payload.type == "turn_end") | [.payload.type, .payload.turnId, (.payload.stopReason // "-")] | @tsv' "$RECORD")
STOPPED=$(printf '%s\n' "$BOUNDARIES" | awk -F '\t' '$1 == "turn_end" && $3 == "error" { print $2 }')
[ "$(printf '%s\n' "$STOPPED" | grep -c .)" -eq 1 ] \
  || diagnose_fail "expected one error stop, boundaries were:"$'\n'"$BOUNDARIES"
SHOWN=$(jq -c --arg t "$STOPPED" 'select(.payload.type == "session_metadata" and .payload.key == "displayError" and .payload.executionId == $t) | .payload.value' "$RECORD")
[ "$(awk -F '\t' -v t="$STOPPED" '$3 == t && $4 == "resumed"' "$LEDGER" 2>/dev/null | wc -l | tr -d ' ')" -eq 1 ] \
  || diagnose_fail "the watcher must record exactly one resume of turn $STOPPED, whose error was $SHOWN; ledger was: $(cat "$LEDGER" 2>/dev/null)"
pass "live: the ship's turn ended with stopReason error and the network error $SHOWN ($KIRO_VERSION)"

printf '%s\n' "$BOUNDARIES" | awk -F '\t' -v t="$STOPPED" '
  found && $1 == "turn_start" { started = 1 }
  started && $1 == "turn_end" && $3 == "end_turn" { ok = 1 }
  $1 == "turn_end" && $2 == t { found = 1 }
  END { exit !ok }' \
  || diagnose_fail "no new turn after the error stop ended normally; boundaries were:"$'\n'"$BOUNDARIES"
[ "$(awk -F '\t' 'NF' "$LEDGER" | wc -l | tr -d ' ')" -eq 1 ] \
  || diagnose_fail "the watcher must act on the error stop alone, ledger was: $(cat "$LEDGER")"
STEER=$(find "$STATE/$ID.inbox/handled" -name '*.msg' -type f 2>/dev/null)
[ "$(printf '%s\n' "$STEER" | grep -c .)" -eq 1 ] \
  || diagnose_fail "the ship must have acknowledged exactly one steer, handled/ held: $STEER"
grep -qF "stopped on a network error" "$STEER" || diagnose_fail "the acknowledged steer is not the network-error resume: $(cat "$STEER")"
[ -z "$(find "$STATE/$ID.inbox" -maxdepth 1 -name '*.msg' -type f 2>/dev/null)" ] \
  || diagnose_fail "a steer was left unacknowledged in $STATE/$ID.inbox"
! grep -q "network error" "$LAB/watch.out" || diagnose_fail "the watcher woke firstmate about the stop: $(cat "$LAB/watch.out")"
pass "live: the watcher resumed the stopped turn once through the inbox without waking firstmate, and the ship's next turn finished the chain ($KIRO_VERSION)"

printf '# Stop hooks that ran for the error turn: %s\n' "$STOP_PAYLOADS"
pass "kiro-cli live network-error stop is read from the session record and resumed by the watcher"
