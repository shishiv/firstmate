#!/usr/bin/env bash
# Opt-in real kiro-cli e2e: a ship's pane while its sub-agent runs in the
# background.
#
# From kiro-cli 3.10.0 an invoke_sub_agent call runs as a background job: the
# ship's turn ends while the job works, bin/fm-kiro-turnend-hook.sh keeps the
# ship busy, and the job's end starts the next turn with a [JOB NOTIFICATION]
# prompt. A steer sent in that wait is typed as the doorbell only when
# fm_task_inbox_kiro_pane_idle (bin/fm-task-inbox-lib.sh) reads the pane as
# idle, so this guard launches a real V3 ship, shaped as bin/fm-spawn.sh shapes
# one, in a tmux pane on a private socket, has it start a general-task-execution
# sub-agent that sleeps, and proves:
#   - the ship's Stop listed the sub-agent in running_jobs and left it busy;
#   - while the job runs, the doorbell's pane check reads the pane as idle;
#   - Escape on that pane leaves the job running, and its end still starts the
#     job-notification turn.
# It submits prompts, so it spends credits and is opt-in. FM_KIRO_LIVE_MODEL
# picks the ship's model.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate opt-in FM_KIRO_SUBAGENT_JOB_LIVE_E2E kiro-cli tmux git jq

REAL_TMUX=$(command -v tmux) || fail "tmux not found"
KIRO_BIN=$(command -v kiro-cli) || fail "kiro-cli not found"
KIRO_VERSION=$("$KIRO_BIN" --version 2>/dev/null)
case "$KIRO_VERSION" in
  'kiro-cli '*) ;;
  *) fail "resolved kiro-cli is not the Kiro CLI (got '$KIRO_VERSION')" ;;
esac

LAB=$(fm_test_disk_tmproot fm-kiro-subagent-job-live) || fail "no directory on disk for the lab"
LOGIN_HOME=${FM_KIRO_LIVE_LOGIN_HOME:-$HOME}
MODEL_ARGS=()
[ -z "${FM_KIRO_LIVE_MODEL:-}" ] || MODEL_ARGS=(--model "$FM_KIRO_LIVE_MODEL")
SOCK="$LAB/tmux.sock"
ptmux() { env -u TMUX -u TMUX_PANE "$REAL_TMUX" -S "$SOCK" "$@"; }
trap 'ptmux kill-server 2>/dev/null || true' EXIT

# shellcheck source=bin/fm-kiro-lib.sh
. "$ROOT/bin/fm-kiro-lib.sh"
# shellcheck source=bin/fm-task-inbox-lib.sh
. "$ROOT/bin/fm-task-inbox-lib.sh"

ID="kiro-job-live-$$"
PROJ="$LAB/project"
STATE="$LAB/fmhome/state"
KH="$STATE/$ID.kiro-home"
mkdir -p "$PROJ" "$STATE" "$LAB/fmhome/config"
fm_git_init_commit "$PROJ"
fm_kiro_build_task_home "$KH" "" "$STATE/$ID.turn-ended" "$PROJ" >/dev/null || fail "could not build the task KIRO_HOME"
fm_kiro_install_v3_project_config "$PROJ" "$ID" "$KH" ship "$LAB/fmhome/config" \
  || fail "could not install the ship's V3 project hooks"
GEN=$("$ROOT/bin/fm-busy-event.sh" arm "$STATE" "$ID") || fail "could not arm a busy generation"
: > "$STATE/$ID.status"
printf 'kind=ship\nharness=kiro-cli\n' > "$STATE/$ID.meta"
PROBE_LOG="$LAB/probe.jsonl"
cat > "$LAB/probe.sh" <<EOF
#!/usr/bin/env bash
jq -c '{e: .hook_event_name, s: .session_id, jobs: [.running_jobs[]?.kind], prompt: ((.prompt // "") | .[0:40])}' >> "$PROBE_LOG"
EOF
chmod +x "$LAB/probe.sh"
jq -n --arg c "$LAB/probe.sh" '{version: "v1", hooks: [("UserPromptSubmit", "Stop") | {name: ("probe-" + .), trigger: ., action: {type: "command", command: $c}}]}' \
  > "$PROJ/.kiro/hooks/fm-live-probe.json" || fail "could not install the probe hook"

SLEPT="$PROJ/slept.txt"
NOTIFIED="$PROJ/notified.txt"
PROMPT="This is a short automated check. Call invoke_sub_agent with name general-task-execution and this prompt: Run exactly this one shell command with execute_bash, then answer FINISHED: sleep 60; printf 'slept\n' > $SLEPT
Do not wait for the sub-agent and make no other tool call. Right after starting it, reply WAITING and end your turn.
When you are later told the sub-agent ended, run this shell command with execute_bash: printf 'notified\n' > $NOTIFIED, then reply DONE."
PANE=$(ptmux new-session -d -P -F '#{pane_id}' -s kiro-job -x 200 -y 50 -c "$PROJ" \
  env -i HOME="$LOGIN_HOME" PATH="$PATH" TERM=xterm-256color LANG=C.UTF-8 USER="${USER:-}" \
  ${XDG_DATA_HOME:+XDG_DATA_HOME="$XDG_DATA_HOME"} \
  FM_HOME="$LAB/fmhome" FM_KIRO_TASK_ID="$ID" FM_KIRO_STATE="$STATE" FM_KIRO_BUSY_GEN="$GEN" \
  KIRO_HOME="$KH" KIRO_DATA_DIR="$KH/data" KIRO_CHAT_LOG_FILE="$KH/chat.log" \
  KIRO_DUMP_REQUESTS=1 KIRO_DUMP_REQUESTS_DIR="$(fm_kiro_request_record_dir "$KH")" \
  "$KIRO_BIN" chat --v3 -a --effort low ${MODEL_ARGS[@]+"${MODEL_ARGS[@]}"} "$PROMPT") \
  || fail "could not start kiro-cli in the private tmux server"

diagnose_fail() {  # <message>
  printf '# pane:\n' >&2
  ptmux capture-pane -p -t "$PANE" -S -40 2>/dev/null | grep -v '^[[:space:]]*$' | tail -20 >&2
  printf '# hook events:\n' >&2
  cat "$PROBE_LOG" >&2 2>/dev/null || true
  fail "$KIRO_VERSION: $1"
}

wait_until() {  # <seconds> <command...>
  local n=$(($1 * 2))
  shift
  while ! "$@"; do
    n=$((n - 1))
    [ "$n" -gt 0 ] || return 1
    sleep 0.5
  done
}
job_stop_seen() { jq -e 'select(.e == "Stop" and any(.jobs[]; . == "subagent"))' "$PROBE_LOG" >/dev/null 2>&1; }
notified() { jq -e 'select(.e == "UserPromptSubmit" and (.prompt | startswith("[JOB NOTIFICATION]")))' "$PROBE_LOG" >/dev/null 2>&1; }

wait_until 180 job_stop_seen \
  || diagnose_fail "no Stop of the ship listed a running sub-agent in running_jobs, so this Kiro did not run it in the background"
sleep 3
[ ! -e "$SLEPT" ] || diagnose_fail "the sub-agent finished before its pane could be read"
BUSY=$(fm_busy_record_read "$STATE" "$ID" 2>/dev/null) || BUSY=
[ "${BUSY%% *}" = busy ] || diagnose_fail "the ship's Stop with a running sub-agent did not leave it busy: $BUSY"
TAIL=$(ptmux capture-pane -p -t "$PANE" -S -40 2>/dev/null)
TMUX="$SOCK,0,0" fm_task_inbox_kiro_pane_idle tmux "$PANE" "" \
  || diagnose_fail "while the ship's sub-agent ran after its turn ended, fm_task_inbox_kiro_pane_idle read the pane as busy, so a steer would wait for the job's end"
pass "live: while a ship's background sub-agent runs after its turn ended, the doorbell reads its pane as idle ($KIRO_VERSION)"
printf '# pane while the job ran:\n'
printf '%s\n' "$TAIL" | grep -v '^[[:space:]]*$' | tail -8 | sed 's/^/#   /'

ptmux send-keys -t "$PANE" Escape
sleep 3
[ ! -e "$SLEPT" ] || diagnose_fail "the sub-agent finished before Escape could be tested"
wait_until 150 test -e "$SLEPT" \
  || diagnose_fail "the sub-agent never finished its command after Escape on the ship's idle pane, so Escape cancelled the job"
wait_until 120 notified \
  || diagnose_fail "the sub-agent finished after Escape, but no job-notification turn reached the ship"
wait_until 120 test -e "$NOTIFIED" || diagnose_fail "the job-notification turn did not run the ship's last command"
pass "live: Escape on the ship's idle pane leaves its background sub-agent running, and the job's end still starts the job-notification turn ($KIRO_VERSION)"
ptmux send-keys -t "$PANE" /quit Enter
sleep 2
