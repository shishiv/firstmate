#!/usr/bin/env bash
# The unhandled-wake alarm: a wake row that stays in the durable queue past
# FM_WAKE_UNHANDLED_SECS without being acknowledged produces one check wake.
# Rows are seeded straight into the real queue file and the real queue helpers
# append the alarm; no endpoint, harness process, model call, or remote host is
# needed.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-watch-unhandled-wake)
export FM_HOME="$TMP_ROOT" FM_STATE_OVERRIDE="$TMP_ROOT/state"
export FM_CONFIG_OVERRIDE="$TMP_ROOT/config"
mkdir -p "$FM_STATE_OVERRIDE" "$FM_CONFIG_OVERRIDE"
# shellcheck source=bin/fm-watch.sh
. "$ROOT/bin/fm-watch.sh"

reset_case() {
  rm -f -- "$STATE"/* "$STATE"/.[!.]* "$CONFIG"/*
  WAKE_UNHANDLED_REMINDER=
  WAKE_UNHANDLED_SECS=900
}

# seed_row <epoch> <seq> <kind> <key> <payload>
seed_row() {
  printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" >> "$FM_WAKE_QUEUE"
}

count_rows() {
  if [ -f "$FM_WAKE_QUEUE" ]; then wc -l < "$FM_WAKE_QUEUE" | tr -d ' '; else printf 0; fi
}

# Drop every queued alarm row, as an acknowledgement that consumed the alarm but
# left the older row behind would.
consume_alarm_rows() {
  local tmp="$TMP_ROOT/queue.tmp"
  awk -F '\t' '$4 !~ /^wake-unhandled:/' "$FM_WAKE_QUEUE" > "$tmp"
  mv -f "$tmp" "$FM_WAKE_QUEUE"
}

test_young_row_is_quiet() {
  reset_case
  seed_row 1000 1 signal worker.status 'signal: worker.status'
  wake_unhandled_tick 1899
  [ "$(count_rows)" = 1 ] || fail "a row younger than the threshold produced an alarm"
  [ -z "$WAKE_UNHANDLED_REMINDER" ] || fail "a row younger than the threshold set a reminder"
  pass "a row younger than the threshold stays quiet"
}

test_overdue_row_alarms_once() {
  reset_case
  seed_row 1000 1 signal worker.status 'signal: worker.status'
  seed_row 1500 2 check pr-merged 'check: pr merged'
  wake_unhandled_tick 1900
  [ "$(count_rows)" = 3 ] || fail "an overdue row did not queue exactly one alarm"
  [ "$WAKE_UNHANDLED_REMINDER" = 'check: wake unhandled: row=1 kind=signal age=900s' ] \
    || fail "alarm did not name the oldest unhandled row: $WAKE_UNHANDLED_REMINDER"
  [ "$(tail -1 "$FM_WAKE_QUEUE" | cut -f3,4)" = "$(printf 'check\twake-unhandled:1')" ] \
    || fail "alarm row has the wrong kind or key: $(tail -1 "$FM_WAKE_QUEUE")"
  WAKE_UNHANDLED_REMINDER=
  wake_unhandled_tick 5000
  [ "$(count_rows)" = 3 ] || fail "a second alarm queued while the first was still unacknowledged"
  [ -z "$WAKE_UNHANDLED_REMINDER" ] || fail "a queued alarm was announced again"
  pass "the oldest overdue row alarms once and stays quiet while its alarm is queued"
}

test_alarm_rows_do_not_alarm_about_themselves() {
  reset_case
  seed_row 1000 4 check wake-unhandled:3 'check: wake unhandled: row=3 kind=signal age=900s'
  wake_unhandled_tick 9000
  [ "$(count_rows)" = 1 ] || fail "an old alarm row raised an alarm about itself"
  pass "an unacknowledged alarm row is never itself reported as unhandled"
}

test_acknowledged_queue_is_quiet() {
  reset_case
  : > "$FM_WAKE_QUEUE"
  wake_unhandled_tick 9000
  [ "$(count_rows)" = 0 ] || fail "an empty queue produced an alarm"
  rm -f -- "$FM_WAKE_QUEUE"
  wake_unhandled_tick 9000
  [ ! -e "$FM_WAKE_QUEUE" ] || fail "an absent queue was created by the check"
  pass "an empty or absent queue stays quiet"
}

test_repeat_is_rate_limited() {
  reset_case
  seed_row 1000 1 signal worker.status 'signal: worker.status'
  wake_unhandled_tick 2000
  [ "$(count_rows)" = 2 ] || fail "first alarm was not queued"
  consume_alarm_rows
  WAKE_UNHANDLED_REMINDER=
  wake_unhandled_tick 2899
  [ "$(count_rows)" = 1 ] || fail "the alarm repeated before one threshold elapsed"
  wake_unhandled_tick 2900
  [ "$(count_rows)" = 2 ] || fail "the alarm did not repeat after one threshold elapsed"
  pass "an alarm acknowledged while its row stays queued repeats at most once per threshold"
}

test_threshold_setting() {
  reset_case
  seed_row 1000 1 signal worker.status 'signal: worker.status'
  WAKE_UNHANDLED_SECS=60
  wake_unhandled_tick 1059
  [ "$(count_rows)" = 1 ] || fail "a configured threshold of 60 alarmed at 59 seconds"
  wake_unhandled_tick 1060
  [ "$(count_rows)" = 2 ] || fail "a configured threshold of 60 did not alarm at 60 seconds"
  pass "the configured threshold decides when a row is overdue"
}

test_away_record_silences() {
  reset_case
  seed_row 1000 1 signal worker.status 'signal: worker.status'
  printf 'away\n' > "$STATE/.afk-contract"
  wake_unhandled_tick 9000
  [ "$(count_rows)" = 1 ] || fail "the alarm fired while the captain was away"
  rm -f -- "$STATE/.afk-contract"
  wake_unhandled_tick 9000
  [ "$(count_rows)" = 2 ] || fail "the alarm stayed silent after the away record ended"
  pass "an away record silences the alarm and ending it restores it"
}

test_watcher_threshold_parsing() {
  local out
  for value in '' abc 0 -5 1.5; do
    out=$(FM_WAKE_UNHANDLED_SECS=$value FM_HOME="$TMP_ROOT" FM_STATE_OVERRIDE="$STATE" FM_CONFIG_OVERRIDE="$CONFIG" \
      bash -c '. "$1/bin/fm-watch.sh"; printf %s "$WAKE_UNHANDLED_SECS"' _ "$ROOT")
    [ "$out" = 900 ] || fail "invalid FM_WAKE_UNHANDLED_SECS '$value' resolved to '$out' instead of the 900 default"
  done
  out=$(FM_WAKE_UNHANDLED_SECS=120 FM_HOME="$TMP_ROOT" FM_STATE_OVERRIDE="$STATE" FM_CONFIG_OVERRIDE="$CONFIG" \
    bash -c '. "$1/bin/fm-watch.sh"; printf %s "$WAKE_UNHANDLED_SECS"' _ "$ROOT")
  [ "$out" = 120 ] || fail "FM_WAKE_UNHANDLED_SECS=120 resolved to '$out'"
  pass "the threshold defaults to 900 seconds and honors a positive integer"
}

# run_real_watcher <dir> <out-file> <successor>: one real watcher cycle against
# <dir>'s home, waited to its exit so the wake it printed is the whole outcome.
# <successor> 1 runs it as the handling successor of a wake already delivered.
run_real_watcher() {
  local dir=$1 out=$2 successor=$3 pid i=0
  FM_HOME="$dir" FM_STATE_OVERRIDE="$dir/state" FM_CONFIG_OVERRIDE="$dir/config" \
    FM_WAKE_UNHANDLED_SECS=100 FM_WATCH_HANDLING_SUCCESSOR="$successor" \
    bash "$ROOT/bin/fm-watch.sh" > "$out" 2> "$out.err" &
  pid=$!
  while [ "$i" -lt 100 ] && kill -0 "$pid" 2>/dev/null; do sleep 0.1; i=$((i + 1)); done
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "real watcher did not wake: $(cat "$out" "$out.err")"
  fi
  wait "$pid" || fail "real watcher exited unsuccessfully: $(cat "$out.err")"
}

test_watcher_loop() {
  local dir="$TMP_ROOT/watcher-loop"
  mkdir -p "$dir/state" "$dir/config"
  fm_test_track_watcher_state "$dir/state"
  touch "$dir/state/home-summary.json"
  printf '1000\t1\tsignal\tworker.status\tsignal: worker.status\n' > "$dir/state/.wake-queue"
  # A watcher arming over unacknowledged rows announces them through recovery first.
  run_real_watcher "$dir" "$dir/out-recovery" 0
  grep -Fx 'check: rearm-resurface' "$dir/out-recovery" >/dev/null \
    || fail "recovery did not announce the queued row first: $(cat "$dir/out-recovery")"
  # The handling successor of a delivered wake does not re-announce, so only
  # the age of the row can wake it.
  printf 'announced:handling:test.1.aaa\n' > "$dir/state/.watcher-down"
  chmod 600 "$dir/state/.watcher-down"
  run_real_watcher "$dir" "$dir/out-alarm" 1
  grep -E '^check: wake unhandled: row=1 kind=signal age=[0-9]+s$' "$dir/out-alarm" >/dev/null \
    || fail "real watcher did not print the alarm wake: $(cat "$dir/out-alarm")"
  [ "$(wc -l < "$dir/state/.wake-queue" | tr -d ' ')" = 2 ] \
    || fail "real watcher did not durably queue exactly one alarm beside the old row"
  pass "the actual watcher wakes and exits once on a row left unacknowledged past the threshold"
}

fm_test_run test_young_row_is_quiet test_overdue_row_alarms_once \
  test_alarm_rows_do_not_alarm_about_themselves test_acknowledged_queue_is_quiet \
  test_repeat_is_rate_limited test_threshold_setting test_away_record_silences \
  test_watcher_threshold_parsing test_watcher_loop
