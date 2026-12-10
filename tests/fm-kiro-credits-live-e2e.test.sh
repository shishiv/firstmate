#!/usr/bin/env bash
# Opt-in real kiro-cli credit-record e2e.
#
# Proves the Kiro records bin/fm-kiro-credits.sh's header names as its source
# against the installed kiro-cli. This guard launches a real V3 ship shaped as
# bin/fm-spawn.sh shapes one (bin/fm-kiro-lib.sh home, oracle, hooks) through a
# pseudo-terminal. The ship appends a stamped status line, has its oracle read
# a file holding a fresh token, and appends a second line. The guard then
# retires the home through fm_kiro_retire_task_home and proves from the record
# alone:
#   - the ship's session and the oracle's session are recorded with credits,
#     and the oracle's names the ship as its parent and the oracle as its agent;
#   - the oracle's model is the oracle agent's own, as Kiro logged it, while the
#     ship runs on another model;
#   - the ship's own delegated credits did not take in the oracle's, so the task
#     total counts each credit once;
#   - the oracle's credits land in the stage it ran in, and the stages add up to
#     the task total.
# It submits prompts, so it spends credits and is opt-in. FM_KIRO_LIVE_MODEL
# picks the ship's model (default claude-sonnet-5.5, which differs from the
# oracle's) and FM_KIRO_CREDITS_LIVE_TIMEOUT bounds the run.
# From inside a Firstmate worker, give its second Kiro agent a memory scope of
# its own: bin/fm-worker-memory-scope.sh 2G <unit>.scope -- bin/fm-test-run.sh
# tests/fm-kiro-credits-live-e2e.test.sh.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate opt-in FM_KIRO_CREDITS_LIVE_E2E kiro-cli python3 git jq

KIRO_BIN=$(command -v kiro-cli) || fail "kiro-cli not found"
KIRO_VERSION=$("$KIRO_BIN" --version 2>/dev/null)
case "$KIRO_VERSION" in
  'kiro-cli '*) ;;
  *) fail "resolved kiro-cli is not the Kiro CLI (got '$KIRO_VERSION')" ;;
esac

LAB=$(fm_test_disk_tmproot fm-kiro-credits-live) || fail "no directory on disk for the lab"
LOGIN_HOME=${FM_KIRO_LIVE_LOGIN_HOME:-$HOME}
TIMEOUT=${FM_KIRO_CREDITS_LIVE_TIMEOUT:-300}
MODEL=${FM_KIRO_LIVE_MODEL:-claude-sonnet-5.5}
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

ID="kiro-credits-live-$$"
PROJ="$LAB/project"
STATE="$LAB/fmhome/state"
DATA="$LAB/fmhome/data"
KH="$STATE/$ID.kiro-home"
RECORD="$DATA/$ID/kiro-credits.json"
TOKEN="FMCREDITS-$$-$(date +%s)"
mkdir -p "$PROJ" "$STATE" "$DATA" "$LAB/fmhome/config"
fm_git_init_commit "$PROJ"
printf '%s\n' "$TOKEN" > "$PROJ/token.txt"
fm_kiro_build_task_home "$KH" "" "$STATE/$ID.turn-ended" "$PROJ" >/dev/null || fail "could not build the task KIRO_HOME"
fm_kiro_install_v3_project_config "$PROJ" "$ID" "$KH" ship "$LAB/fmhome/config" \
  || fail "could not install the ship's V3 project hooks and oracle"
GEN=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" "$ID") || fail "could not arm a busy generation"
: > "$STATE/$ID.status"
ORACLE=$(fm_kiro_v3_oracle_name "$ID")
ANSWER="$PROJ/answer.txt"
STATUS="$STATE/$ID.status"

PROMPT="This is a short automated check. Do exactly these steps and nothing else, and never read the token file yourself.
1. Run this shell command with execute_bash: echo \"working [at=\$(date +%s)]: stage one, asking the oracle\" >> $STATUS
2. Call invoke_sub_agent with name $ORACLE and this prompt: Use read_file to read the file $PROJ/token.txt and answer with its first line only, nothing else.
3. When you are told that sub-agent ended, run this shell command with execute_bash, with its exact answer in place of ANSWER: echo \"working [at=\$(date +%s)]: stage two, the oracle answered\" >> $STATUS; printf '%s\n' 'ANSWER' > $ANSWER
Then reply DONE and stop."

env -i "${BASE_ENV[@]}" FM_HOME="$LAB/fmhome" FM_KIRO_TASK_ID="$ID" FM_KIRO_STATE="$STATE" FM_KIRO_BUSY_GEN="$GEN" \
  KIRO_HOME="$KH" KIRO_DATA_DIR="$KH/data" KIRO_CHAT_LOG_FILE="$KH/chat.log" \
  KIRO_DUMP_REQUESTS=1 KIRO_DUMP_REQUESTS_DIR="$(fm_kiro_request_record_dir "$KH")" \
  python3 "$PTY" --cwd "$PROJ" --log "$LAB/screen.log" --timeout "$TIMEOUT" --until-file "$ANSWER" -- \
    "$KIRO_BIN" chat --v3 -a --effort low --model "$MODEL" "$PROMPT" \
  || diagnose_fail "the ship never wrote its oracle's answer within ${TIMEOUT}s"
grep -qxF "$TOKEN" "$ANSWER" || diagnose_fail "the ship wrote '$(cat "$ANSWER")' instead of the oracle's answer $TOKEN"
[ "$(grep -c 'stage one\|stage two' "$STATUS")" -eq 2 ] || diagnose_fail "the ship did not write both stage lines"

fm_kiro_retire_task_home "$STATE" "$ID" "$DATA" || diagnose_fail "fm_kiro_retire_task_home refused"
[ ! -e "$KH" ] || diagnose_fail "the retired Kiro home is still there"
[ -f "$RECORD" ] || diagnose_fail "retiring the home wrote no credit record"

SHIP=$(jq -r '.sessions[] | select(.parent == null) | .session' "$RECORD")
[ "$(printf '%s\n' "$SHIP" | grep -c .)" -eq 1 ] || diagnose_fail "the record must hold exactly one ship session, got: $SHIP"
SUB=$(jq -c --arg o "$ORACLE" '[.sessions[] | select(.agent == $o)]' "$RECORD")
[ "$(jq 'length' <<<"$SUB")" -ge 1 ] || diagnose_fail "the record holds no session for the oracle $ORACLE: $(jq -c '.sessions | map({session, parent, agent, model})' "$RECORD")"
[ "$(jq -r --arg s "$SHIP" 'all(.[]; .parent == $s)' <<<"$SUB")" = true ] \
  || diagnose_fail "an oracle session does not name the ship $SHIP as its parent"
pass "live: the ship's session and its oracle's session of its own are both recorded ($KIRO_VERSION)"

SHIP_MODEL=$(jq -r --arg s "$SHIP" '.sessions[] | select(.session == $s) | .model' "$RECORD")
[ "$SHIP_MODEL" = "$MODEL" ] || diagnose_fail "the ship's recorded model is '$SHIP_MODEL', not its launch model $MODEL"
[ "$(jq -r --arg m "$FM_KIRO_V3_ORACLE_MODEL" 'all(.[]; .model == $m)' <<<"$SUB")" = true ] \
  || diagnose_fail "the oracle's recorded model is $(jq -c 'map(.model)' <<<"$SUB"), not its agent's $FM_KIRO_V3_ORACLE_MODEL; Kiro no longer logs invoke_subagent.starting the way bin/fm-kiro-credits.sh reads it"
pass "live: each session carries the model Kiro ran it on, the ship's $SHIP_MODEL and the oracle's $FM_KIRO_V3_ORACLE_MODEL ($KIRO_VERSION)"

totals() {  # <jq-select> -> main delegated auxiliary of the selected sessions' final totals
  jq -r "[.sessions[] | $1 | .samples[-1] // empty | .[1:]] | transpose | map(add // 0) | @tsv" "$RECORD"
}
read -r ship_main ship_delegated _ <<<"$(totals 'select(.parent == null)')"
read -r _ sub_delegated _ <<<"$(totals "select(.agent == \"$ORACLE\")")"
awk -v m="$ship_main" -v s="$sub_delegated" 'BEGIN { exit !(m > 0 && s > 0) }' \
  || diagnose_fail "both sessions must have spent credits (ship main $ship_main, oracle delegated $sub_delegated); Kiro no longer writes creditSplit the way bin/fm-kiro-credits.sh reads it"
awk -v d="$ship_delegated" 'BEGIN { exit !(d == 0) }' \
  || diagnose_fail "the ship's own delegated credits are $ship_delegated while its oracle reports $sub_delegated in a session of its own; summing the sessions would count the oracle twice"
pass "live: the oracle reports its spend in its own session and the ship's does not count it again ($KIRO_VERSION)"

FM_STATE_OVERRIDE="$STATE" FM_DATA_OVERRIDE="$DATA" "$ROOT/bin/fm-kiro-credits.sh" show "$ID" > "$LAB/show.txt" 2>&1 \
  || diagnose_fail "show failed: $(cat "$LAB/show.txt")"
cat "$LAB/show.txt"
stage() {  # <text> -> credits delegated of that stage row
  awk -v t="$1" 'index($0, t) { print $4, $6; exit }' "$LAB/show.txt"
}
read -r one_credits one_delegated <<<"$(stage 'stage one, asking the oracle')"
read -r two_credits _ <<<"$(stage 'stage two, the oracle answered')"
read -r before_credits _ <<<"$(stage '(before the first status line)')"
total=$(sed -n '1s/^[^:]*: \([0-9.]*\) Kiro credits.*/\1/p' "$LAB/show.txt")
awk -v d="$one_delegated" -v s="$sub_delegated" 'BEGIN { exit !(d > 0 && (d - s) < 0.015 && (s - d) < 0.015) }' \
  || diagnose_fail "the oracle ran during stage one, so its $sub_delegated delegated credits belong there, got '$one_delegated'"
awk -v a="${before_credits:-0}" -v b="${one_credits:-0}" -v c="${two_credits:-0}" -v t="$total" \
  'BEGIN { s = a + b + c; exit !(t > 0 && (s - t) < 0.03 && (t - s) < 0.03) }' \
  || diagnose_fail "the stages ($before_credits + $one_credits + $two_credits) must add up to the task total $total"
pass "live: the oracle's credits land in the stage it ran in and the stages add up to the task total ($KIRO_VERSION)"
