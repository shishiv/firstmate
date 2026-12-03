#!/usr/bin/env bash
# Behavior tests for bin/fm-merge-authority-lib.sh's durable record,
# state/<task-id>.merge-authority: what persist writes and refuses, which
# on-disk records read accepts, and that anything missing, malformed, or
# foreign reads as `external`. tests/fm-pr-merge.test.sh and
# tests/fm-pr-check-security.test.sh cover the merge gate and the poll that
# write and consume the record; this file pins the record contract itself.
# shellcheck disable=SC2016 # Each snippet expands in the library's shell, not here.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-merge-authority-lib)

# Run <snippet> with the library sourced the way its consumers source it, over
# a fresh state directory holding task t1 recorded for PR o/r#7.
lib() {  # <case> <snippet>
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state"
  [ -f "$home/state/t1.meta" ] || printf 'pr=https://github.com/o/r/pull/7\n' >"$home/state/t1.meta"
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" bash -c '
    . "$1/bin/fm-wake-lib.sh"
    . "$1/bin/fm-merge-authority-lib.sh"
    s=$2
    eval "$3"
  ' _ "$ROOT" "$home/state" "$2" 2>&1
}

write_record() {  # <case> <authority line> [extra line]
  local record="$TMP_ROOT/$1/state/t1.merge-authority"
  mkdir -p "${record%/*}"
  rm -f "$record"
  printf 'fm-merge-authority-v1\ngithub\ngithub.com\no/r\n7\n%s\n' "$2" >"$record"
  [ -z "${3:-}" ] || printf '%s\n' "$3" >>"$record"
  chmod 600 "$record"
}

read_t1() {  # <case> -> "<rc> <authority>"
  lib "$1" 'fm_merge_authority_read "$s" t1 github github.com o/r 7 && rc=0 || rc=$?; printf "%s %s\n" "$rc" "$FM_MERGE_AUTHORITY"'
}

test_persist_then_read_round_trips_only_for_the_same_pr() {
  local out
  out=$(lib roundtrip '
    fm_merge_authority_persist "$s" t1 "$s/t1.meta" github github.com o/r 7 away || echo persist-failed
    stat -c %a "$s/t1.merge-authority" 2>/dev/null || /usr/bin/stat -f %Lp "$s/t1.merge-authority"
    fm_merge_authority_read "$s" t1 github github.com o/r 7 && echo "same=$FM_MERGE_AUTHORITY"
    fm_merge_authority_read "$s" t1 github github.com o/r 8 || echo "other=$FM_MERGE_AUTHORITY"')
  [ "$out" = $'600\nsame=away\nother=external' ] \
    || fail "persist must write a mode-600 record that reads back only for its own PR, got: $out"
  assert_contains "$(cat "$TMP_ROOT/roundtrip/state/t1.merge-authority")" $'o/r\n7\naway' \
    "the record must carry the PR identity and the authority"
  pass "persist writes a private record that reads back as its authority only for the same PR"
}

test_persist_refuses_a_retired_value_and_a_rebound_task() {
  local out
  out=$(lib refuse '
    fm_merge_authority_persist "$s" t1 "$s/t1.meta" github github.com o/r 7 yolo || echo yolo-refused
    fm_merge_authority_persist "$s" t1 "$s/t1.meta" github github.com o/r 8 away || echo rebound-refused
    [ -e "$s/t1.merge-authority" ] || echo no-record')
  [ "$out" = $'yolo-refused\nrebound-refused\nno-record' ] \
    || fail "persist must refuse yolo and a PR other than the task's pr= record, writing nothing, got: $out"
  pass "persist never writes a retired value or an authority for a PR the task does not record"
}

test_read_accepts_retired_values_and_treats_anything_else_as_external() {
  local out
  write_record legacy-yolo yolo
  [ "$(read_t1 legacy-yolo)" = '0 yolo' ] || fail "a persisted yolo record must still be read, got: $(read_t1 legacy-yolo)"
  write_record legacy-grant away-grant
  [ "$(read_t1 legacy-grant)" = '0 away-grant' ] || fail "a persisted away-grant record must still be read"

  write_record unknown-value captain
  [ "$(read_t1 unknown-value)" = '1 external' ] || fail "an unknown authority value must read as external"
  write_record extra-line away trailing
  [ "$(read_t1 extra-line)" = '1 external' ] || fail "a record with an extra line must read as external"
  write_record shared-mode away
  chmod 644 "$TMP_ROOT/shared-mode/state/t1.merge-authority"
  [ "$(read_t1 shared-mode)" = '1 external' ] || fail "a record readable by others must read as external"
  write_record linked away
  mv "$TMP_ROOT/linked/state/t1.merge-authority" "$TMP_ROOT/linked/real"
  ln -s "$TMP_ROOT/linked/real" "$TMP_ROOT/linked/state/t1.merge-authority"
  out=$(read_t1 linked)
  [ "$out" = '1 external' ] || fail "a symlinked record must read as external, got: $out"
  mkdir -p "$TMP_ROOT/missing/state"
  [ "$(read_t1 missing)" = '1 external' ] || fail "a missing record must read as external"
  pass "read accepts the retired yolo and away-grant values and reads anything malformed or foreign as external"
}

test_remove_retires_only_the_exact_record_it_read() {
  local out
  out=$(lib remove '
    fm_merge_authority_persist "$s" t1 "$s/t1.meta" github github.com o/r 7 attended
    fm_merge_authority_read "$s" t1 github github.com o/r 7
    read_identity=$FM_MERGE_AUTHORITY_RECORD_IDENTITY
    fm_merge_authority_remove_if_matches "$s" t1 github github.com o/r 7 away "$read_identity"
    [ -e "$s/t1.merge-authority" ] && echo kept-other-authority
    fm_merge_authority_remove_if_matches "$s" t1 github github.com o/r 7 attended 0:0
    [ -e "$s/t1.merge-authority" ] && echo kept-replaced-file
    fm_merge_authority_remove_if_matches "$s" t1 github github.com o/r 7 attended "$read_identity"
    [ -e "$s/t1.merge-authority" ] || echo removed')
  [ "$out" = $'kept-other-authority\nkept-replaced-file\nremoved' ] \
    || fail "remove must keep a record with another authority or file identity and retire the one read, got: $out"
  pass "remove retires the record only when its authority and file identity match what was read"
}

test_persist_then_read_round_trips_only_for_the_same_pr
test_persist_refuses_a_retired_value_and_a_rebound_task
test_read_accepts_retired_values_and_treats_anything_else_as_external
test_remove_retires_only_the_exact_record_it_read
