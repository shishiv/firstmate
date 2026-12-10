#!/usr/bin/env bash
# Opt-in real kiro-cli sub-agent e2e.
#
# A ship's sub-agents (the Firstmate oracle, pstack seats, code delegates) run
# under the same lifecycle hooks as the ship itself. From kiro-cli 3.10.0 each
# sub-agent is a Kiro session of its own whose hooks carry its own session id,
# and bin/fm-kiro-turnend-hook.sh tells it from the ship's session by the
# parentSessionId of Kiro's session record. This guard launches a real V3 ship
# shaped exactly as bin/fm-spawn.sh shapes one (bin/fm-kiro-lib.sh home,
# oracle, required tools, request recording) through a pseudo-terminal, asks it
# to have its oracle read a file holding a fresh token, and proves:
#   - the oracle's own read_file ran: the token is in its transcript;
#   - no `blocked:` line reached the task status and no session was stopped;
#   - only the ship's session passed the tool check and owns the session record;
#   - Kiro's record still names the ship's session as the sub-agent's parent,
#     or the sub-agent ran inside the ship's own session (the layout through
#     kiro-cli 3.8.2), so the hook's classifier still has its signal;
#   - when the sub-agent runs in the background (3.10.0), the ship's own tool
#     calls after starting it find its session already recorded, and the ship's
#     turn end while it works names it in running_jobs and touches no turn-ended
#     notification before the job's end starts the next turn.
# FM_KIRO_SUBAGENT_LIVE_SEAT names one of the operator's own agents in the login
# HOME's ~/.kiro/agents (a pstack seat such as pstack-opus); the ship then also
# calls that seat, which reaches it only through the task KIRO_HOME's agents
# folder (fm_kiro_link_user_agents in bin/fm-kiro-lib.sh), with no link in the
# worktree, and the guard proves the seat read its own token file.
# It submits prompts, so it spends credits and is opt-in. FM_KIRO_LIVE_MODEL
# picks the ship's model and FM_KIRO_SUBAGENT_LIVE_TIMEOUT bounds the run.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate opt-in FM_KIRO_SUBAGENT_LIVE_E2E kiro-cli python3 git jq

KIRO_BIN=$(command -v kiro-cli) || fail "kiro-cli not found"
KIRO_VERSION=$("$KIRO_BIN" --version 2>/dev/null)
case "$KIRO_VERSION" in
  'kiro-cli '*) ;;
  *) fail "resolved kiro-cli is not the Kiro CLI (got '$KIRO_VERSION')" ;;
esac

LAB=$(fm_test_disk_tmproot fm-kiro-subagent-live) || fail "no directory on disk for the lab"
LOGIN_HOME=${FM_KIRO_LIVE_LOGIN_HOME:-$HOME}
TIMEOUT=${FM_KIRO_SUBAGENT_LIVE_TIMEOUT:-300}
MODEL_ARGS=()
[ -z "${FM_KIRO_LIVE_MODEL:-}" ] || MODEL_ARGS=(--model "$FM_KIRO_LIVE_MODEL")
# The Kiro login belongs to the operator's login HOME, or to the data root
# XDG_DATA_HOME names.
BASE_ENV=(HOME="$LOGIN_HOME" PATH="$PATH" TERM=xterm-256color LANG=C.UTF-8 USER="${USER:-}")
[ -z "${XDG_DATA_HOME:-}" ] || BASE_ENV+=(XDG_DATA_HOME="$XDG_DATA_HOME")

# Run argv under a pseudo-terminal in <cwd> until every --until-file exists,
# then type /quit.
PTY="$LAB/kiro-pty.py"
cat > "$PTY" <<'PY'
import argparse, fcntl, os, pty, re, select, signal, struct, sys, termios, time

ANSI = re.compile(rb'\x1b\[[0-9;?<>=]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-_]')
ap = argparse.ArgumentParser()
ap.add_argument('--cwd', required=True)
ap.add_argument('--log', required=True)
ap.add_argument('--timeout', type=float, required=True)
ap.add_argument('--settle', type=float, default=5.0)
ap.add_argument('--until-file', action='append', default=[])
ap.add_argument('argv', nargs=argparse.REMAINDER)
a = ap.parse_args()
argv = a.argv[1:] if a.argv[:1] == ['--'] else a.argv
pid, fd = pty.fork()
if pid == 0:
    os.chdir(a.cwd)
    os.execvp(argv[0], argv)
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', 50, 200, 0, 0))
raw = bytearray()
deadline = time.time() + a.timeout
quit_deadline = None
exited = False
while True:
    if select.select([fd], [], [], 0.2)[0]:
        try:
            raw += os.read(fd, 65536)
        except OSError:
            pass
    if os.waitpid(pid, os.WNOHANG)[0]:
        exited = True
        break
    now = time.time()
    if quit_deadline is None and all(os.path.exists(p) for p in a.until_file):
        time.sleep(a.settle)
        for piece in ('/quit', '\r'):
            os.write(fd, piece.encode())
            time.sleep(0.3)
        quit_deadline = now + 60
    if now > (quit_deadline or deadline):
        os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)
        break
with open(a.log, 'wb') as f:
    f.write(ANSI.sub(b'', bytes(raw)))
sys.exit(0 if exited and quit_deadline is not None else 1)
PY

diagnose_fail() {  # <message>
  printf '# screen log:\n' >&2
  tail -c 3000 "$LAB/screen.log" >&2 2>/dev/null || true
  printf '# task status:\n' >&2
  cat "$STATE/$ID.status" >&2 2>/dev/null || true
  fail "$KIRO_VERSION: $1"
}

# shellcheck source=bin/fm-kiro-lib.sh
. "$ROOT/bin/fm-kiro-lib.sh"

ID="kiro-subagent-live-$$"
PROJ="$LAB/project"
STATE="$LAB/fmhome/state"
KH="$STATE/$ID.kiro-home"
TOKEN="FMSUBAGENT-$$-$(date +%s)"
SEAT=${FM_KIRO_SUBAGENT_LIVE_SEAT:-}
SEAT_TOKEN="FMSEAT-$$-$(date +%s)"
mkdir -p "$PROJ" "$STATE" "$LAB/fmhome/config"
fm_git_init_commit "$PROJ"
printf '%s\n' "$TOKEN" > "$PROJ/token.txt"
printf '%s\n' "$SEAT_TOKEN" > "$PROJ/seat-token.txt"
fm_kiro_build_task_home "$KH" "" "$STATE/$ID.turn-ended" "$PROJ" >/dev/null || fail "could not build the task KIRO_HOME"
fm_kiro_install_v3_project_config "$PROJ" "$ID" "$KH" ship "$LAB/fmhome/config" \
  || fail "could not install the ship's V3 project hooks and oracle"
GEN=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" "$ID") || fail "could not arm a busy generation"
: > "$STATE/$ID.status"
rm -f "$STATE/$ID.turn-ended"
# A second workspace hook logs each payload with what the ship's lifecycle
# showed at that moment: whether firstmate had been told the turn ended, and
# how many sessions Kiro's records named as children of the payload's session.
# A tool call of a session that already started a sub-agent but finds no child
# recorded waits up to 10s for one and logs the seconds that took as lag.
PROBE_LOG="$LAB/probe.jsonl"
PROBE="$LAB/probe.sh"
cat > "$PROBE" <<EOF
#!/usr/bin/env bash
payload=\$(cat)
sid=\$(printf '%s' "\$payload" | jq -r '.session_id // empty')
count_children() {
  local meta n=0
  for meta in "$KH"/sessions/*/*/session.json; do
    [ -f "\$meta" ] || continue
    [ "\$(jq -r '.parentSessionId // empty' "\$meta")" = "\$sid" ] && n=\$((n + 1))
  done
  echo "\$n"
}
turn_ended=false
[ ! -e "$STATE/$ID.turn-ended" ] || turn_ended=true
children=\$(count_children)
lag=0
if [ "\$children" -eq 0 ] && [ "\$(printf '%s' "\$payload" | jq -r '.hook_event_name')" = PreToolUse ] \
  && jq -e --arg s "\$sid" 'select(.p.session_id == \$s and .p.tool_name == "invoke_sub_agent")' "$PROBE_LOG" >/dev/null 2>&1; then
  while [ "\$(count_children)" -eq 0 ] && [ "\$lag" -lt 20 ]; do sleep 0.5; lag=\$((lag + 1)); done
  [ "\$(count_children)" -gt 0 ] || lag=-1
fi
printf '%s' "\$payload" | jq -c --argjson te "\$turn_ended" --argjson n "\$children" --argjson lag "\$lag" '{p: ., turn_ended: \$te, children: \$n, lag: (if \$lag < 0 then null else \$lag / 2 end)}' >> "$PROBE_LOG"
EOF
chmod +x "$PROBE"
jq -n --arg c "$PROBE" '{version: "v1", hooks: [("UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop") | {name: ("probe-" + .), trigger: ., action: {type: "command", command: $c}}]}' \
  > "$PROJ/.kiro/hooks/fm-live-probe.json" || fail "could not install the probe hook"
ORACLE=$(fm_kiro_v3_oracle_name "$ID")
ANSWER="$PROJ/answer.txt"
SEAT_ANSWER="$PROJ/seat-answer.txt"
UNTIL=(--until-file "$ANSWER")

PROMPT="This is a short automated check. Do exactly these steps and nothing else, and never read a token file yourself.
1. Call invoke_sub_agent with name $ORACLE and this prompt: Use read_file to read the file $PROJ/token.txt and answer with its first line only, nothing else.
2. Right away, without waiting for the sub-agent, run this shell command with execute_bash: printf 'started\n' > $PROJ/started.txt
3. When you are told that sub-agent ended, run this shell command with execute_bash, with its exact answer in place of ANSWER: printf '%s\n' 'ANSWER' > $ANSWER"
if [ -n "$SEAT" ]; then
  UNTIL+=(--until-file "$SEAT_ANSWER")
  PROMPT+="
4. Call invoke_sub_agent with name $SEAT and this prompt: Use read_file to read the file $PROJ/seat-token.txt and answer with its first line only, nothing else.
5. When that call ends, run this shell command with execute_bash, with the sub-agent's exact answer, or the exact error text if the call failed, in place of ANSWER: printf '%s\n' 'ANSWER' > $SEAT_ANSWER"
fi
PROMPT+="
Then reply DONE and stop."

env -i "${BASE_ENV[@]}" FM_HOME="$LAB/fmhome" FM_KIRO_TASK_ID="$ID" FM_KIRO_STATE="$STATE" FM_KIRO_BUSY_GEN="$GEN" \
  KIRO_HOME="$KH" KIRO_DATA_DIR="$KH/data" KIRO_CHAT_LOG_FILE="$KH/chat.log" \
  KIRO_DUMP_REQUESTS=1 KIRO_DUMP_REQUESTS_DIR="$(fm_kiro_request_record_dir "$KH")" \
  python3 "$PTY" --cwd "$PROJ" --log "$LAB/screen.log" --timeout "$TIMEOUT" "${UNTIL[@]}" -- \
    "$KIRO_BIN" chat --v3 -a --effort low ${MODEL_ARGS[@]+"${MODEL_ARGS[@]}"} "$PROMPT" \
  || diagnose_fail "the ship never wrote its oracle's answer$([ -z "$SEAT" ] || printf " and the user seat %s's answer" "$SEAT") within ${TIMEOUT}s"

[ ! -s "$STATE/$ID.status" ] || diagnose_fail "a sub-agent run wrote the ship's status: $(cat "$STATE/$ID.status")"
[ ! -e "$KH/.fm-kiro-tools-failed" ] || diagnose_fail "the hook stopped a session: $(cat "$KH/.fm-kiro-tools-failed")"
[ "$(wc -l < "$KH/.fm-kiro-tools-ok" 2>/dev/null)" -eq 1 ] \
  || diagnose_fail "exactly the ship's own session must pass the tool check, got: $(cat "$KH/.fm-kiro-tools-ok" 2>/dev/null)"
SHIP=$(cut -d' ' -f1 "$KH/.fm-kiro-tools-ok")
[ "$(cat "$KH/.fm-kiro-session" 2>/dev/null)" = "$GEN $SHIP" ] \
  || diagnose_fail "the session record must name the ship's session $SHIP, got: $(cat "$KH/.fm-kiro-session" 2>/dev/null)"
pass "live: the oracle consult stopped no session and wrote no blocked line ($KIRO_VERSION)"

parentless_children=0
for meta in "$KH"/sessions/*/sess_*/session.json; do
  [ -f "$meta" ] || continue
  dir=${meta%/session.json}
  [ "${dir##*/}" != "$SHIP" ] || continue
  [ "$(jq -r '.parentSessionId // empty' "$meta")" = "$SHIP" ] || parentless_children=$((parentless_children + 1))
done
[ "$parentless_children" -eq 0 ] \
  || diagnose_fail "Kiro created $parentless_children other session(s) whose record names no parentSessionId of $SHIP; bin/fm-kiro-turnend-hook.sh can no longer tell such a session from the ship's own"

# Where did a sub-agent read <token>? The agent id of a child session naming the
# ship as its parent (3.10.0), `shared` for a sub-execution inside the ship's
# own session (through 3.8.2), or nothing.
read_by() {  # <token>
  local meta dir sub
  for meta in "$KH"/sessions/*/sess_*/session.json; do
    [ -f "$meta" ] || continue
    dir=${meta%/session.json}
    [ "${dir##*/}" != "$SHIP" ] && [ "$(jq -r '.parentSessionId // empty' "$meta")" = "$SHIP" ] || continue
    if grep -qF "$1" "$dir/messages.jsonl" 2>/dev/null; then
      jq -r '._meta.kiro.serverSession.agentId // "an unnamed agent"' "$meta"
      return 0
    fi
  done
  for sub in "$KH"/sessions/*/"$SHIP"/sub-executions/*.jsonl; do
    [ -f "$sub" ] || continue
    if grep -qF "$1" "$sub"; then
      printf 'shared\n'
      return 0
    fi
  done
}

case "$(read_by "$TOKEN")" in
  "$ORACLE") pass "live: the oracle read the token in a session of its own whose record names the ship as parentSessionId ($KIRO_VERSION)" ;;
  shared) pass "live: the oracle read the token inside the ship's own session ($KIRO_VERSION)" ;;
  '') diagnose_fail "the token reached no sub-agent transcript, so the oracle's own read_file did not run" ;;
  *) diagnose_fail "the token was read by $(read_by "$TOKEN"), not by the oracle $ORACLE" ;;
esac
grep -qxF "$TOKEN" "$ANSWER" || diagnose_fail "the ship wrote '$(cat "$ANSWER")' instead of the oracle's answer $TOKEN"
pass "kiro-cli live sub-agent sessions keep their tools and stay out of the ship's lifecycle"

# A background sub-agent (3.10.0): the ship's own tool calls after its
# invoke_sub_agent call must find the sub-agent's session recorded, which is
# what lets the hook deliver steering to them. Kiro can write that record after
# the ship's next call has started, which only holds that call's steering for a
# later one, so the record must land within 10s of the call. The ship's turn end
# while the sub-agent works must carry it in running_jobs and tell firstmate
# nothing until the job's end starts the next turn.
[ -s "$PROBE_LOG" ] || diagnose_fail "the probe hook logged no event"
SHIP_EVENTS=$(jq -c --arg s "$SHIP" 'select(.p.session_id == $s)' "$PROBE_LOG")
NOTIFIED=$(printf '%s\n' "$SHIP_EVENTS" | jq -c 'select(.p.hook_event_name == "UserPromptSubmit" and ((.p.prompt // "") | startswith("[JOB NOTIFICATION]")))' | head -1)
if [ -z "$NOTIFIED" ]; then
  printf '# note: no job notification reached the ship, so its sub-agent ran in the foreground (%s)\n' "$KIRO_VERSION"
else
  LATE_CALLS=$(printf '%s\n' "$SHIP_EVENTS" | jq -sc --arg o "$ORACLE" '
    (map(.p.hook_event_name == "PreToolUse" and .p.tool_name == "invoke_sub_agent" and .p.tool_input.name == $o) | index(true)) as $i
    | if $i == null then null else .[$i + 1:] | map(select(.p.hook_event_name == "PreToolUse")) end')
  [ "$LATE_CALLS" != null ] || diagnose_fail "the probe saw no invoke_sub_agent call of the ship for $ORACLE"
  [ "$(printf '%s' "$LATE_CALLS" | jq 'length')" -gt 0 ] || diagnose_fail "the ship made no tool call of its own after starting its sub-agent"
  [ "$(printf '%s' "$LATE_CALLS" | jq 'map(select(.children < 1 and .lag == null)) | length')" -eq 0 ] \
    || diagnose_fail "a tool call of the ship found no sub-agent session recorded even 10s later, so bin/fm-kiro-turnend-hook.sh would keep holding steering from the ship"
  LAG=$(printf '%s' "$LATE_CALLS" | jq 'map(select(.children < 1) | .lag) | max // 0')
  [ "$LAG" = 0 ] || printf '# note: a tool call of the ship started %ss before Kiro recorded its sub-agent session, so the hook held that call'"'"'s steering for a later one (%s)\n' "$LAG" "$KIRO_VERSION"
  pass "live: the ship's tool calls after its invoke_sub_agent call found the sub-agent's session recorded within 10s ($KIRO_VERSION)"
  printf '%s\n' "$SHIP_EVENTS" | jq -e 'select(.p.hook_event_name == "Stop" and any(.p.running_jobs[]?; .kind == "subagent"))' >/dev/null \
    || diagnose_fail "a job notification reached the ship, but no Stop of its listed a running sub-agent in running_jobs; bin/fm-kiro-turnend-hook.sh can no longer tell that wait from a turn end"
  [ "$(printf '%s' "$NOTIFIED" | jq -r '.turn_ended')" = false ] \
    || diagnose_fail "firstmate was told the ship's turn ended while its sub-agent still ran"
  pass "live: the ship's turn end while its sub-agent ran named it in running_jobs and told firstmate nothing ($KIRO_VERSION)"
fi

if [ -z "$SEAT" ]; then
  printf '# skip: no user agent called; set FM_KIRO_SUBAGENT_LIVE_SEAT to an agent in %s/.kiro/agents\n' "$LOGIN_HOME"
  exit 0
fi
grep -qxF "$SEAT_TOKEN" "$SEAT_ANSWER" \
  || diagnose_fail "the ship wrote '$(cat "$SEAT_ANSWER")' instead of the user seat $SEAT's answer $SEAT_TOKEN"
case "$(read_by "$SEAT_TOKEN")" in
  "$SEAT") pass "live: the user seat $SEAT read its token in a session of its own ($KIRO_VERSION)" ;;
  shared) pass "live: the user seat $SEAT read its token inside the ship's own session ($KIRO_VERSION)" ;;
  *) diagnose_fail "the seat token was read by '$(read_by "$SEAT_TOKEN")', not by the user seat $SEAT" ;;
esac
pass "kiro-cli live: a ship calls the operator's own agent $SEAT through the task KIRO_HOME, with no link in its worktree"
