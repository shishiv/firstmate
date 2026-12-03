#!/usr/bin/env bash
# Behavior tests for bin/fm-kiro-worker-background-pretool-check.sh, the Kiro
# worker PreToolUse guard that denies a shell command detaching itself from the
# turn. Every case calls the executable the way bin/fm-kiro-turnend-hook.sh
# does (a PreToolUse payload on stdin) or through --command, and asserts the
# exit status and the deny objects it prints.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

GUARD="$ROOT/bin/fm-kiro-worker-background-pretool-check.sh"
TMP_ROOT=$(fm_test_tmproot fm-kiro-worker-background-pretool-check)

check() {  # <command> [--claude] ; sets RC, OUT and ERR
  local cmd=$1
  shift
  bash "$GUARD" "$@" --command "$cmd" >"$TMP_ROOT/out" 2>"$TMP_ROOT/err" && RC=0 || RC=$?
  OUT=$(cat "$TMP_ROOT/out")
  ERR=$(cat "$TMP_ROOT/err")
}

expect_denied() {  # <command> <match named in the reason>
  check "$1"
  expect_code 2 "$RC" "a detaching command must be denied: $1"
  assert_contains "$ERR" "detaches itself from the current turn ($2, in:" \
    "the deny reason must name what detaches: $1"
}

expect_allowed() {  # <command>
  check "$1"
  expect_code 0 "$RC" "a foreground command must be allowed: $1"
  [ -z "$OUT$ERR" ] || fail "an allowed command must print nothing: $1 -> $OUT$ERR"
}

test_denies_each_way_a_command_detaches() {
  expect_denied 'make test &' 'trailing &'
  expect_denied 'make test >/tmp/test.log 2>&1 &' 'trailing &'
  expect_denied 'nohup ./build.sh' nohup
  expect_denied 'cd /tmp; nohup ./build.sh' nohup
  expect_denied 'true && setsid -f ./serve.sh' setsid
  expect_denied 'make build || setsid ./retry.sh' setsid
  expect_denied 'jobs | disown -h %1' disown
  expect_denied $'make build\nmake test &' 'trailing &'
  pass "denies a trailing &, nohup, setsid, and disown at any top-level command"
}

test_allows_foreground_commands_that_look_alike() {
  expect_allowed 'make build && make test'
  expect_allowed 'make test 2>&1 | tail -5'
  expect_allowed 'make test &>/tmp/test.log'
  expect_allowed "ssh oci 'setsid -f ./run.sh'"
  expect_allowed 'echo "nohup & disown are words here &"'
  expect_allowed 'grep -c nohup notes.txt'
  expect_allowed '[ -f a ] && echo yes || echo no'
  pass "allows &&, ||, 2>&1, &>, and the detach words inside quotes or as arguments"
}

test_reads_the_kiro_payload_and_renders_both_deny_shapes() {
  bash "$GUARD" >"$TMP_ROOT/out" 2>"$TMP_ROOT/err" <<'JSON' && RC=0 || RC=$?
{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"execute_bash","tool_input":{"command":"nohup ./build.sh"}}
JSON
  expect_code 2 "$RC" "a PreToolUse payload whose command detaches must be denied"
  assert_contains "$(cat "$TMP_ROOT/err")" '"permissionDecision":"deny"' "stderr must carry the Claude-shaped deny"
  assert_contains "$(cat "$TMP_ROOT/out")" '{"decision":"deny","reason":"[kiro-worker-background]' \
    "stdout must carry the Grok-shaped deny without --claude"

  check 'nohup ./build.sh' --claude
  expect_code 2 "$RC" "--claude keeps the deny exit status"
  [ -z "$OUT" ] || fail "--claude must keep stdout empty on deny, got: $OUT"
  assert_contains "$ERR" '"permissionDecision":"deny"' "--claude must still print the deny on stderr"
  pass "reads .tool_input.command from the PreToolUse payload and prints both deny shapes"
}

test_steps_aside_when_there_is_nothing_to_classify() {
  local payload
  for payload in '' 'not json' '{"tool_name":"read_file","tool_input":{"path":"x"}}'; do
    printf '%s' "$payload" | bash "$GUARD" >"$TMP_ROOT/out" 2>"$TMP_ROOT/err" && RC=0 || RC=$?
    expect_code 0 "$RC" "a payload with no command must be allowed: '$payload'"
    [ ! -s "$TMP_ROOT/out" ] && [ ! -s "$TMP_ROOT/err" ] \
      || fail "a payload with no command must print nothing: '$payload'"
  done
  pass "allows an empty, malformed, or command-free payload without output"
}

test_denies_each_way_a_command_detaches
test_allows_foreground_commands_that_look_alike
test_reads_the_kiro_payload_and_renders_both_deny_shapes
test_steps_aside_when_there_is_nothing_to_classify
