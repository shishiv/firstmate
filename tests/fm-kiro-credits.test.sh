#!/usr/bin/env bash
# Behavior tests for bin/fm-kiro-credits.sh and bin/fm-kiro-lib.sh's
# fm_kiro_retire_task_home. Every case but test_nothing_to_record_or_show
# replays tests/fixtures/kiro-3.10.0-credits: one kiro-cli 3.10.0 worker session
# and its two sub-agent sessions, cut from a live task home to the fields the
# script reads.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CREDITS="$ROOT/bin/fm-kiro-credits.sh"
FIXTURE="$ROOT/tests/fixtures/kiro-3.10.0-credits"
TMP_ROOT=$(fm_test_tmproot fm-kiro-credits)
WORKER=sess_c8542c2e-91ca-4d0a-a100-c1f7357c6b11
HAIKU=sess_d1ffd9be-e34e-4679-b2cb-e7ab445f2fc3
ORACLE=sess_e89fe10e-30cc-450d-b6a6-9b132fbc6676
WS=f58011362ccfa431

new_home() {  # <name> -> a home whose task fx holds the fixture's Kiro home and status lines
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state" "$home/data/fx"
  cp -R "$FIXTURE/kiro-home" "$home/state/fx.kiro-home"
  cp "$FIXTURE/status" "$home/state/fx.status"
  printf '%s\n' "$home"
}

credits() {  # <home> <verb> [<task-id>]
  FM_STATE_OVERRIDE="$1/state" FM_DATA_OVERRIDE="$1/data" "$CREDITS" "$2" "${3:-fx}"
}

close_run() {  # <home>: record fx the way teardown does, ending its run
  FM_STATE_OVERRIDE="$1/state" FM_DATA_OVERRIDE="$1/data" "$CREDITS" record fx --close
}

kiro_last_total() {  # <session> -> Kiro's last [main, delegated, auxiliary] for it
  grep -F '"creditSplit"' "$FIXTURE/kiro-home/sessions/$WS/$1/messages.jsonl" \
    | jq -s -c 'map(select(.payload.key == "creditSplit")) | last | .payload.value
        | [.main, .delegated, .auxiliary] | map(. * 10000 | round / 10000)'
}

session_field() {  # <home> <session> <jq-path>
  jq -c --arg s "$2" ".sessions[] | select(.session == \$s) | $3" "$1/data/fx/kiro-credits.json"
}

stage_row() {  # <show-output-file> <text> -> credits main delegated auxiliary of the first line holding <text>
  awk -v t="$2" 'index($0, t) { print $4, $5, $6, $7; exit }' "$1"
}

test_record_keeps_each_session_with_parent_agent_model_and_kiro_totals() {
  local home out rc s
  home=$(new_home record)
  rc=0
  out=$(credits "$home" record 2>&1) || rc=$?
  expect_code 0 "$rc" "record should succeed: $out"
  assert_present "$home/data/fx/kiro-credits.json" "record must write the task's credit record"
  assert_equals 3 "$(jq '.sessions | length' "$home/data/fx/kiro-credits.json")" \
    "the worker and both sub-agent sessions must be recorded, and the cli history files are no sessions"
  assert_equals null "$(session_field "$home" "$WORKER" .parent)" "the worker's own session has no parent"
  assert_equals '"claude-opus-5.5"' "$(session_field "$home" "$WORKER" .model)" "the worker's model comes from its session record"
  assert_equals "\"$WORKER\"" "$(session_field "$home" "$HAIKU" .parent)" "a sub-agent session names the session that started it"
  assert_equals '"pstack-haiku"' "$(session_field "$home" "$HAIKU" .agent)" "a sub-agent session names its agent"
  assert_equals claude-opus-5.5 \
    "$(jq -r .modelId "$FIXTURE/kiro-home/sessions/$WS/$HAIKU/session.json")" \
    "fixture: the sub-agent's session.json must name the parent's model, or this case proves nothing"
  assert_equals '"claude-haiku-5.5"' "$(session_field "$home" "$HAIKU" .model)" \
    "a sub-agent's model is the one Kiro logged when it started it, not its session.json's"
  assert_equals '"firstmate-oracle-fm-creditos-por-etapa"' "$(session_field "$home" "$ORACLE" .agent)" "the oracle session names its agent"
  for s in "$WORKER" "$HAIKU" "$ORACLE"; do
    assert_equals "$(kiro_last_total "$s")" "$(session_field "$home" "$s" '.samples[-1][1:]')" \
      "session $s must end on the totals Kiro last recorded for it"
  done
  assert_equals '"2026-12-09T10:44:54.761Z"' "$(session_field "$home" "$HAIKU" .started)" "a session starts at Kiro's createdAt"
  pass "record keeps each Kiro session with its parent, agent, model, and Kiro's own totals"
}

test_show_splits_by_status_line_and_sums_to_the_task_total() {
  local home rc total stage_sum before working
  home=$(new_home show)
  credits "$home" record >/dev/null || fail "record failed"
  rc=0
  credits "$home" show > "$home/show.txt" 2> "$home/show.err" || rc=$?
  expect_code 0 "$rc" "show should succeed: $(cat "$home/show.err")"
  total=$(jq -n --argjson w "$(kiro_last_total "$WORKER")" --argjson h "$(kiro_last_total "$HAIKU")" \
    --argjson o "$(kiro_last_total "$ORACLE")" '($w + $h + $o) | add * 100 | round / 100')
  assert_contains "$(head -1 "$home/show.txt")" "fx: $total Kiro credits" \
    "the task total is the sum of every session's final Kiro totals"
  assert_contains "$(head -1 "$home/show.txt")" "in 3 sessions, 2 of them sub-agents" "the total line counts the sessions"
  before=$(stage_row "$home/show.txt" "(before the first status line)")
  working=$(stage_row "$home/show.txt" "working [at=1796813620]")
  [ -n "$before" ] && [ -n "$working" ] || fail "show must print a row per stage: $(cat "$home/show.txt")"
  assert_equals 0.11 "$(printf '%s\n' "$before" | cut -d' ' -f3)" \
    "pstack-haiku ran before the first status line, so its delegated credits land there"
  assert_equals 7.65 "$(printf '%s\n' "$working" | cut -d' ' -f3)" \
    "the oracle spent its credits after the working line, so they land in that stage"
  stage_sum=$(awk -v a="$before" -v b="$working" 'BEGIN { split(a, x, " "); split(b, y, " "); printf "%.2f", x[1] + y[1] }')
  awk -v s="$stage_sum" -v t="$total" 'BEGIN { exit !((s - t) < 0.015 && (t - s) < 0.015) }' \
    || fail "the stages must add up to the task total ($stage_sum vs $total)"
  assert_grep "$HAIKU" "$home/show.txt" "show must list each session"
  assert_grep 'claude-haiku-5.5' "$home/show.txt" "show must name each session's model"
  pass "show splits the credits by status line, each sub-agent in the stage it ran in, and the stages sum to the total"
}

test_record_is_idempotent_and_keeps_an_earlier_home() {
  local home before relaunched
  home=$(new_home relaunch)
  credits "$home" record >/dev/null || fail "first record failed"
  cp "$home/data/fx/kiro-credits.json" "$home/first.json"
  credits "$home" record >/dev/null || fail "second record failed"
  cmp -s "$home/first.json" "$home/data/fx/kiro-credits.json" || fail "recording the same home twice must change nothing"
  before=$(jq -c '.sessions' "$home/first.json")
  relaunched="$home/state/fx.kiro-home/sessions/$WS/sess_relaunched"
  rm -rf "$home/state/fx.kiro-home"
  mkdir -p "${relaunched%/*}"
  cp -R "$FIXTURE/kiro-home/sessions/$WS/$WORKER" "$relaunched"
  jq '.id = "sess_relaunched" | .createdAt = "2026-12-09T11:30:00.000Z"' "$FIXTURE/kiro-home/sessions/$WS/$WORKER/session.json" \
    > "$relaunched/session.json"
  printf 'working [at=1796816000]: relaunched on the next account\n' >> "$home/state/fx.status"
  credits "$home" record >/dev/null || fail "record after the relaunch failed"
  assert_equals 4 "$(jq '.sessions | length' "$home/data/fx/kiro-credits.json")" "the relaunched home's session must join the earlier three"
  assert_equals "$before" "$(jq -c '[.sessions[] | select(.session != "sess_relaunched")]' "$home/data/fx/kiro-credits.json")" \
    "sessions recorded from the earlier home must stay exactly as recorded"
  assert_equals 2 "$(jq '.stages | length' "$home/data/fx/kiro-credits.json")" "the new status line must join the stages"
  pass "record is idempotent and keeps the sessions of a home an earlier incarnation left"
}

test_record_reads_what_it_can_from_damaged_records() {
  local home rc out dir
  home=$(new_home damaged)
  dir="$home/state/fx.kiro-home/sessions/$WS/$ORACLE"
  printf 'not json\n{"timestamp":"2026-12-09T10:56:00.000Z","payload":{"type":"session_metadata","key":"creditSplit","value":{"main":0,"delegated":9.5' \
    >> "$dir/messages.jsonl"
  mkdir -p "$home/state/fx.kiro-home/sessions/$WS/sess_silent"
  printf '{"timestamp":"2026-12-09T10:57:00.000Z","payload":{"type":"user"}}\n' \
    > "$home/state/fx.kiro-home/sessions/$WS/sess_silent/messages.jsonl"
  printf 'working [at=<epoch>]: a stamp nobody filled in\n' >> "$home/state/fx.status"
  rc=0
  out=$(credits "$home" record 2>&1) || rc=$?
  expect_code 0 "$rc" "damaged session files must not stop the record: $out"
  assert_equals "$(kiro_last_total "$ORACLE")" "$(session_field "$home" "$ORACLE" '.samples[-1][1:]')" \
    "a torn last line and a line that is not JSON add nothing"
  assert_equals '[]' "$(session_field "$home" sess_silent .samples)" "a session Kiro recorded no credits for keeps no samples"
  assert_equals '["working [at=<epoch>]: a stamp nobody filled in"]' "$(jq -c .unstamped "$home/data/fx/kiro-credits.json")" \
    "a status line without a readable stamp is kept as no boundary"
  out=$(credits "$home" show 2>&1) || fail "show failed: $out"
  assert_contains "$out" "1 session without a credit record from Kiro" "show must say which sessions have no credits"
  assert_contains "$out" "1 status line without an [at=] time, not used as stage boundaries" "show must count the unstamped lines"
  pass "record reads what it can from damaged Kiro records and says what it could not place"
}

test_unreadable_record_is_moved_aside_and_rebuilt() {
  local home rc out aside
  home=$(new_home unreadable)
  printf 'garbage\n' > "$home/data/fx/kiro-credits.json"
  rc=0
  out=$(credits "$home" record 2>&1) || rc=$?
  expect_code 0 "$rc" "an unreadable record must not stop the record: $out"
  assert_contains "$out" "was not a readable credit record" "moving the record aside must be said"
  for aside in "$home/data/fx/"kiro-credits.json.unreadable-*; do break; done
  [ -f "$aside" ] && [ "$(cat "$aside")" = garbage ] || fail "the unreadable record must be kept aside unchanged"
  assert_equals 3 "$(jq '.sessions | length' "$home/data/fx/kiro-credits.json")" "a new record must be written"
  pass "an unreadable record is moved aside, never overwritten, and a new one is written"
}

test_retire_keeps_the_home_until_its_credits_are_recorded() {
  local fmh rc err
  fmh=$(new_home retire)
  mkdir -p "$fmh/data/fx/kiro-credits.json"
  rc=0
  err=$(. "$ROOT/bin/fm-kiro-lib.sh" && fm_kiro_retire_task_home "$fmh/state" fx "$fmh/data" 2>&1) || rc=$?
  expect_code 1 "$rc" "a record that cannot be written must refuse the removal"
  assert_present "$fmh/state/fx.kiro-home/sessions/$WS/$WORKER/messages.jsonl" "the home must be kept when its credits were not recorded"
  assert_contains "$err" "kept $fmh/state/fx.kiro-home" "the refusal must name the kept home"
  rc=0
  err=$(. "$ROOT/bin/fm-kiro-lib.sh" && fm_kiro_build_task_home "$fmh/state/fx.kiro-home" "" "$fmh/state/fx.turn-ended" 2>&1) || rc=$?
  expect_code 1 "$rc" "a rebuild must refuse a home that still holds sessions"
  assert_contains "$err" "fm_kiro_retire_task_home" "the rebuild refusal must name the retire path"
  rmdir "$fmh/data/fx/kiro-credits.json"
  if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$fmh/state/fx.kiro-home/sessions/$WS/$HAIKU"
    rc=0
    err=$(. "$ROOT/bin/fm-kiro-lib.sh" && fm_kiro_retire_task_home "$fmh/state" fx "$fmh/data" 2>&1) || rc=$?
    chmod 755 "$fmh/state/fx.kiro-home/sessions/$WS/$HAIKU"
    expect_code 1 "$rc" "a session folder that cannot be read must refuse the removal"
    assert_contains "$err" "cannot read the Kiro sessions" "the refusal must say the sessions could not be read"
    assert_absent "$fmh/data/fx/kiro-credits.json" "a refused record must write nothing"
  fi
  ( . "$ROOT/bin/fm-kiro-lib.sh" && fm_kiro_retire_task_home "$fmh/state" fx "$fmh/data" ) || fail "retire should succeed once the record can be written"
  assert_absent "$fmh/state/fx.kiro-home" "a retired home must be removed"
  assert_equals 3 "$(jq '.sessions | length' "$fmh/data/fx/kiro-credits.json")" "the retired home's sessions must be recorded"
  ( . "$ROOT/bin/fm-kiro-lib.sh" && fm_kiro_retire_task_home "$fmh/state" fx "$fmh/data" ) || fail "retiring a home that is already gone must succeed"
  ( . "$ROOT/bin/fm-kiro-lib.sh" && fm_kiro_build_task_home "$fmh/state/fx.kiro-home" "" "$fmh/state/fx.turn-ended" >/dev/null ) \
    || fail "a rebuild must succeed after the retire"
  pass "fm_kiro_retire_task_home removes a Kiro home only after its credits are recorded, an unreadable session refuses, and a rebuild refuses a home with sessions"
}

test_nothing_to_record_or_show() {
  local home rc out
  home="$TMP_ROOT/nothing"
  mkdir -p "$home/state" "$home/data"
  rc=0
  out=$(credits "$home" record 2>&1) || rc=$?
  expect_code 0 "$rc" "a task with no Kiro home has nothing to record: $out"
  assert_absent "$home/data/fx/kiro-credits.json" "nothing to record must write nothing"
  rc=0
  out=$(credits "$home" show 2>&1) || rc=$?
  expect_code 1 "$rc" "show with no record and no home must refuse"
  assert_contains "$out" "no Kiro credits recorded for fx" "the refusal must say why"
  rc=0
  credits "$home" record '../escape' >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" "an unsafe task id must be refused as bad usage"
  pass "a task with no Kiro home records nothing, and show refuses when there is nothing to show"
}

next_run_home() {  # <home>: replace fx's Kiro home with one new session, as a reused id's next run
  local session="$1/state/fx.kiro-home/sessions/$WS/sess_next_run"
  rm -rf "$1/state/fx.kiro-home"
  mkdir -p "${session%/*}"
  cp -R "$FIXTURE/kiro-home/sessions/$WS/$WORKER" "$session"
  jq '.id = "sess_next_run" | .createdAt = "2026-12-10T09:00:00.000Z"' "$FIXTURE/kiro-home/sessions/$WS/$WORKER/session.json" \
    > "$session/session.json"
  printf 'working [at=1796900000]: the next run of the same id\n' > "$1/state/fx.status"
}

test_a_reused_id_starts_its_own_record() {
  local home closed out
  home=$(new_home reused)
  close_run "$home" >/dev/null || fail "closing record failed"
  closed=$(jq .closed "$home/data/fx/kiro-credits.json")
  case "$closed" in ''|null|*[!0-9]*) fail "record --close must stamp the run closed, got $closed" ;; esac
  cp "$home/data/fx/kiro-credits.json" "$home/closed.json"
  close_run "$home" >/dev/null || fail "closing the same home again failed"
  cmp -s "$home/closed.json" "$home/data/fx/kiro-credits.json" || fail "closing a teardown rerun's home again must change nothing"
  next_run_home "$home"
  out=$(credits "$home" show 2>&1) || fail "show of the next run failed: $out"
  assert_contains "$out" "in 1 session" "show must count only the next run's session"
  assert_contains "$out" "an earlier run of fx, not counted here: $home/data/fx/kiro-credits.json" "show must name the earlier run it left out"
  credits "$home" record >/dev/null || fail "record of the next run failed"
  cmp -s "$home/closed.json" "$home/data/fx/kiro-credits.1.json" || fail "the earlier run's record must move to kiro-credits.1.json unchanged"
  assert_equals '["sess_next_run"]' "$(jq -c '[.sessions[].session]' "$home/data/fx/kiro-credits.json")" \
    "the next run's record must hold only its own session"
  assert_equals '["working [at=1796900000]: the next run of the same id"]' "$(jq -c '[.stages[].line]' "$home/data/fx/kiro-credits.json")" \
    "the next run's record must hold only its own status lines"
  assert_equals null "$(jq .closed "$home/data/fx/kiro-credits.json")" "a relaunch's record must leave the run open"
  out=$(credits "$home" show 2>&1) || fail "show after the next run's record failed: $out"
  assert_contains "$out" "an earlier run of fx, not counted here: $home/data/fx/kiro-credits.1.json" "show must name the earlier run's file"
  pass "a reused id's next run gets its own record, the closed earlier one moves to kiro-credits.1.json, and closing twice changes nothing"
}

test_close_stamps_a_record_whose_home_is_gone() {
  local home
  home=$(new_home close-no-home)
  credits "$home" record >/dev/null || fail "record failed"
  rm -rf "$home/state/fx.kiro-home"
  ( . "$ROOT/bin/fm-kiro-lib.sh" && fm_kiro_retire_task_home "$home/state" fx "$home/data" --close ) \
    || fail "retiring with --close after the home is gone must succeed"
  case "$(jq .closed "$home/data/fx/kiro-credits.json")" in null|*[!0-9]*) fail "--close must close a record whose home is already gone" ;; esac
  ( . "$ROOT/bin/fm-kiro-lib.sh" && fm_kiro_retire_task_home "$home/state" nothing "$home/data" --close ) \
    || fail "--close with no home and no record must be a no-op"
  assert_absent "$home/data/nothing" "--close with nothing to close must write nothing"
  pass "teardown's --close ends the run in a record even when the Kiro home is already gone"
}

archive_listing() {  # <dir> -> every file with its checksum
  ( cd "$1" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(cksum < "$f")"; done )
}

test_keep_moves_a_home_s_records_into_the_archive() {
  local home src archive before rc out
  home=$(new_home keep)
  close_run "$home" >/dev/null || fail "record failed"
  src="$TMP_ROOT/keep-src"
  archive="$TMP_ROOT/keep-archive"
  mkdir -p "$src/fx" "$src/sm/children/gc" "$src/.parent-route/fx" "$archive/fx"
  cp "$home/data/fx/kiro-credits.json" "$src/fx/kiro-credits.json"
  printf '{"task":"fx","sessions":[{"session":"sess_old_run","samples":[]}],"closed":1}\n' > "$src/fx/kiro-credits.4.json"
  printf 'garbage\n' > "$src/fx/kiro-credits.json.unreadable-7"
  printf '{"task":"gc","sessions":[],"closed":2}\n' > "$src/sm/children/gc/kiro-credits.json"
  printf '{"task":"fx"}\n' > "$src/.parent-route/fx/kiro-credits.json"
  printf '{"task":"fx","sessions":[{"session":"sess_archived_run","samples":[]}],"closed":3}\n' > "$archive/fx/kiro-credits.json"
  cp "$archive/fx/kiro-credits.json" "$TMP_ROOT/keep-archived-run.json"
  "$CREDITS" keep "$src" "$archive" >/dev/null || fail "keep failed"
  cmp -s "$src/fx/kiro-credits.json" "$archive/fx/kiro-credits.json" || fail "the home's current record must become the archive's current record"
  assert_equals "$(cksum < "$TMP_ROOT/keep-archived-run.json")" "$(for f in "$archive"/fx/kiro-credits.[0-9]*.json; do cmp -s "$f" "$TMP_ROOT/keep-archived-run.json" && cksum < "$f"; done)" \
    "the archive's earlier closed run must move to a numbered record"
  assert_equals 1 "$(grep -l sess_old_run "$archive"/fx/kiro-credits.[0-9]*.json | wc -l | tr -d ' ')" "an earlier run's numbered record must be kept once"
  assert_equals garbage "$(cat "$archive/fx/kiro-credits.json.unreadable-7")" "an unreadable file must be kept unchanged"
  cmp -s "$src/sm/children/gc/kiro-credits.json" "$archive/sm/children/gc/kiro-credits.json" || fail "a nested child's record must keep its path"
  assert_absent "$archive/.parent-route" "a dot directory is not a task and must not be kept"
  before=$(archive_listing "$archive")
  "$CREDITS" keep "$src" "$archive" >/dev/null || fail "keep again failed"
  assert_equals "$before" "$(archive_listing "$archive")" "keeping the same home again must change nothing"
  ln -s "$TMP_ROOT/outside" "$archive/sm2"
  mkdir -p "$src/sm2"
  cp "$src/fx/kiro-credits.4.json" "$src/sm2/kiro-credits.json"
  rc=0
  out=$("$CREDITS" keep "$src" "$archive" 2>&1) || rc=$?
  expect_code 1 "$rc" "keep must refuse an archive path through a symlink"
  assert_contains "$out" "unsafe archive directory: $archive/sm2" "the refusal must name the symlinked directory"
  assert_absent "$TMP_ROOT/outside" "keep must not write through a symlink"
  pass "keep moves current, numbered, unreadable, and nested records into the archive by the run rule, skips dot directories, and changes nothing the second time"
}

test_pack_round_trip_and_refusals() {
  local src out pack rc
  src="$TMP_ROOT/pack-src"
  out="$TMP_ROOT/pack-out"
  mkdir -p "$src/sm/children/c" "$out"
  printf '{"task":"sm","sessions":[]}\n' > "$src/sm/kiro-credits.json"
  printf '{"task":"c","sessions":[],"closed":5}\n' > "$src/sm/children/c/kiro-credits.2.json"
  printf 'garbage\n' > "$src/sm/kiro-credits.json.unreadable-1"
  pack="$TMP_ROOT/pack.txt"
  "$CREDITS" pack "$src" > "$pack" || fail "pack failed"
  assert_equals 'records 2' "$(tail -n 1 "$pack")" "pack must end with its record count"
  "$CREDITS" unpack "$out" < "$pack" >/dev/null || fail "unpack failed"
  cmp -s "$src/sm/kiro-credits.json" "$out/sm/kiro-credits.json" || fail "unpack must restore the current record"
  cmp -s "$src/sm/children/c/kiro-credits.2.json" "$out/sm/children/c/kiro-credits.2.json" || fail "unpack must restore a nested numbered record"
  assert_absent "$out/sm/kiro-credits.json.unreadable-1" "pack carries only readable records"
  rc=0
  sed '$d' "$pack" | "$CREDITS" unpack "$TMP_ROOT/pack-empty-1" >/dev/null 2>&1 || rc=$?
  expect_code 1 "$rc" "a pack without its count line must be refused"
  mkdir -p "$TMP_ROOT/pack-empty-2"
  rc=0
  { sed '$d' "$pack"; echo 'records 3'; } | "$CREDITS" unpack "$TMP_ROOT/pack-empty-2" >/dev/null 2>&1 || rc=$?
  expect_code 1 "$rc" "a pack whose count does not match must be refused"
  mkdir -p "$TMP_ROOT/pack-empty-3"
  rc=0
  { printf '{"path":"../escape/kiro-credits.json","record":{}}\n' | gzip -c | base64; echo 'records 1'; } \
    | "$CREDITS" unpack "$TMP_ROOT/pack-empty-3" >/dev/null 2>&1 || rc=$?
  expect_code 1 "$rc" "a pack with an unsafe path must be refused"
  assert_absent "$TMP_ROOT/escape" "an unsafe packed path must write nothing"
  pass "pack and unpack carry a home's readable records, and unpack refuses a cut-short, miscounted, or unsafe pack"
}

fm_test_run \
  test_record_keeps_each_session_with_parent_agent_model_and_kiro_totals \
  test_show_splits_by_status_line_and_sums_to_the_task_total \
  test_record_is_idempotent_and_keeps_an_earlier_home \
  test_record_reads_what_it_can_from_damaged_records \
  test_unreadable_record_is_moved_aside_and_rebuilt \
  test_retire_keeps_the_home_until_its_credits_are_recorded \
  test_nothing_to_record_or_show \
  test_a_reused_id_starts_its_own_record \
  test_close_stamps_a_record_whose_home_is_gone \
  test_keep_moves_a_home_s_records_into_the_archive \
  test_pack_round_trip_and_refusals
