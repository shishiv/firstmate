#!/usr/bin/env bash
# Behavior tests for the verified kiro-cli adapter across every kind.
#
# The facts pinned here are the ones a kiro-cli release could silently change and
# the ones a wrong guess would make dangerous:
#   1. kiro-cli publishes no harness-identity marker (the KIRO_* env family is
#      inheritable environment state, not identity), so detection is ancestry
#      alone on the anchored process names `kiro-cli` and the inner
#      `kiro-cli-chat`. The anchored match must never claim unrelated commands
#      (kiroshi, a bare bun), and a structural kiro-cli ancestor must outrank a
#      retained or inherited CLAUDECODE.
#   2. Control: interrupt is a single Escape (a single Ctrl+C does NOT quit the
#      new TUI), no clear key, no cancellation ack source, exit is /quit.
#  3. Kind coverage: kiro-cli runs ships, scouts, AND secondmates, because it
#      carries a verified primary supervision protocol
#      (docs/supervision-protocols/kiro-cli.md).
#   4. The launch is the INTERACTIVE steerable TUI carrying the brief via a
#      firstmate-encoded positional query with the trust flag (`-a` on V3,
#      `--trust-all-tools` on the explicit V2 fallback), Kiro's default agent
#      on V3 for every kind (no --agent), and per-task
#      KIRO_HOME/KIRO_DATA_DIR/KIRO_CHAT_LOG_FILE, with foreign markers cleared
#      and the worktree isolated; it is NOT --no-interactive and it does NOT
#      type a pointer into the composer.
#   5. The turn-end signal is the TRACKED, firstmate-owned adapter
#      (bin/fm-kiro-turnend-hook.sh), never editing a captain-shared file.
#      Every Firstmate-owned hook command reaches it from any folder without
#      launcher environment, so a session resumed with plain kiro-cli keeps its
#      hooks. Its turn-ended touch fires only through a matching isolated-home
#      pointer plus registry token, a resumed worker writes busy state only
#      under its own recorded conversation, a resumed primary retakes only a
#      dead owner's lock, and its PRIMARY re-arm runs only in primary scope
#      without holding the turn end.
#   6. The launch gate refuses a rendered trust dialog (whose default is
#      "No, exit") without ever pressing Enter, and confirms a live TUI.
#   7. Busy state is the pinned rendered-tail fallback alone (nothing armed,
#      because no push writer could clear a seeded record), scoped to
#      harness=kiro-cli, busy on its anchors and unknown when they scroll out.
#      The lines Kiro prints once its KAS agent process exited classify the task
#      dead ahead of any record, in the last 12 rows of its tail only.
#   8. --model and --effort ride the launch (effort accepts the full
#      low|medium|high|xhigh|max vocabulary natively).
#   9. Teardown removes every kiro-cli artifact and the .fm-kiro-turnend pointer
#      is excluded from the unlanded-work dirty check.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# bin/fm-harness.sh checks verified ENV markers before ancestry. A suite run
# from inside another harness inherits those markers, which outrank the fake
# ancestry the detection cases set up. Drop the ambient markers so the asserted
# verdict does not depend on which harness launched the suite.
# A suite run from a Firstmate-launched Kiro worker also inherits that worker's
# request recording, which would make the worker tool check's plain session look
# like one Firstmate started.
unset CLAUDECODE PI_CODING_AGENT FM_PI_HARNESS GROK_AGENT CURSOR_AGENT CURSOR_INVOKED_AS \
  ATLASSIAN_AGENT_TYPE ROVODEV_CLI GEMINI_CLI AGENT FM_OMP_HARNESS KIRO_SESSION_ID \
  KIRO_DUMP_REQUESTS KIRO_DUMP_REQUESTS_DIR

# shellcheck source=/dev/null
. "$ROOT/bin/fm-control-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-busy-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-composer-lib.sh"

HARNESS="$ROOT/bin/fm-harness.sh"
SPAWN="$ROOT/bin/fm-spawn.sh"
export ROOT_FIXTURES="$ROOT/tests/fixtures"
TEARDOWN="$ROOT/bin/fm-teardown.sh"
TMP_ROOT=$(fm_test_tmproot fm-kiro-harness)

NODE_BIN=$(command -v node) || fail "test needs node"
NODE_BIN_DIR=$(dirname "$NODE_BIN")
BASE_PATH=${FM_TEST_BASE_PATH:-$NODE_BIN_DIR:/usr/bin:/bin:/usr/sbin:/sbin}

# --- detection --------------------------------------------------------------

test_kiro_ancestry_detects_the_native_and_inner_command_names() {
  local fakebin out
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-native")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' "${FAKE_PS_COMM:?}"; exit 0 ;;
  *"args="*) printf '%s\n' "${FAKE_PS_ARGS:-}"; exit 0 ;;
  *"ppid="*) printf '%s\n' 1; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"
  out=$(FAKE_PS_COMM=kiro-cli FAKE_PS_ARGS='kiro-cli chat -a' PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" = kiro-cli ] \
    || fail "a natively-named kiro-cli command must be detected by ancestry, got '$out'"
  out=$(FAKE_PS_COMM=kiro-cli-chat FAKE_PS_ARGS='kiro-cli-chat chat' PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" = kiro-cli ] \
    || fail "the inner kiro-cli-chat wrapper must be detected as kiro-cli, got '$out'"
  pass "fm-harness.sh: ancestry detects the kiro-cli and kiro-cli-chat names"
}

test_kiro_ancestry_rejects_unrelated_mentions() {
  local fakebin out
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-negatives")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' "${FAKE_PS_COMM:?}"; exit 0 ;;
  *"args="*) printf '%s\n' "${FAKE_PS_ARGS:-}"; exit 0 ;;
  *"ppid="*) printf '%s\n' 1; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"
  out=$(FAKE_PS_COMM=kiroshi FAKE_PS_ARGS='kiroshi --serve' PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" != kiro-cli ] \
    || fail "an unrelated kiroshi command must not detect kiro-cli, got '$out'"
  # A bun frame is matched ONLY by a kiro-cli install-tree path component,
  # because a bare `bun` is also omp's and Pi's interpreter. Another bun's
  # script path must never be read as kiro-cli, while kiro's own interposed
  # bundle frame must be (that is what keeps the lock ancestry run contiguous).
  out=$(FAKE_PS_COMM=bun FAKE_PS_ARGS='bun /home/x/.bun/bin/pi-coding-agent/dist/cli.js' PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" != kiro-cli ] \
    || fail "a non-kiro bun interpreter (Pi's) must not detect kiro-cli, got '$out'"
  out=$(FAKE_PS_COMM=bun FAKE_PS_ARGS='bun /home/x/.local/share/kiro-cli/tui.js chat -a' PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" = kiro-cli ] \
    || fail "kiro-cli's own interposed bun bundle frame must detect kiro-cli, got '$out'"
  pass "fm-harness.sh: ancestry rejects unrelated kiro mentions and a foreign bun"
}

test_kiro_env_family_does_not_claim_identity_and_ancestry_outranks_claudecode() {
  local fakebin out
  # The KIRO_* family is inheritable, so it must never promote to a kiro-cli
  # identity the way GEMINI_CLI does for gemini: with no kiro-cli ancestry a
  # retained KIRO_SESSION_ID changes nothing.
  fakebin=$(fm_fakebin "$TMP_ROOT/env-only")
  fm_fake_blind_ancestry "$fakebin"
  out=$(KIRO_SESSION_ID=abc KIRO_VERSION=2.22.1 PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" != kiro-cli ] \
    || fail "an inherited KIRO_* env family must never claim the kiro-cli identity, got '$out'"
  # Drive the hazard the other way: kiro-cli does not clear an inherited
  # CLAUDECODE, so a structural kiro-cli ancestor must still outrank the
  # retained marker rather than being renamed away from it.
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-claude")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' kiro-cli; exit 0 ;;
  *"args="*) printf '%s\n' 'kiro-cli chat -a'; exit 0 ;;
  *"ppid="*) printf '%s\n' 1; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"
  out=$(CLAUDECODE=1 PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" = kiro-cli ] \
    || fail "a structural kiro-cli ancestor must outrank an inherited CLAUDECODE, got '$out'"
  pass "fm-harness.sh: KIRO_* never claims identity; a kiro-cli ancestor outranks CLAUDECODE"
}

test_kiro_is_in_the_session_lock_vocabulary() {
  # A session running on kiro-cli must be able to acquire this home's lock, so
  # its names are in the session-lock command vocabulary (exercised through the
  # public matcher, not by asserting source bytes).
  local out
  out=$(bash -c '. "$0/bin/fm-session-lock-lib.sh"
    fm_harness_process_matches kiro-cli "kiro-cli chat -a" && echo native
    fm_harness_process_matches kiro-cli-chat "kiro-cli-chat chat" && echo inner
    fm_harness_process_matches kiroshi "kiroshi --serve" || echo kiroshi-rejected' "$ROOT")
  assert_contains "$out" native "session-lock vocabulary must accept kiro-cli"
  assert_contains "$out" inner "session-lock vocabulary must accept kiro-cli-chat"
  assert_contains "$out" kiroshi-rejected "session-lock vocabulary must reject unrelated kiroshi"
  pass "fm-session-lock-lib: kiro-cli names are in the lock vocabulary, kiroshi is not"
}

test_kiro_detection_and_lock_agree_at_shallow_and_deep_vantages() {
  # A tool call runs a frame or two below kiro-cli, while a Kiro hook reaches
  # bin/fm-harness.sh through the hook shell, this adapter, the session-start
  # runner, the digest, and command substitutions - more than eight frames
  # down. Detection and the session lock must name the same kiro-cli session
  # from both, so a real process chain (a copied bash named kiro-cli, then
  # genuine nested shells) is walked by the shipped scripts with no ps fake.
  local dir fakebin probe depth out kiro_pid
  dir="$TMP_ROOT/anc-depth"
  fakebin=$(fm_fakebin "$dir")
  cp "$(command -v bash)" "$fakebin/kiro-cli"
  probe="$dir/probe.sh"
  cat > "$probe" <<'SH'
#!/usr/bin/env bash
printf 'detect=%s\n' "$("$FM_TEST_ROOT/bin/fm-harness.sh")"
. "$FM_TEST_ROOT/bin/fm-session-lock-lib.sh"
printf 'anchor=%s\n' "$(fm_session_lock_anchor_pid)"
SH
  for depth in 0 10; do
    out=$(FM_TEST_ROOT="$ROOT" "$fakebin/kiro-cli" -c \
      "printf 'kiro=%s\n' \"\$\$\"; $(fm_nested_bash_command "$depth" "bash '$probe'"); true")
    kiro_pid=$(printf '%s\n' "$out" | sed -n 's/^kiro=//p')
    assert_contains "$out" "detect=kiro-cli" \
      "detection $depth shells below kiro-cli must name kiro-cli, got: $out"
    assert_contains "$out" "anchor=$kiro_pid" \
      "the session lock $depth shells below kiro-cli must anchor on its pid, got: $out"
  done
  pass "fm-harness.sh and the session lock agree on kiro-cli from a tool call and from a deep hook"
}

# --- control ----------------------------------------------------------------

test_kiro_control_mechanics_are_the_verified_ones() {
  fm_control_harness_supported kiro-cli || fail "kiro-cli must be a supported control harness"
  [ "$(fm_control_harness_family kiro-cli)" = kiro-cli ] || fail "kiro-cli must map to its own family"
  fm_control_harness_supports_kind kiro-cli scout || fail "kiro-cli must run scouts"
  fm_control_harness_supports_kind kiro-cli ship || fail "kiro-cli must run ships"
  fm_control_harness_supports_kind kiro-cli secondmate \
    || fail "kiro-cli must run secondmates (it has a verified primary supervision protocol)"
  [ "$(fm_control_interrupt_key kiro-cli)" = Escape ] || fail "kiro-cli must interrupt on Escape"
  [ "$(fm_control_interrupt_repeat kiro-cli)" = 1 ] || fail "kiro-cli must interrupt on a single press"
  [ -z "$(fm_control_interrupt_clear_key kiro-cli)" ] || fail "kiro-cli must need no clear key"
  [ "$(fm_control_interrupt_ack_source kiro-cli)" = none ] || fail "kiro-cli must have no ack source"
  [ "$(fm_control_exit_command kiro-cli)" = /quit ] || fail "kiro-cli must exit on /quit"
  pass "fm-control-lib: kiro-cli mechanics are Escape once, no clear key, /quit, all kinds"
}

test_kiro_control_wiring_and_token_paths() {
  local wiring token auth
  wiring=$(fm_control_harness_wiring_paths kiro-cli /wt /state k1 | tr '
' ' ')
  assert_contains "$wiring" "/wt/.fm-kiro-turnend" "wiring must list the worktree pointer"
  assert_contains "$wiring" "/state/k1.kiro-home/.fm-kiro-turnend" "wiring must list the isolated-home pointer"
  assert_contains "$wiring" "/state/k1.kiro-turnend-token" "wiring must list the state token"
  assert_contains "$wiring" "/wt/.kiro/agents/firstmate-kiro-k1.json"     "wiring must list the task-specific V3 project agent"
  assert_contains "$wiring" "/wt/.kiro/hooks/fm-firstmate-k1.json"     "wiring must list the task-specific V3 project hook"
  assert_contains "$wiring" "/wt/.kiro/agents/firstmate-oracle-k1.json"     "wiring must list the task-specific V3 oracle agent"
  token=$(fm_control_harness_turnend_token_path kiro-cli /state k1)
  [ "$token" = "/state/k1.kiro-turnend-token" ] || fail "token path wrong: '$token'"
  auth=$(fm_control_harness_turnend_auth_path kiro-cli fm.abc123def456)
  [ -z "$auth" ] || fail "kiro-cli auth path must be empty (registry is inside the per-task KIRO_HOME), got '$auth'"
  pass "fm-control-lib: Kiro wiring includes project-scoped V3 files and isolated-home token files"
}

# --- composer ---------------------------------------------------------------

test_kiro_idle_placeholder_is_exact_and_harness_scoped() {
  local esc caps idle typed v3 old out
  esc=$(printf '\033')
  caps=$'styled=1\ncursor=1\nidentity=1\nrows=0'
  idle="${esc}[38;2;158;158;158m› ask a question or describe a task ↵${esc}[0m"
  typed="${esc}[38;2;230;230;230m› continue with the implementation${esc}[0m"
  out=$(fm_composer_classify_screen "$caps" "$idle" 0 '' kiro-cli)
  [ "$out" = empty ] || fail "a Kiro-attributed idle placeholder must read empty, got '$out'"
  out=$(fm_composer_classify_screen "$caps" "$typed" 0 '' kiro-cli)
  [ "$out" = pending ] || fail "real Kiro composer text must stay pending, got '$out'"
  out=$(fm_composer_classify_screen "$caps" "$idle" 0 '' codex)
  [ "$out" = pending ] || fail "another harness typing Kiro's phrase must stay pending, got '$out'"
  v3=$'› ask a question or describe a task ↵\n /sessions to resume · /copy to clipboard'
  old=$'› ask a question or describe a task ↵\n /copy to clipboard'
  out=$(fm_composer_classify_screen $'styled=0\ncursor=0\nidentity=0\nrows=20' "$v3" '' '' kiro-cli)
  [ "$out" = empty ] || fail "Kiro V3's helper footer must not become wrapped input, got '$out'"
  out=$(fm_composer_classify_screen $'styled=0\ncursor=0\nidentity=0\nrows=20' "$old" '' '' kiro-cli)
  [ "$out" = empty ] || fail "Kiro's pre-V3 bare helper footer must not become wrapped input, got '$out'"
  pass "fm-composer-lib: Kiro's exact idle placeholder is empty only with its recorded harness"
}

# --- busy state -------------------------------------------------------------

test_kiro_busy_tail_needs_a_pinned_anchor() {
  printf 'working\nThinking... (esc to cancel)\n' | fm_busy_kiro_tail_busy \
    || fail "the Thinking (esc to cancel) footer must read busy"
  printf '> Kiro is working · Type to steer · Ctrl+S to queue\n' | fm_busy_kiro_tail_busy \
    || fail "the 'Kiro is working' status line must read busy"
  printf 'idle\n› ask a question or describe a task ↵\n' | fm_busy_kiro_tail_busy \
    && fail "the idle placeholder must not read busy" || true
  printf 'the model wrote the word thinking in prose\n>\n' | fm_busy_kiro_tail_busy \
    && fail "echoed prose mentioning thinking must not read busy" || true
  FM_BUSY_KIRO_REGEX='never-idle-marker' bash -c '. "$0/bin/fm-busy-lib.sh"; printf "idle\n" | fm_busy_kiro_tail_busy' "$ROOT" \
    && fail "an idle pane must not read busy even under an override" || true
  FM_BUSY_KIRO_REGEX='idle' bash -c '. "$0/bin/fm-busy-lib.sh"; printf "idle\n" | fm_busy_kiro_tail_busy' "$ROOT" \
    || fail "FM_BUSY_KIRO_REGEX override must be honored"
  pass "fm-busy-lib: only the pinned kiro-cli anchors carry the busy verdict (with override)"
}

test_kiro_busy_signatures_are_harness_scoped() {
  printf 'Kiro is working\n' | fm_busy_lines_match kiro-cli \
    || fail "harness=kiro-cli must match its own 'Kiro is working' token"
  printf 'Kiro is working\n' | fm_busy_lines_match grok \
    && fail "harness=grok must never borrow kiro-cli's token" || true
  printf 'Kiro is working\n' | fm_busy_lines_match kimi \
    && fail "harness=kimi must never borrow kiro-cli's token" || true
  printf 'Ctrl+c:cancel\n' | fm_busy_lines_match kiro-cli \
    && fail "harness=kiro-cli must never borrow grok's token" || true
  printf 'Kiro is working\n' | fm_busy_lines_match spaceship \
    && fail "an unverified harness must match nothing" || true
  pass "fm-composer-lib: kiro-cli delivery signatures never cross harnesses"
}

test_kiro_classify_busy_on_anchor_unknown_when_scrolled_out() {
  local statedir busy scrolled
  statedir="$TMP_ROOT/classify"; mkdir -p "$statedir"
  busy=$(fm_busy_classify tmux fake:win kiro-cli kiro-case-1 "$statedir" 'streaming reply
Thinking... (esc to cancel)')
  [ "$busy" = "busy kiro-regex" ] || fail "a busy tail must classify busy kiro-regex, got '$busy'"
  scrolled=$(fm_busy_classify tmux fake:win kiro-cli kiro-case-2 "$statedir" 'reply landed
› ask a question or describe a task ↵')
  [ "$scrolled" = "unknown kiro-regex" ] \
    || fail "a scrolled-out marker must classify unknown kiro-regex (never idle), got '$scrolled'"
  pass "fm-busy-lib: kiro-cli classifies busy on its anchor and unknown without it"
}

test_kiro_classify_dead_agent_outranks_a_busy_record() {
  local statedir gen dead out
  statedir="$TMP_ROOT/classify-dead"; mkdir -p "$statedir"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$statedir" kiro-dead-1) || fail "could not arm a busy generation"
  "$ROOT/bin/fm-busy-event.sh" apply "$statedir" kiro-dead-1 busy --gen "$gen" \
    --source kiro-hook --event user-prompt-submit || fail "could not record a busy turn"
  out=$(fm_busy_classify tmux fake:win kiro-cli kiro-dead-1 "$statedir" 'streaming reply')
  [ "$out" = "busy kiro-hook" ] || fail "the control record must read busy kiro-hook, got '$out'"

  dead=$'KAS agent process exited unexpectedly (code 137)\nKiro not initialized'
  out=$(fm_busy_classify tmux fake:win kiro-cli kiro-dead-1 "$statedir" "$dead")
  [ "$out" = "dead kiro-agent-exited" ] || fail "both Kiro lines must classify dead over a busy record, got '$out'"
  out=$(fm_busy_classify tmux fake:win kiro-cli kiro-dead-1 "$statedir" 'KAS agent process exited unexpectedly (code 1)')
  [ "$out" = "dead kiro-agent-exited" ] || fail "the exit error alone must classify dead, got '$out'"
  out=$(fm_busy_classify tmux fake:win kiro-cli kiro-dead-1 "$statedir" $'\n\nkiro not initialized\n\n')
  [ "$out" = "dead kiro-agent-exited" ] || fail "the init error alone, in any case and among blank rows, must classify dead, got '$out'"

  out=$(fm_busy_classify tmux fake:win kiro-cli kiro-dead-1 "$statedir" "$dead"$'\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12')
  [ "$out" = "busy kiro-hook" ] || fail "lines pushed out of the last 12 rows must leave the record in charge, got '$out'"
  out=$(fm_busy_classify tmux fake:win claude kiro-dead-1 "$statedir" "$dead")
  case "$out" in dead*) fail "another harness must never read dead from Kiro's lines, got '$out'" ;; esac
  pass "fm-busy-lib: Kiro's dead-agent lines classify dead over a busy record, in the last 12 rows and for kiro-cli only"
}

test_kiro_semantic_busy_source_is_registered() {
  local trusted
  trusted=$(fm_busy_sources_for_harness kiro-cli)
  case " $trusted " in *" kiro-hook "*) ;; *) fail "kiro-cli does not trust kiro-hook: '$trusted'" ;; esac
  case " $trusted " in *" fm-spawn "*) ;; *) fail "kiro-cli lost firstmate-owned seed trust: '$trusted'" ;; esac
  pass "fm-busy-lib: kiro-cli trusts its generation-bound hook writer"
}

test_kiro_hooks_drive_semantic_busy_idle_and_progress() {
  local id rec state kh hook gen out new_gen manifest busy_event
  id="kiro-semantic-z5-$$"
  rec=$(make_kiro_spawn_case semantic "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1
  state="$HOME_DIR/state"
  kh="$state/$id.kiro-home"
  hook="$ROOT/bin/fm-kiro-turnend-hook.sh"
  busy_event="$ROOT/bin/fm-busy-event.sh"
  gen=$(cat "$state/$id.busy-gen" 2>/dev/null) || fail "Kiro spawn did not arm a busy generation"
  out=$(fm_busy_classify tmux fake:win kiro-cli "$id" "$state" 'no rendered anchors')
  [ "$out" = "busy fm-spawn" ] || fail "spawn seed must be semantic busy, got '$out'"

  manifest="$WT_DIR/.kiro/hooks/fm-firstmate-$id.json"
  [ -f "$manifest" ] && [ ! -L "$manifest" ] || fail "the worker hook must be a regular file copied from the isolated home"
  node -e '
    const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));
    const got=j.hooks.map(h => h.trigger).sort().join(",");
    if(got !== "PostToolUse,PreToolUse,Stop,UserPromptSubmit") {
      console.error(got); process.exit(1);
    }
  ' "$manifest" || fail "V3 project hook manifest lost a semantic lifecycle trigger"

  # This session already passed the worker tool check.
  printf 'sess_semantic read_file\n' > "$kh/.fm-kiro-tools-ok"
  drive_kiro_hook() {  # <event> <generation>
    local event=$1 event_gen=$2
    printf '{"session_id":"sess_semantic","hook_event_name":"%s","cwd":"%s"}
' "$event" "$WT_DIR" |       (cd "$WT_DIR" && FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$state"         KIRO_HOME="$kh" KIRO_WORKSPACE_ROOT="$WT_DIR"         FM_KIRO_TASK_ID="$id" FM_KIRO_STATE="$state" FM_KIRO_BUSY_GEN="$event_gen"         bash "$hook")
  }

  rm -f "$state/$id.turn-ended"
  drive_kiro_hook Stop "$gen"
  out=$(fm_busy_classify tmux fake:win kiro-cli "$id" "$state" 'Kiro is working')
  [ "$out" = "idle kiro-hook" ] || fail "Stop must close semantic state, got '$out'"
  assert_present "$state/$id.turn-ended" "Stop must retain the watcher notification"

  drive_kiro_hook UserPromptSubmit "$gen"
  out=$(fm_busy_classify tmux fake:win kiro-cli "$id" "$state" 'idle screen')
  [ "$out" = "busy kiro-hook" ] || fail "UserPromptSubmit must open semantic busy, got '$out'"
  rm -f "$state/$id.progress"
  drive_kiro_hook PreToolUse "$gen"
  assert_present "$state/$id.progress" "PreToolUse must publish native progress"
  rm -f "$state/$id.progress"
  drive_kiro_hook PostToolUse "$gen"
  assert_present "$state/$id.progress" "PostToolUse must publish native progress"
  drive_kiro_hook Stop "$gen"
  out=$(fm_busy_classify tmux fake:win kiro-cli "$id" "$state" 'Kiro is working')
  [ "$out" = "idle kiro-hook" ] || fail "final Stop must win over rendered busy text, got '$out'"

  rm -f "$state/$id.busy-state"
  out=$(fm_busy_classify tmux fake:win kiro-cli "$id" "$state" 'Kiro is working')
  [ "$out" = "unknown missing" ]     || fail "an armed task with a missing record must not demote to kiro-regex, got '$out'"

  new_gen=$("$busy_event" arm "$state" "$id") || fail "Kiro generation replacement failed"
  drive_kiro_hook UserPromptSubmit "$gen"
  out=$(fm_busy_classify tmux fake:win kiro-cli "$id" "$state" 'idle screen')
  [ "$out" = "busy fm-spawn" ]     || fail "a stale hook changed the replacement generation, got '$out' (new $new_gen)"
  pass "Kiro hooks report semantic busy/idle/progress and reject stale generations"
}

# A worker's PreToolUse must deny a shell command that backgrounds itself
# (data/done-archive.md's 28/09 retro, "censo R4": build-mingw.sh ran with &
# against the brief) rather than only telling it not to in prose.
test_kiro_pretool_denies_a_backgrounded_worker_command() {
  local id rec state kh hook gen rc out
  id="kiro-background-z6-$$"
  rec=$(make_kiro_spawn_case background "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1
  state="$HOME_DIR/state"
  kh="$state/$id.kiro-home"
  hook="$ROOT/bin/fm-kiro-turnend-hook.sh"
  gen=$(cat "$state/$id.busy-gen" 2>/dev/null) || fail "Kiro spawn did not arm a busy generation"

  # This session already passed the worker tool check.
  printf 'sess_background read_file\n' > "$kh/.fm-kiro-tools-ok"
  drive_kiro_pretool() {  # <command>
    local cmd=$1
    printf '{"session_id":"sess_background","hook_event_name":"PreToolUse","cwd":"%s","tool_input":{"command":"%s"}}
' "$WT_DIR" "$cmd" |       (cd "$WT_DIR" && FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$state"         KIRO_HOME="$kh" KIRO_WORKSPACE_ROOT="$WT_DIR"         FM_KIRO_TASK_ID="$id" FM_KIRO_STATE="$state" FM_KIRO_BUSY_GEN="$gen"         bash "$hook") 2>&1
  }

  rm -f "$state/$id.progress"
  out=$(drive_kiro_pretool 'bin/build-mingw.sh --release &'); rc=$?
  [ "$rc" -eq 2 ] || fail "a trailing & worker command should be denied, got exit $rc"
  assert_contains "$out" "detaches itself from the current turn" "the deny reason must name self-detachment"
  assert_absent "$state/$id.progress" "a denied PreToolUse call must not record progress for work that never ran"

  rm -f "$state/$id.progress"
  out=$(drive_kiro_pretool 'nohup bin/build-mingw.sh --release'); rc=$?
  [ "$rc" -eq 2 ] || fail "a nohup worker command should be denied, got exit $rc"

  rm -f "$state/$id.progress"
  drive_kiro_pretool 'make build && make test' >/dev/null; rc=$?
  [ "$rc" -eq 0 ] || fail "an ordinary foreground worker command should be allowed, got exit $rc"
  assert_present "$state/$id.progress" "an allowed PreToolUse call must still publish native progress"
  pass "Kiro PreToolUse denies a self-detaching worker command before recording progress"
}

# A ship's PreToolUse refuses a tool call that names a credential file of its
# home or kills processes broadly, in its own session and in a sub-agent's,
# while a second mate keeps its access. A guard that cannot run refuses the call
# and reports the ship's own session once.
test_kiro_pretool_worker_guard_refuses_credentials_and_broad_kills() {
  local id rec guard_state kh hook gen rc out fx worker oracle secret broken
  id="kiro-guard-z10-$$"
  rec=$(make_kiro_spawn_case guard "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1
  guard_state="$HOME_DIR/state"
  kh="$guard_state/$id.kiro-home"
  hook="$ROOT/bin/fm-kiro-turnend-hook.sh"
  gen=$(cat "$guard_state/$id.busy-gen" 2>/dev/null) || fail "Kiro spawn did not arm a busy generation"
  secret="$HOME_DIR/config/prod-db.env"
  printf 'DATABASE_URL=postgres://prod\n' > "$secret"
  fx="$ROOT/tests/fixtures/kiro-3.10.0-subagent"
  worker=sess_3b32f0ef-4cb0-4186-b012-73471dbb793c
  oracle=sess_36e2a9c6-4950-417b-8f0c-e9b9fb86c548
  cp -R "$fx/kiro-home/sessions" "$kh/" || fail "could not seed the kiro-cli 3.10.0 session records"
  printf '%s read_file\n' "$worker" > "$kh/.fm-kiro-tools-ok"
  drive_kiro_guard() {  # <session> <tool> <tool-input-json> [<dir to put first on PATH>]
    printf '{"session_id":"%s","hook_event_name":"PreToolUse","cwd":"%s","tool_name":"%s","tool_input":%s}\n' "$1" "$WT_DIR" "$2" "$3" |
      (cd "$WT_DIR" && env FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$guard_state" \
        KIRO_HOME="$kh" KIRO_WORKSPACE_ROOT="$WT_DIR" \
        FM_KIRO_TASK_ID="$id" FM_KIRO_STATE="$guard_state" FM_KIRO_BUSY_GEN="$gen" \
        KIRO_DUMP_REQUESTS=1 PATH="${4:+$4:}$FAKEBIN_DIR:$BASE_PATH" bash "$hook") 2>&1
  }

  : > "$guard_state/$id.status"
  rm -f "$guard_state/$id.progress"
  out=$(drive_kiro_guard "$worker" read_file "{\"path\":\"$secret\"}"); rc=$?
  [ "$rc" -eq 2 ] || fail "a ship's read of its home's credential file must be refused, got exit $rc: $out"
  assert_contains "$out" "names $secret, a Firstmate credential file" "the refusal must name the file"
  assert_absent "$guard_state/$id.progress" "a refused call must not record progress for work that never ran"
  out=$(drive_kiro_guard "$worker" execute_bash '{"command":"pkill -f leitor-cego.sh"}'); rc=$?
  [ "$rc" -eq 2 ] || fail "a ship's pkill must be refused, got exit $rc: $out"
  assert_contains "$out" "kills processes by name, pattern, or port" "the refusal must name the broad kill"
  out=$(drive_kiro_guard "$oracle" read_file "{\"path\":\"$secret\"}"); rc=$?
  [ "$rc" -eq 2 ] || fail "the ship's sub-agent must be refused the same read, got exit $rc: $out"
  out=$(drive_kiro_guard "$worker" execute_bash '{"command":"make test"}'); rc=$?
  [ "$rc" -eq 0 ] || fail "an ordinary ship command must still run, got exit $rc: $out"
  [ ! -s "$guard_state/$id.status" ] || fail "a refusal is the worker's to act on and must not write its status: $(cat "$guard_state/$id.status")"

  broken="$CASE_DIR/broken-node"
  mkdir -p "$broken"
  printf '#!/bin/sh\nexit 1\n' > "$broken/node"
  chmod +x "$broken/node"
  out=$(drive_kiro_guard "$worker" execute_bash '{"command":"make test"}' "$broken"); rc=$?
  [ "$rc" -eq 2 ] || fail "a ship whose guard cannot run must be refused, got exit $rc: $out"
  assert_contains "$out" "the worker guard policy failed" "the refusal must say why the guard could not run"
  drive_kiro_guard "$worker" execute_bash '{"command":"make test"}' "$broken" >/dev/null
  drive_kiro_guard "$oracle" execute_bash '{"command":"make test"}' "$broken" >/dev/null
  [ "$(grep -c '^blocked' "$guard_state/$id.status")" -eq 1 ] \
    || fail "a guard that cannot run must report the ship's own session once: $(cat "$guard_state/$id.status")"
  assert_contains "$(cat "$guard_state/$id.status")" "kiro worker session $worker stopped: [worker-guard] the worker guard policy failed" \
    "firstmate must be told why the ship stopped"

  printf 'kind=secondmate\n' >> "$guard_state/$id.meta"
  out=$(drive_kiro_guard "$worker" read_file "{\"path\":\"$secret\"}"); rc=$?
  [ "$rc" -eq 0 ] || fail "a second mate's read of its home's credential file must run, got exit $rc: $out"
  pass "Kiro PreToolUse refuses a ship's and its sub-agent's credential read and broad kill, and a second mate keeps its access"
}

# A V3 ship runs on Kiro's default agent, and its first tool call checks the
# tool list Kiro actually sent the model against the tools the worker cannot do
# without. The list a generated agent of CLI aliases produced on kiro-cli 2.32.0
# (no read, list, or search tool) must stop the worker with a message naming the
# missing tools; a full list passes once per session and is not re-read.
test_kiro_worker_tool_check_stops_a_session_without_its_tools() {
  local id rec state kh hook gen rc out
  id="kiro-tools-z7-$$"
  rec=$(make_kiro_spawn_case tools "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1
  state="$HOME_DIR/state"
  kh="$state/$id.kiro-home"
  hook="$ROOT/bin/fm-kiro-turnend-hook.sh"
  gen=$(cat "$state/$id.busy-gen" 2>/dev/null) || fail "Kiro spawn did not arm a busy generation"
  assert_contains "$(cat "$HOME_DIR/data/$id/launch-brief.md")" "Call invoke_sub_agent with name firstmate-oracle-$id" \
    "a Kiro ship's launch brief must carry its oracle rule"
  assert_contains "$(cat "$HOME_DIR/data/$id/launch-brief.md")" "# Kiro turn limit" \
    "a Kiro ship's launch brief must tell it about Kiro's turn limit"

  write_kiro_request() {  # <session> <tool>...
    local session=$1 tools
    shift
    tools=$(printf '%s\n' "$@" | jq -R '{toolSpecification: {name: .}}' | jq -s -c .)
    mkdir -p "$kh/requests/$session"
    printf '{"request":{"conversationState":{"currentMessage":{"userInputMessage":{"userInputMessageContext":{"tools":%s}}}}}}\n' "$tools" \
      > "$kh/requests/$session/0000-1.json"
  }
  drive_kiro_tool_call() {  # <session> [<dump-env>]
    printf '{"session_id":"%s","hook_event_name":"PreToolUse","cwd":"%s","tool_name":"read_file","tool_input":{"path":"x"}}\n' "$1" "$WT_DIR" |
      (cd "$WT_DIR" && env FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$state" \
        KIRO_HOME="$kh" KIRO_WORKSPACE_ROOT="$WT_DIR" \
        FM_KIRO_TASK_ID="$id" FM_KIRO_STATE="$state" FM_KIRO_BUSY_GEN="$gen" \
        ${2:+KIRO_DUMP_REQUESTS=1 KIRO_DUMP_REQUESTS_DIR="$kh/requests"} PATH="$FAKEBIN_DIR:$BASE_PATH" \
        bash "$hook") 2>&1
  }

  : > "$state/$id.status"
  write_kiro_request sess_alias code disclose_context execute_bash fs_write invoke_sub_agent web_fetch
  out=$(drive_kiro_tool_call sess_alias dump); rc=$?
  [ "$rc" -eq 2 ] || fail "a session without its read tool must be stopped, got exit $rc"
  assert_contains "$out" "lacks required tools: read_file;" \
    "the stop message must name every missing tool"
  assert_contains "$(cat "$state/$id.status")" "blocked [at=" "firstmate must be told the worker was stopped"
  assert_contains "$(cat "$state/$id.status")" "lacks required tools: read_file;" \
    "the blocked status must name the missing tools"
  drive_kiro_tool_call sess_alias dump >/dev/null; rc=$?
  [ "$rc" -eq 2 ] || fail "every later tool call of a stopped session must be denied too, got exit $rc"
  [ "$(grep -c '^blocked' "$state/$id.status")" -eq 1 ] || fail "a stopped session must report once, not per tool call"

  out=$(drive_kiro_tool_call sess_norecord dump); rc=$?
  [ "$rc" -eq 2 ] || fail "a session whose request record is missing must be stopped, got exit $rc"
  assert_contains "$out" "wrote no request record" "a missing request record must be named, not passed silently"

  # Kiro rewrites a request record in place, truncating it and writing it
  # whole, so the first tool call can read it empty or cut short.
  : > "$state/$id.status"
  mkdir -p "$kh/requests/sess_rewrite"
  printf '{"request":{"conversationState":' > "$kh/requests/sess_rewrite/0000-1.json"
  (sleep 0.4; write_kiro_request sess_rewrite read_file execute_bash fs_write invoke_sub_agent) &
  out=$(drive_kiro_tool_call sess_rewrite dump); rc=$?
  wait
  [ "$rc" -eq 0 ] || fail "a request record Kiro finishes rewriting during the check must pass, got exit $rc: $out"
  [ ! -s "$state/$id.status" ] || fail "a record read mid-rewrite must not stop the worker: $(cat "$state/$id.status")"
  mkdir -p "$kh/requests/sess_empty"
  : > "$kh/requests/sess_empty/0000-1.json"
  (sleep 0.4; write_kiro_request sess_empty read_file execute_bash fs_write invoke_sub_agent) &
  drive_kiro_tool_call sess_empty dump >/dev/null; rc=$?
  wait
  [ "$rc" -eq 0 ] || fail "a request record read empty mid-rewrite must pass once Kiro writes it, got exit $rc"
  mkdir -p "$kh/requests/sess_cut"
  printf '{"request":{"conversationState":' > "$kh/requests/sess_cut/0000-1.json"
  out=$(drive_kiro_tool_call sess_cut dump); rc=$?
  [ "$rc" -eq 2 ] || fail "a request record that stays cut short must stop the worker, got exit $rc"
  assert_contains "$out" "could not be read as a Kiro request" "an unreadable request record must be named"
  assert_contains "$(cat "$state/$id.status")" "could not be read as a Kiro request" \
    "firstmate must be told the record stayed unreadable"
  write_kiro_request sess_full read_file list_directory file_search grep_search fs_write fs_append str_replace delete_file execute_bash code web_fetch remote_web_search invoke_sub_agent
  rm -f "$state/$id.progress"
  drive_kiro_tool_call sess_full dump >/dev/null; rc=$?
  [ "$rc" -eq 0 ] || fail "a session offered every required tool must pass, got exit $rc"
  assert_present "$state/$id.progress" "a passing tool call must still publish native progress"
  [ -z "$(find "$kh/requests" -name '*.json' 2>/dev/null)" ] || fail "a passing check must delete the request records it read"
  grep -q '^sess_full code,delete_file,execute_bash,file_search,fs_append,fs_write,grep_search,invoke_sub_agent,list_directory,read_file,remote_web_search,str_replace,web_fetch$' "$kh/.fm-kiro-tools-ok" \
    || fail "a passing check must record the session and the tools Kiro offered: $(cat "$kh/.fm-kiro-tools-ok" 2>/dev/null)"
  drive_kiro_tool_call sess_full dump >/dev/null; rc=$?
  [ "$rc" -eq 0 ] || fail "a checked session must pass later tool calls without a request record, got exit $rc"

  # kiro-cli 3.2.1 and 3.3.0 send the default agent no list_directory,
  # file_search, or grep_search; a worker lists and searches with the shell.
  write_kiro_request sess_kiro33 execute_bash fs_write invoke_sub_agent load_resource read_file str_replace tool_call web_fetch
  drive_kiro_tool_call sess_kiro33 dump >/dev/null; rc=$?
  [ "$rc" -eq 0 ] || fail "a session offered the kiro-cli 3.3.0 default tools must pass, got exit $rc"

  out=$(drive_kiro_tool_call sess_plain); rc=$?
  [ "$rc" -eq 2 ] || fail "a session started outside Firstmate's launch cannot be checked and must be stopped, got exit $rc"
  assert_contains "$out" "not started by Firstmate's launch" "an unchecked session must be told why it was stopped"

  rm -f "$kh/.fm-kiro-required-tools"
  drive_kiro_tool_call sess_nolist >/dev/null; rc=$?
  [ "$rc" -eq 0 ] || fail "a session with no required-tools list (a library caller naming no kind) is not checked, got exit $rc"
  pass "Kiro worker tool check stops a session missing read, list, or search tools and passes a full one"
}

# kiro-cli 3.10.0 runs each invoke_sub_agent call as a session of its own: its
# hooks carry its own session_id, Kiro's record of it names the worker's session
# as parentSessionId, and its request records sit under its conversation id, so
# the tool check finds none under requests/<its session>. The fixtures are one
# live 3.10.0 run with the oracle and a shell sub-agent, trimmed to the fields
# the hook reads, and the events below follow that run's order: the worker's
# invoke_sub_agent call gets no PostToolUse, the worker's turn ends while its
# sub-agent works, and the job's end reaches the worker as a new prompt in its
# own session.
test_kiro_subagent_session_runs_its_tools_and_leaves_the_worker_lifecycle_alone() {
  local id rec subagent_state kh hook gen rc out fx worker oracle bucket msg busy
  id="kiro-subagent-z9-$$"
  rec=$(make_kiro_spawn_case subagent "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1
  subagent_state="$HOME_DIR/state"
  kh="$subagent_state/$id.kiro-home"
  hook="$ROOT/bin/fm-kiro-turnend-hook.sh"
  gen=$(cat "$subagent_state/$id.busy-gen" 2>/dev/null) || fail "Kiro spawn did not arm a busy generation"
  fx="$ROOT/tests/fixtures/kiro-3.10.0-subagent"
  worker=sess_3b32f0ef-4cb0-4186-b012-73471dbb793c
  oracle=sess_36e2a9c6-4950-417b-8f0c-e9b9fb86c548
  bucket=d55765d1f21bdbad
  cp -R "$fx/kiro-home/." "$kh/" || fail "could not seed the kiro-cli 3.10.0 session and request records"
  drive_kiro_json() {  # [<dump-env>], payload on stdin
    (cd "$WT_DIR" && env FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$subagent_state" \
      KIRO_HOME="$kh" KIRO_WORKSPACE_ROOT="$WT_DIR" \
      FM_KIRO_TASK_ID="$id" FM_KIRO_STATE="$subagent_state" FM_KIRO_BUSY_GEN="$gen" \
      ${1:+KIRO_DUMP_REQUESTS=1 KIRO_DUMP_REQUESTS_DIR="$kh/requests"} PATH="$FAKEBIN_DIR:$BASE_PATH" \
      bash "$hook") 2>&1
  }
  assert_worker_lifecycle_untouched() {  # <what>
    [ ! -s "$subagent_state/$id.status" ] || fail "$1 must never write the worker's status: $(cat "$subagent_state/$id.status")"
    assert_absent "$kh/.fm-kiro-tools-failed" "$1 must never stop the worker's session"
    assert_absent "$subagent_state/$id.turn-ended" "$1 must not end the worker's turn"
    [ "$(cat "$subagent_state/$id.busy-state")" = "$busy" ] || fail "$1 must not change the worker's busy record: $(cat "$subagent_state/$id.busy-state")"
    [ "$(cat "$kh/.fm-kiro-session")" = "$gen $worker" ] || fail "$1 must not rebind the worker's session record: $(cat "$kh/.fm-kiro-session")"
    [ "$(cut -d' ' -f1 "$kh/.fm-kiro-tools-ok")" = "$worker" ] || fail "$1 must not be recorded as a checked worker session: $(cat "$kh/.fm-kiro-tools-ok")"
  }
  : > "$subagent_state/$id.status"

  drive_kiro_json dump < "$fx/hooks/worker-user-prompt-submit.json" >/dev/null
  out=$(drive_kiro_json dump < "$fx/hooks/worker-pre-tool-invoke-sub-agent.json"); rc=$?
  [ "$rc" -eq 0 ] || fail "the worker's own first tool call must pass its tool check, got exit $rc: $out"

  # invoke_sub_agent returns at once and gets no PostToolUse, so the worker's
  # own next tool call in the same turn still takes new steering.
  msg=$(. "$ROOT/bin/fm-task-inbox-lib.sh"; fm_task_inbox_write "$subagent_state" "$id" "steer while the sub-agent works")
  out=$(drive_kiro_json dump < "$fx/hooks/worker-pre-tool-shell.json"); rc=$?
  [ "$rc" -eq 2 ] || fail "the worker's own tool call while its sub-agent works must deliver the waiting steer, got exit $rc: $out"
  assert_contains "$out" "steer while the sub-agent works" "the worker must not wait for a PostToolUse that never comes to get its steer"

  # The worker's turn ends while its sub-agent works; Kiro will start the next
  # turn itself, so firstmate must keep seeing a busy worker.
  rm -f "$subagent_state/$id.turn-ended" "$subagent_state/$id.progress"
  busy=$(cat "$subagent_state/$id.busy-state")
  drive_kiro_json dump < "$fx/hooks/worker-stop-subagent-running.json" >/dev/null
  assert_absent "$subagent_state/$id.turn-ended" "a Stop with a sub-agent still running must not tell firstmate the turn ended"
  [ "$(cat "$subagent_state/$id.busy-state")" = "$busy" ] \
    || fail "a Stop with a sub-agent still running must leave the worker busy, got: $(cat "$subagent_state/$id.busy-state")"
  case "$busy" in *' state=busy '*) ;; *) fail "the worker must be busy while its sub-agent works, got: $busy" ;; esac
  assert_present "$subagent_state/$id.progress" "a Stop with a sub-agent still running must count as the worker's progress"
  rm -f "$subagent_state/$id.progress"
  msg=$(. "$ROOT/bin/fm-task-inbox-lib.sh"; fm_task_inbox_write "$subagent_state" "$id" "steer for the worker")

  # The sub-agent's tool loads: Kiro filed its request records under its
  # conversation id, never under requests/<its session>.
  cp -R "$fx/kiro-home/requests/." "$kh/requests/"
  assert_absent "$kh/requests/$oracle" "the fixture must keep the 3.10.0 layout, with no record under the sub-agent's session id"
  out=$(drive_kiro_json dump < "$fx/hooks/subagent-pre-tool-read-file.json"); rc=$?
  [ "$rc" -eq 0 ] && [ -z "$out" ] || fail "a sub-agent's tool call must run under its worker's check, got exit $rc: $out"
  assert_present "$subagent_state/$id.progress" "a sub-agent's tool call must still count as the worker's progress"
  [ -z "$(find "$kh/requests" -name '*.json' 2>/dev/null)" ] || fail "a sub-agent's tool call must prune the request records it does not need"
  assert_absent "$subagent_state/$id.inbox/.delivered/${msg##*/}" "a sub-agent must never claim the worker's steering"
  assert_worker_lifecycle_untouched "a sub-agent's tool call"
  out=$(drive_kiro_json < "$fx/hooks/subagent-pre-tool-read-file.json"); rc=$?
  [ "$rc" -eq 0 ] && [ -z "$out" ] || fail "a sub-agent's tool call must run even without request recording, got exit $rc: $out"
  out=$(drive_kiro_json dump < "$fx/hooks/subagent-post-tool-read-file.json"); rc=$?
  [ "$rc" -eq 0 ] || fail "a sub-agent's PostToolUse must pass, got exit $rc: $out"
  out=$(drive_kiro_json dump < "$fx/hooks/subagent-pre-tool-shell.json"); rc=$?
  [ "$rc" -eq 0 ] && [ -z "$out" ] || fail "a shell sub-agent's foreground command must run, got exit $rc: $out"
  out=$(drive_kiro_json dump < "$fx/hooks/subagent-pre-tool-background-shell.json"); rc=$?
  [ "$rc" -eq 2 ] || fail "a sub-agent's self-detaching command must still be denied, got exit $rc"
  assert_contains "$out" "detaches itself from the current turn" "the sub-agent's deny reason must name self-detachment"
  assert_worker_lifecycle_untouched "a sub-agent's shell command"

  # The sub-agent's turn end: kiro-cli 3.10.0 fires no prompt or Stop event in
  # a sub-agent session, and one with that session's id changes nothing.
  sed "s/$worker/$oracle/" "$fx/hooks/worker-user-prompt-submit.json" | drive_kiro_json dump >/dev/null
  sed "s/$worker/$oracle/" "$fx/hooks/worker-stop-subagent-running.json" | drive_kiro_json dump >/dev/null
  assert_worker_lifecycle_untouched "a sub-agent's prompt or turn end"

  # The job's end reaches the worker as a prompt in its own session, and the
  # worker's next own tool call takes the steering the sub-agent never saw.
  drive_kiro_json dump < "$fx/hooks/worker-user-prompt-job-notification.json" >/dev/null
  case "$(cat "$subagent_state/$id.busy-state")" in *' state=busy '*) ;; *) fail "the job notification must open the worker's next turn: $(cat "$subagent_state/$id.busy-state")" ;; esac
  out=$(drive_kiro_json dump < "$fx/hooks/worker-pre-tool-shell.json"); rc=$?
  [ "$rc" -eq 2 ] || fail "the worker's next own tool call must deliver the waiting steer, got exit $rc: $out"
  assert_contains "$out" "steer for the worker" "the worker must receive the steer the sub-agent never saw"
  [ ! -s "$subagent_state/$id.status" ] || fail "a sub-agent run must leave the worker's status untouched: $(cat "$subagent_state/$id.status")"

  # A Stop with no sub-agent running, or only a job of another kind such as a
  # shell that may never end, is the worker's ordinary turn end.
  jq -c '.running_jobs = [{job_id: "job_1", kind: "shell"}]' "$fx/hooks/worker-stop-subagent-running.json" | drive_kiro_json dump >/dev/null
  assert_present "$subagent_state/$id.turn-ended" "a Stop with only a non-sub-agent job running must reach firstmate as a turn end"
  case "$(cat "$subagent_state/$id.busy-state")" in *' state=idle '*) ;; *) fail "a Stop with only a non-sub-agent job running must close the turn: $(cat "$subagent_state/$id.busy-state")" ;; esac
  rm -f "$subagent_state/$id.turn-ended"
  drive_kiro_json dump < "$fx/hooks/worker-user-prompt-job-notification.json" >/dev/null
  jq -c 'del(.running_jobs)' "$fx/hooks/worker-stop-subagent-running.json" | drive_kiro_json dump >/dev/null
  assert_present "$subagent_state/$id.turn-ended" "the worker's Stop after its sub-agent ended must reach firstmate as a turn end"
  case "$(cat "$subagent_state/$id.busy-state")" in *' state=idle '*) ;; *) fail "the worker's Stop after its sub-agent ended must close the turn: $(cat "$subagent_state/$id.busy-state")" ;; esac
  rm -f "$subagent_state/$id.turn-ended"

  # A second mate's turn end stays ordinary while its sub-agent works, because
  # its parent reads a busy mate as one that need not drain its wakes.
  cp "$subagent_state/$id.meta" "$CASE_DIR/ship.meta"
  printf 'kind=secondmate\n' >> "$subagent_state/$id.meta"
  drive_kiro_json dump < "$fx/hooks/worker-user-prompt-job-notification.json" >/dev/null
  drive_kiro_json dump < "$fx/hooks/worker-stop-subagent-running.json" >/dev/null
  assert_present "$subagent_state/$id.turn-ended" "a second mate's Stop with a sub-agent running must reach its parent as a turn end"
  case "$(cat "$subagent_state/$id.busy-state")" in *' state=idle '*) ;; *) fail "a second mate's Stop with a sub-agent running must close its turn: $(cat "$subagent_state/$id.busy-state")" ;; esac
  rm -f "$subagent_state/$id.turn-ended"
  cp "$CASE_DIR/ship.meta" "$subagent_state/$id.meta"

  # The worker's own safety stays: a session with no parent in Kiro's record and
  # no request record is still stopped and reported once.
  mkdir -p "$kh/sessions/$bucket/sess_fresh"
  sed "s/$worker/sess_fresh/" "$kh/sessions/$bucket/$worker/session.json" > "$kh/sessions/$bucket/sess_fresh/session.json"
  out=$(sed "s/$worker/sess_fresh/" "$fx/hooks/worker-pre-tool-shell.json" | drive_kiro_json dump); rc=$?
  [ "$rc" -eq 2 ] || fail "a worker session whose request record is missing must still be stopped, got exit $rc"
  assert_contains "$out" "wrote no request record" "the worker's missing request record must still be named"
  assert_contains "$(cat "$subagent_state/$id.status")" "kiro worker session sess_fresh stopped: Kiro wrote no request record" \
    "the worker's missing request record must still be reported to firstmate"
  pass "Kiro 3.10.0 sub-agent sessions run their tools and leave the worker's lifecycle alone, the worker stays busy and steerable while one runs, and keeps its tool check"
}

# A busy Kiro ship takes steering from its own PreToolUse hook: the first tool
# call after a record lands is held with the record's text on stderr (on
# kiro-cli 2.32.0 the only hook output the model reads mid-turn), exactly one of
# several concurrent calls delivers it, the next call runs, a sub-agent's tool
# calls under the worker's own session id (kiro-cli 3.8.2 and earlier) never
# receive it, and a call with nothing new is silent.
test_kiro_pretool_delivers_a_steer_mid_turn_exactly_once() {
  local id rec steer_state kh hook gen rc out i delivered msg
  id="kiro-steer-z8-$$"
  rec=$(make_kiro_spawn_case steer "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1
  steer_state="$HOME_DIR/state"
  kh="$steer_state/$id.kiro-home"
  hook="$ROOT/bin/fm-kiro-turnend-hook.sh"
  gen=$(cat "$steer_state/$id.busy-gen" 2>/dev/null) || fail "Kiro spawn did not arm a busy generation"
  assert_present "$kh/.fm-kiro-steer-inject" "a Kiro ship's KIRO_HOME must opt into in-turn steering delivery"
  printf 'sess_steer read_file\n' > "$kh/.fm-kiro-tools-ok"
  drive_kiro_event() {  # <event> <tool> [<tool-input-json>]
    printf '{"session_id":"sess_steer","hook_event_name":"%s","cwd":"%s","tool_name":"%s","tool_input":%s}\n' \
      "$1" "$WT_DIR" "$2" "${3:-"{\"command\":\"make test\"}"}" |
      (cd "$WT_DIR" && env FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$steer_state" \
        KIRO_HOME="$kh" KIRO_WORKSPACE_ROOT="$WT_DIR" \
        FM_KIRO_TASK_ID="$id" FM_KIRO_STATE="$steer_state" FM_KIRO_BUSY_GEN="$gen" \
        KIRO_DUMP_REQUESTS=1 PATH="$FAKEBIN_DIR:$BASE_PATH" bash "$hook") 2>&1
  }

  out=$(drive_kiro_event PreToolUse execute_bash); rc=$?
  [ "$rc" -eq 0 ] && [ -z "$out" ] || fail "a tool call with no new steering must run silently, got exit $rc: $out"

  msg=$(. "$ROOT/bin/fm-task-inbox-lib.sh"; fm_task_inbox_write "$steer_state" "$id" $'Stop after this file.\nThen report.')
  for i in 1 2 3 4; do
    drive_kiro_event PreToolUse execute_bash > "$CASE_DIR/steer.$i.out" 2>&1 &
  done
  wait
  delivered=0
  for i in 1 2 3 4; do
    grep -q 'Firstmate held this execute_bash call' "$CASE_DIR/steer.$i.out" && delivered=$((delivered + 1))
  done
  [ "$delivered" -eq 1 ] || fail "exactly one of four concurrent tool calls must deliver the steer, got $delivered"
  out=$(cat "$CASE_DIR"/steer.*.out)
  assert_contains "$out" $'Stop after this file.\nThen report.' "the held call must carry the steer text verbatim"
  assert_contains "$out" "$steer_state/$id.inbox/handled/" "the held call must say where to acknowledge"
  [ -f "$msg" ] || fail "delivery must leave the record for the worker's own acknowledgement"
  out=$(drive_kiro_event PreToolUse execute_bash); rc=$?
  [ "$rc" -eq 0 ] && [ -z "$out" ] || fail "a delivered steer must not be delivered again, got exit $rc: $out"

  drive_kiro_event PreToolUse invoke_sub_agent '{"name":"firstmate-oracle","prompt":"q"}' >/dev/null; rc=$?
  [ "$rc" -eq 0 ] || fail "invoke_sub_agent with nothing new must run, got exit $rc"
  msg=$(. "$ROOT/bin/fm-task-inbox-lib.sh"; fm_task_inbox_write "$steer_state" "$id" "second steer")
  out=$(drive_kiro_event PreToolUse read_file '{"path":"x"}'); rc=$?
  [ "$rc" -eq 0 ] && [ -z "$out" ] || fail "a sub-agent's tool call must never receive the worker's steer, got exit $rc: $out"
  drive_kiro_event PostToolUse invoke_sub_agent '{"name":"firstmate-oracle","prompt":"q"}' >/dev/null
  out=$(drive_kiro_event PreToolUse read_file '{"path":"x"}'); rc=$?
  [ "$rc" -eq 2 ] || fail "the worker's next tool call after the sub-agent returns must deliver, got exit $rc"
  assert_contains "$out" "second steer" "the second steer must be delivered after the sub-agent returns"

  # A turn the typed doorbell started already points at the waiting records.
  msg=$(. "$ROOT/bin/fm-task-inbox-lib.sh"; fm_task_inbox_write "$steer_state" "$id" "third steer")
  touch -d '-5 seconds' "$msg"
  printf '{"session_id":"sess_steer","hook_event_name":"UserPromptSubmit","cwd":"%s","prompt":": Firstmate instruction waiting: list ..."}\n' "$WT_DIR" |
    (cd "$WT_DIR" && env FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$steer_state" KIRO_HOME="$kh" \
      FM_KIRO_TASK_ID="$id" FM_KIRO_STATE="$steer_state" FM_KIRO_BUSY_GEN="$gen" PATH="$FAKEBIN_DIR:$BASE_PATH" bash "$hook")
  out=$(drive_kiro_event PreToolUse execute_bash); rc=$?
  [ "$rc" -eq 0 ] && [ -z "$out" ] || fail "a doorbell turn must not re-deliver the record its doorbell pointed at, got exit $rc: $out"
  sleep 1
  msg=$(. "$ROOT/bin/fm-task-inbox-lib.sh"; fm_task_inbox_write "$steer_state" "$id" "fourth steer")
  out=$(drive_kiro_event PreToolUse execute_bash); rc=$?
  [ "$rc" -eq 2 ] || fail "a record arriving during a doorbell turn must still be delivered, got exit $rc"
  assert_contains "$out" "fourth steer" "the late record must be delivered"
  assert_not_contains "$out" "third steer" "the doorbell's own record must not be delivered"
  pass "Kiro PreToolUse delivers a steer mid-turn exactly once and never to a sub-agent"
}

# --- launch / spawn ---------------------------------------------------------

make_kiro_fakebin() {
  local dir=$1 fakebin
  fakebin=$(fm_fakebin "$dir")
  cat > "$fakebin/kiro-cli" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = chat ] && { echo "fake kiro-cli must never enter chat in a test" >&2; exit 9; }
exit 0
SH
  chmod +x "$fakebin/kiro-cli"
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "$FM_FAKE_TMUX_CALL_LOG"
killed="${FM_FAKE_TMUX_KILLED:-/dev/null}"
state=$(cat "$FM_FAKE_KIRO_STATE" 2>/dev/null || true)

# fake_screen renders the plain viewport (capture-pane -p). The trust dialog
# case carries its three anchor strings; the idle case shows kiro-cli's live
# chrome; the busy case shows a streaming turn; the booting case shows neither.
fake_screen() {
  case "$state" in
    trust)
      printf 'Warning: Kiro is running in trust all tools mode\n\n  ❯ No, exit\n    Yes, I accept\n'
      ;;
    wstrust)
      cat "$ROOT_FIXTURES/kiro-2.33.1-workspace-trust.txt"
      ;;
    wstrust-other)
      sed -e 's/^ ❯ Trust, continue/   Trust, continue/' -e "s/^   Don't trust, exit/ ❯ Don't trust, exit/" "$ROOT_FIXTURES/kiro-2.33.1-workspace-trust.txt"
      ;;
    trust-decoy)
      # Prose that merely mentions the phrase, WITHOUT the two navigable
      # options - a dialog-free frame that must NOT read as a dialog.
      printf 'I considered whether Kiro is running in trust all tools mode and decided against it.\n› ask a question or describe a task ↵\nTrust All Tools active, confirmations are off\n'
      ;;
    busy)
      printf 'Kiro is working · Type to steer · Ctrl+S to queue\nThinking... (esc to cancel)\n'
      ;;
    booting)
      printf 'shell starting\n$ \n'
      ;;
    *)
      printf 'idle\n› ask a question or describe a task ↵\nTrust All Tools active, confirmations are off\n'
      ;;
  esac
}
case "$*" in
  *"#{pane_current_path}"*) printf '%s\n' "$FM_FAKE_PANE_PATH"; exit 0 ;;
  *"#{cursor_y}"*) printf '1\n'; exit 0 ;;
esac
case "${1:-}" in
  display-message) printf 'firstmate\n'; exit 0 ;;
  # After a kill, the endpoint is gone: report it absent so teardown's
  # post-close verification confirms the window closed.
  has-session) [ -f "$killed" ] && exit 1 || exit 0 ;;
  # list-windows also names the window a spawn created, because the tmux
  # adapter checks exact window membership before it sends a key.
  list-windows)
    [ -f "$killed" ] && exit 0
    printf '%s\n' fm-task
    [ ! -s "${FM_FAKE_KIRO_STATE:-/nonexistent}.window" ] || cat "$FM_FAKE_KIRO_STATE.window"
    exit 0 ;;
  list-panes) [ -f "$killed" ] && exit 0 || printf '%s\n' pane; exit 0 ;;
  kill-window|kill-pane) : > "$killed"; exit 0 ;;
  new-window)
    name=; prev=
    for a in "$@"; do [ "$prev" = -n ] && name=$a; prev=$a; done
    [ -z "$name" ] || [ -z "${FM_FAKE_KIRO_STATE:-}" ] || printf '%s\n' "$name" > "$FM_FAKE_KIRO_STATE.window"
    exit 0 ;;
  new-session|select-window|set-option|set-hook|rename-window) exit 0 ;;
  send-keys)
    literal=; prev=
    for a in "$@"; do [ "$prev" = -l ] && { literal=$a; break; }; prev=$a; done
    if [ -n "$literal" ]; then
      # A spawn types a short line sourcing its staged launch file rather than
      # the command itself (bin/fm-spawn.sh's LAUNCH_FILE); resolve that
      # indirection so this suite asserts what the pane actually runs, exactly
      # as tests/fixtures.sh's fm_test_fake_tmux_spawn does.
      case "$literal" in
        ". '"*"'")
          staged=${literal#". '"}
          staged=${staged%"'"}
          [ -f "$staged" ] && literal=$(cat "$staged")
          ;;
      esac
      case "$literal" in
        *"kiro-cli' chat --v"*)
          printf '%s\n' "$literal" >> "$FM_FAKE_LAUNCH_LOG"
          # The launch command carries the positional brief, so the TUI comes up
          # already working. The literal only TYPES the command; the following
          # Enter starts it, and THAT is when the pane shows what the fixture
          # asked for - mirroring the real sequence, where the trust dialog
          # appears only once kiro-cli itself has started.
          printf 'launched\n' > "$FM_FAKE_KIRO_STATE"
          ;;
        'Read the brief at '*)
          # The unified launch types NO pointer; any pointer here is a bug.
          printf '%s\n' "$literal" >> "$FM_FAKE_POINTER_LOG"
          ;;
      esac
      exit 0
    fi
    case " $* " in
      *' Enter '*)
        case "$state" in
          launched)
            # The launch Enter transitions to whatever the fixture asked the
            # freshly launched pane to show.
            case "${FM_FAKE_KIRO_TRUST:-suppressed}" in
            present) printf 'trust\n' > "$FM_FAKE_KIRO_STATE" ;;
            decoy) printf 'trust-decoy\n' > "$FM_FAKE_KIRO_STATE" ;;
            wstrust) printf 'wstrust\n' > "$FM_FAKE_KIRO_STATE" ;;
            wstrust-other) printf 'wstrust-other\n' > "$FM_FAKE_KIRO_STATE" ;;
            *)
              if [ "${FM_FAKE_KIRO_READY:-yes}" = yes ]; then
                printf 'idle\n' > "$FM_FAKE_KIRO_STATE"
              else
                printf 'booting\n' > "$FM_FAKE_KIRO_STATE"
              fi
              ;;
            esac
            ;;
          wstrust)
            printf 'enter\n' >> "$FM_FAKE_KIRO_TRUST_ENTER_LOG"
            printf 'idle\n' > "$FM_FAKE_KIRO_STATE"
            ;;
          wstrust-other)
            printf 'enter\n' >> "$FM_FAKE_KIRO_TRUST_ENTER_LOG"
            ;;
          trust)
            # firstmate must NEVER answer the trust dialog. Any Enter reaching
            # it here is a bug in the gate; record it loudly.
            printf 'enter\n' >> "$FM_FAKE_KIRO_TRUST_ENTER_LOG"
            ;;
        esac
        ;;
    esac
    exit 0
    ;;
  capture-pane)
    start= end= prev=
    for arg in "$@"; do
      case "$prev" in
        -S) start=$arg ;;
        -E) end=$arg ;;
      esac
      case "$arg" in -S|-E) prev=$arg ;; *) prev= ;; esac
    done
    if [ "$start" = -0 ] && [ "${FM_FAKE_TMUX_VISIBLE_FAILS:-no}" = yes ]; then
      echo "can't find pane" >&2
      exit 1
    fi
    case "$start:$end" in
      *[!0-9:]*|'':*|*:'') fake_screen ;;
      *) fake_screen | awk -v start="$start" -v end="$end" \
           'NR - 1 >= start && NR - 1 <= end' ;;
    esac
    exit 0
    ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
  fm_fake_exit0 "$fakebin" treehouse gh-axi gh
  printf '%s\n' "$fakebin"
}

make_kiro_spawn_case() {
  local name=$1 id=$2 case_dir home proj wt fakebin
  case_dir="$TMP_ROOT/$name"
  home="$case_dir/home"; proj="$case_dir/project"; wt="$case_dir/wt"
  fakebin=$(make_kiro_fakebin "$case_dir/fake")
  mkdir -p "$home/data/$id" "$home/projects" "$home/state" "$home/config"
  cat > "$home/data/$id/brief.md" <<'EOF'
# Task
## Captain's intent
Exercise Kiro dispatch.

## Firstmate spec
Verify launch and wiring behavior.
EOF
  printf 'kiro-cli\n' > "$home/config/crew-harness"
  fm_git_worktree "$proj" "$wt" "wt-$name"
  touch "$home/state/.last-watcher-beat"
  : > "$case_dir/launch.log"
  : > "$case_dir/pointer.log"
  : > "$case_dir/kiro.state"
  : > "$case_dir/trust-enter.log"
  : > "$case_dir/tmux-calls.log"
  printf '%s\n' "$case_dir|$home|$proj|$wt|$fakebin"
}

read_kiro_spawn_record() {
  IFS='|' read -r CASE_DIR HOME_DIR PROJ_DIR WT_DIR FAKEBIN_DIR <<EOF
$1
EOF
}

run_kiro_spawn() {
  local case_dir=$1 home=$2 proj=$3 wt=$4 fakebin=$5 id=$6
  shift 6
  HOME="$home" FM_ROOT_OVERRIDE='' FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$wt" TMUX="fake,1,0" \
    FM_FAKE_LAUNCH_LOG="$case_dir/launch.log" \
    FM_FAKE_POINTER_LOG="$case_dir/pointer.log" \
    FM_FAKE_KIRO_STATE="$case_dir/kiro.state" \
    FM_FAKE_KIRO_TRUST_ENTER_LOG="$case_dir/trust-enter.log" \
    FM_FAKE_KIRO_TRUST="${FM_FAKE_KIRO_TRUST:-suppressed}" \
    FM_FAKE_KIRO_READY="${FM_FAKE_KIRO_READY:-yes}" \
    FM_FAKE_TMUX_VISIBLE_FAILS="${FM_FAKE_TMUX_VISIBLE_FAILS:-no}" \
    FM_FAKE_TMUX_CALL_LOG="$case_dir/tmux-calls.log" \
    FM_FAKE_TMUX_KILLED="$case_dir/tmux-killed" \
    FM_KIRO_READY_POLLS="${FM_KIRO_READY_POLLS:-3}" FM_KIRO_POLL_INTERVAL=0 \
    FM_KIRO_ENGINE="${FM_KIRO_ENGINE:-}" \
    PATH="$fakebin:$BASE_PATH" \
    "$SPAWN" "$id" "$proj" --harness kiro-cli --mode no-mistakes --yolo off "$@" 2>&1
}

# --- 1. happy path: positional brief, live TUI, no typed pointer ------------

test_kiro_launch_is_the_interactive_tui_with_brief_model_effort_and_scope() {
  local id rec out rc launch meta
  id="kiro-launch-z1-$$"
  rec=$(make_kiro_spawn_case launch "$id")
  read_kiro_spawn_record "$rec"
  out=$(run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" \
    --model auto --effort low)
  rc=$?
  expect_code 0 "$rc" "kiro-cli spawn should succeed"
  assert_contains "$out" "spawned $id harness=kiro-cli" "kiro-cli spawn did not report success"

  launch=$(cat "$CASE_DIR/launch.log")
  assert_contains "$launch" "$FAKEBIN_DIR/kiro-cli" "launch did not pin the resolved absolute binary"
  assert_contains "$launch" "kiro-cli' chat --v3 -a --model" \
    "launch did not carry the V3 engine and the trust flag"
  assert_not_contains "$launch" "--agent " "a V3 ship must run on Kiro's default agent, not a generated one"
  assert_contains "$launch" "KIRO_DUMP_REQUESTS=1 KIRO_DUMP_REQUESTS_DIR='$HOME_DIR/state/$id.kiro-home/requests'" \
    "a V3 ship must record its model requests where the worker tool check reads them"
  assert_not_contains "$launch" "__KIROAGENTFLAG__" "launch left its agent placeholder unsubstituted"
  assert_not_contains "$launch" "__KIRODUMPENV__" "launch left its request-record placeholder unsubstituted"
  assert_not_contains "$launch" "--no-interactive" "launch must be the interactive steerable TUI, not the one-shot"
  assert_contains "$launch" "--model 'auto'" "launch did not carry the requested model"
  assert_contains "$launch" "--effort 'low'" "launch did not carry the requested effort"
  assert_contains "$launch" "KIRO_HOME='$HOME_DIR/state/$id.kiro-home'" "launch did not scope KIRO_HOME per task"
  assert_contains "$launch" "KIRO_DATA_DIR=" "launch did not scope KIRO_DATA_DIR per task"
  assert_contains "$launch" "KIRO_CHAT_LOG_FILE=" "launch did not scope KIRO_CHAT_LOG_FILE per task"
  assert_contains "$launch" "env -u CLAUDECODE" "launch did not clear the inherited launcher markers"
  assert_contains "$launch" "-u KIRO_ACP_PERMISSION_MODE" "launch did not clear inherited ACP permission state"
  assert_contains "$launch" "FM_KIRO_BUSY_GEN='$(cat "$HOME_DIR/state/$id.busy-gen")'" \
    "launch did not carry the armed incarnation generation"
  assert_contains "$launch" "encode launch-brief" "launch must carry the brief positionally"
  assert_not_contains "$launch" "__KIROBIN__" "launch left its binary placeholder unsubstituted"
  assert_not_contains "$launch" "__KIROHOME__" "launch left its KIRO_HOME placeholder unsubstituted"
  assert_not_contains "$launch" "__KIROENGINEFLAG__" "launch left its engine placeholder unsubstituted"
  assert_not_contains "$launch" "__BRIEF__" "launch left its brief placeholder unsubstituted"
  # The unified launch never types a pointer into the composer.
  [ ! -s "$CASE_DIR/pointer.log" ] \
    || fail "the positional-brief launch must never type a pointer (found: $(cat "$CASE_DIR/pointer.log"))"
  [ ! -s "$CASE_DIR/trust-enter.log" ] \
    || fail "kiro-cli pressed Enter into a dialog on the dialog-free happy path"
  meta="$HOME_DIR/state/$id.meta"
  assert_grep 'harness=kiro-cli' "$meta" "meta did not record its harness"
  assert_grep 'model=auto' "$meta" "meta did not record its model"
  assert_grep 'effort=low' "$meta" "meta did not record its effort"
  pass "fm-spawn: kiro-cli defaults to V3 with a project agent, capability trust, and isolated KIRO_* scope"
}

# --- 2. trust dialog: refuse, never answer ---------------------------------

test_kiro_trust_dialog_refuses_without_answering() {
  local id rec out rc kiro_home
  id=kiro-trust-refuse-z2
  rec=$(make_kiro_spawn_case trust-refuse "$id")
  read_kiro_spawn_record "$rec"
  kiro_home="$HOME_DIR/state/$id.kiro-home"
  rc=0
  out=$(FM_FAKE_KIRO_TRUST=present FM_KIRO_READY_POLLS=3 run_kiro_spawn \
    "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "a rendered kiro-cli trust dialog should fail the spawn"
  assert_contains "$out" "chat.disableTrustAllConfirmation=true" \
    "kiro-cli trust refusal did not name the missing suppression setting"
  assert_contains "$out" "$kiro_home" \
    "kiro-cli trust refusal did not name the resolved KIRO_HOME"
  [ ! -s "$CASE_DIR/trust-enter.log" ] \
    || fail "firstmate sent Enter to the kiro-cli trust dialog instead of refusing"
  assert_grep 'failed: kiro-cli rendered the --trust-all-tools confirmation dialog' \
    "$HOME_DIR/state/$id.status" \
    "kiro-cli trust refusal left no supervisor-visible failure line"
  pass "fm-spawn: kiro-cli refuses a rendered trust dialog, names the fix, and never presses Enter"
}

test_kiro_workspace_trust_is_preregistered_and_gate_handles_the_dialog() {
  local id rec out rc kh hash
  id=kiro-wstrust-z1
  rec=$(make_kiro_spawn_case wstrust-pre "$id")
  read_kiro_spawn_record "$rec"
  kh="$HOME_DIR/state/$id.kiro-home"
  rc=0
  out=$(run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" 2>&1) || rc=$?
  expect_code 0 "$rc" "a pre-registered workspace spawn should succeed: $out"
  hash=$(printf '%s' "$(cd "$WT_DIR" && pwd -P)" | sha256sum | cut -c1-16)
  [ -f "$kh/workspace-roots/$hash/permissions.yaml" ] \
    || fail "spawn did not pre-register workspace trust at workspace-roots/$hash"
  [ "$(cat "$kh/workspace-roots/$hash/permissions.yaml")" = $'rules: []\nworkspaceTrusted: true' ] \
    || fail "permissions.yaml content is not exactly rules: [] and workspaceTrusted: true"
  [ ! -s "$CASE_DIR/trust-enter.log" ] || fail "a pre-registered workspace still received an Enter"

  id=kiro-wstrust-z2
  rec=$(make_kiro_spawn_case wstrust-answer "$id")
  read_kiro_spawn_record "$rec"
  rc=0
  out=$(FM_FAKE_KIRO_TRUST=wstrust run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" 2>&1) || rc=$?
  expect_code 0 "$rc" "a rendered workspace dialog on 'Trust, continue' should be answered: $out"
  [ "$(wc -l < "$CASE_DIR/trust-enter.log")" -eq 1 ] || fail "gate must answer the workspace dialog with exactly one Enter"

  id=kiro-wstrust-z3
  rec=$(make_kiro_spawn_case wstrust-other "$id")
  read_kiro_spawn_record "$rec"
  rc=0
  out=$(FM_FAKE_KIRO_TRUST=wstrust-other run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "a dialog highlighting another option must fail the spawn"
  assert_contains "$out" "Trust this workspace?" "diagnostic did not name the dialog"
  assert_contains "$out" "workspace-roots/" "diagnostic did not name the permissions.yaml store"
  assert_contains "$out" "permissions.yaml" "diagnostic did not name permissions.yaml"
  [ ! -s "$CASE_DIR/trust-enter.log" ] || fail "gate pressed Enter on a non-trust highlight"
  pass "fm-spawn: kiro workspace trust is pre-registered; the gate answers only a 'Trust, continue' highlight"
}

test_kiro_user_skills_are_linked_into_the_task_home() {
  local id rec out rc kh real
  id=kiro-userskills-z1
  rec=$(make_kiro_spawn_case userskills-absent "$id")
  read_kiro_spawn_record "$rec"
  kh="$HOME_DIR/state/$id.kiro-home"
  rc=0
  out=$(run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" 2>&1) || rc=$?
  expect_code 0 "$rc" "spawn without user skills should succeed: $out"
  [ ! -e "$kh/skills" ] && [ ! -L "$kh/skills" ] || fail "no user skills directory must leave no skills entry"

  id=kiro-userskills-z2
  rec=$(make_kiro_spawn_case userskills-present "$id")
  read_kiro_spawn_record "$rec"
  kh="$HOME_DIR/state/$id.kiro-home"
  real="$CASE_DIR/real-skills"
  mkdir -p "$real/poteto-mode" "$HOME_DIR/.kiro"
  printf 'x\n' > "$real/poteto-mode/SKILL.md"
  ln -s "$real" "$HOME_DIR/.kiro/skills"
  rc=0
  out=$(run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" 2>&1) || rc=$?
  expect_code 0 "$rc" "spawn with user skills should succeed: $out"
  [ -L "$kh/skills" ] || fail "the task KIRO_HOME must link the user skills directory"
  [ "$(readlink "$kh/skills")" = "$(cd "$real" && pwd -P)" ] || fail "link must point at the resolved user skills directory"
  mkdir -p "$real/late-skill"
  [ -d "$kh/skills/late-skill" ] || fail "a skill added later must show through the link without a respawn"

  (
    . "$ROOT/bin/fm-kiro-lib.sh"
    HOME="$HOME_DIR" fm_kiro_build_task_home "$kh" "" "$HOME_DIR/state/$id.turn-ended" "$WT_DIR" >/dev/null
  ) || fail "rebuilding the task KIRO_HOME for a respawn failed"
  [ -L "$kh/skills" ] && [ -d "$kh/skills/poteto-mode" ] || fail "respawn must rebuild the user skills link"
  [ -d "$real/poteto-mode" ] && [ -d "$real/late-skill" ] || fail "the user's skills must be untouched by respawn"
  pass "fm-spawn: the task KIRO_HOME links the user's skills, absent when none, rebuilt on respawn"
}

# Every path under <dir> with its type, link target, and content checksum, so a
# write anywhere in the tree changes the listing.
kiro_tree_snapshot() {  # <dir>
  (
    cd -- "$1" || exit 1
    find . | LC_ALL=C sort | while IFS= read -r p; do
      if [ -L "$p" ]; then printf '%s -> %s\n' "$p" "$(readlink "$p")"
      elif [ -d "$p" ]; then printf '%s/\n' "$p"
      else printf '%s %s\n' "$p" "$(cksum < "$p")"
      fi
    done
  )
}

# kiro-cli 3.10.0 reads the user's agents from <KIRO_HOME>/agents, not
# ~/.kiro/agents, so a worker's invoke_sub_agent found no pstack seat
# ("Agent 'pstack-opus' not found in registry") unless the worker linked the
# seats into its worktree.
test_kiro_user_agents_are_linked_into_the_task_home() {
  local id rec out rc kh ua seats before
  id=kiro-useragents-z1
  rec=$(make_kiro_spawn_case useragents-absent "$id")
  read_kiro_spawn_record "$rec"
  kh="$HOME_DIR/state/$id.kiro-home"
  rc=0
  out=$(run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" 2>&1) || rc=$?
  expect_code 0 "$rc" "spawn without user agents should succeed: $out"
  assert_equals fm-turn-end.d "$(ls -A "$kh/agents")" \
    "no user agents directory must leave only Firstmate's own registry in the task agents folder"

  id=kiro-useragents-z2
  rec=$(make_kiro_spawn_case useragents-present "$id")
  read_kiro_spawn_record "$rec"
  kh="$HOME_DIR/state/$id.kiro-home"
  ua="$HOME_DIR/.kiro/agents"
  seats="$CASE_DIR/seats"
  mkdir -p "$ua/team" "$ua/.kirocrew-leases" "$ua/fm-turn-end.d" "$seats"
  printf -- '---\nname: pstack-opus\nmodel: claude-opus-5.5\n---\nopus seat\n' > "$seats/pstack-opus.md"
  printf -- '---\nname: pstack-opus\nmodel: claude-haiku-5.5\n---\nretargeted seat\n' > "$seats/other-opus.md"
  ln -s "$seats/pstack-opus.md" "$ua/pstack-opus.md"
  printf '{"name":"plannotator"}\n' > "$ua/plannotator.json"
  printf -- '---\nname: reviewer\n---\nteam reviewer\n' > "$ua/team/reviewer.md"
  printf '{"name":"lease"}\n' > "$ua/.kirocrew-leases/lease.json"
  : > "$ua/.kirocrew.lock"
  printf 'user file\n' > "$ua/fm-turn-end.d/keep.txt"
  before=$(kiro_tree_snapshot "$ua")
  rc=0
  out=$(run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" 2>&1) || rc=$?
  expect_code 0 "$rc" "spawn with user agents should succeed: $out"
  assert_equals "$before" "$(kiro_tree_snapshot "$ua")" "spawn must leave the user's agents folder untouched"
  assert_equals "$(cat "$seats/pstack-opus.md")" "$(cat "$kh/agents/pstack-opus.md" 2>&1)" \
    "the task KIRO_HOME must expose a user seat under its own name"
  assert_equals '{"name":"plannotator"}' "$(cat "$kh/agents/plannotator.json" 2>&1)" \
    "the task KIRO_HOME must expose a user JSON agent"
  assert_equals "$(cat "$ua/team/reviewer.md")" "$(cat "$kh/agents/team/reviewer.md" 2>&1)" \
    "an agent in a user subfolder must keep its path under the task agents folder"
  assert_absent "$kh/agents/.kirocrew.lock" "a hidden user entry such as a Kiro Crew lock must not be exposed"
  assert_absent "$kh/agents/.kirocrew-leases" "a hidden user folder must not be exposed"
  [ -d "$kh/agents/fm-turn-end.d" ] && [ ! -L "$kh/agents/fm-turn-end.d" ] \
    || fail "Firstmate's own turn-end registry must win over a user entry of the same name"
  assert_present "$kh/agents/fm-turn-end.d/$(sed -n 's/^token=//p' "$kh/.fm-kiro-turnend")" \
    "the task's registry token must be in Firstmate's own folder"
  assert_absent "$WT_DIR/.kiro/agents/pstack-opus.md" "a worker must reach the user seats with no link in its worktree"

  printf 'edited\n' >> "$seats/pstack-opus.md"
  printf -- '---\nname: late\n---\nlate\n' > "$ua/team/late.md"
  ln -sfn "$seats/other-opus.md" "$ua/pstack-opus.md"
  assert_contains "$(cat "$kh/agents/pstack-opus.md")" "retargeted seat" \
    "a user seat retargeted after spawn must show through without a respawn"
  assert_present "$kh/agents/team/late.md" "an agent added to a user subfolder must show through without a respawn"
  ln -sfn "$seats/pstack-opus.md" "$ua/pstack-opus.md"

  printf '{"name":"late-top"}\n' > "$ua/late-top.json"
  before=$(kiro_tree_snapshot "$ua")
  (
    . "$ROOT/bin/fm-kiro-lib.sh"
    HOME="$HOME_DIR" fm_kiro_build_task_home "$kh" "" "$HOME_DIR/state/$id.turn-ended" "$WT_DIR" >/dev/null
  ) || fail "rebuilding the task KIRO_HOME for a respawn failed"
  assert_contains "$(cat "$kh/agents/pstack-opus.md")" "edited" "respawn must rebuild the user seat link"
  assert_present "$kh/agents/late-top.json" "respawn must expose an agent added since the last spawn"
  assert_equals "$before" "$(kiro_tree_snapshot "$ua")" "respawn must leave the user's agents folder untouched"
  pass "fm-spawn: the task KIRO_HOME exposes the user's agents by name, Firstmate's own entries win, nothing lands in the worktree or the user's folder"
}

test_kiro_primary_home_links_user_skills_and_drops_a_stale_link() {
  local dir fakebin ph
  dir="$TMP_ROOT/primary-skills"; fakebin=$(fm_fakebin "$dir/fake")
  mkdir -p "$dir/home/state" "$dir/login/.kiro/skills/poteto-mode"
  cat > "$fakebin/kiro-cli" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then printf 'kiro-cli 2.33.1\n'; fi
SH
  chmod +x "$fakebin/kiro-cli"
  ph="$dir/home/state/.kiro-primary-home"
  HOME="$dir/login" PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home" "$ROOT/bin/fm-kiro-primary.sh" >/dev/null 2>&1
  [ -d "$ph/skills/poteto-mode" ] || fail "the primary home must expose the user skills"
  rm -rf "$dir/login/.kiro"
  HOME="$dir/login" PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home" "$ROOT/bin/fm-kiro-primary.sh" >/dev/null 2>&1
  [ ! -e "$ph/skills" ] && [ ! -L "$ph/skills" ] || fail "a stale link must be dropped when the user directory is gone"
  pass "fm-kiro-primary: the persistent home links user skills and drops a stale link"
}

# The primary's KIRO_HOME persists across launches, so it needs the user's agents
# linked on every launch and a link to a removed agent dropped.
test_kiro_primary_home_links_user_agents_and_drops_stale_links() {
  local dir fakebin ph ua before
  dir="$TMP_ROOT/primary-agents"; fakebin=$(fm_fakebin "$dir/fake")
  ua="$dir/login/.kiro/agents"
  mkdir -p "$dir/home/state" "$ua/team"
  cat > "$fakebin/kiro-cli" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then printf 'kiro-cli 3.10.0\n'; fi
SH
  chmod +x "$fakebin/kiro-cli"
  printf -- '---\nname: pstack-opus\n---\nopus seat\n' > "$ua/pstack-opus.md"
  printf -- '---\nname: old-seat\n---\nold seat\n' > "$ua/old-seat.md"
  printf -- '---\nname: reviewer\n---\nteam reviewer\n' > "$ua/team/reviewer.md"
  printf '{"name":"user-copy"}\n' > "$ua/firstmate-kiro-v2.json"
  : > "$ua/.kirocrew.lock"
  before=$(kiro_tree_snapshot "$ua")
  ph="$dir/home/state/.kiro-primary-home"
  HOME="$dir/login" PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home" \
    "$ROOT/bin/fm-kiro-primary.sh" --v2 >/dev/null 2>&1 || fail "the V2 primary launcher failed with user agents"
  assert_equals "$(cat "$ua/pstack-opus.md")" "$(cat "$ph/agents/pstack-opus.md" 2>&1)" \
    "the primary home must expose a user seat under its own name"
  assert_equals "$(cat "$ua/team/reviewer.md")" "$(cat "$ph/agents/team/reviewer.md" 2>&1)" \
    "an agent in a user subfolder must keep its path under the primary agents folder"
  [ -f "$ph/agents/firstmate-kiro-v2.json" ] && [ ! -L "$ph/agents/firstmate-kiro-v2.json" ] \
    || fail "Firstmate's own V2 agent must win over a user entry of the same name"
  assert_contains "$(cat "$ph/agents/firstmate-kiro-v2.json")" "Firstmate-owned" \
    "the primary's V2 agent must be Firstmate's, not the user's copy"
  assert_absent "$ph/agents/.kirocrew.lock" "a hidden user entry must not be exposed in the primary home"
  assert_equals "$before" "$(kiro_tree_snapshot "$ua")" "a V2 primary launch must leave the user's agents folder untouched"
  printf '{"name":"made-in-kiro"}\n' > "$ph/agents/made-in-kiro.json"

  rm -f "$ua/old-seat.md"
  before=$(kiro_tree_snapshot "$ua")
  HOME="$dir/login" PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home" \
    "$ROOT/bin/fm-kiro-primary.sh" >/dev/null 2>&1 || fail "the V3 primary relaunch failed"
  [ ! -e "$ph/agents/old-seat.md" ] && [ ! -L "$ph/agents/old-seat.md" ] \
    || fail "a relaunch must drop the link to a user agent since removed"
  assert_present "$ph/agents/pstack-opus.md" "a relaunch must keep a user seat that still exists"
  assert_present "$ph/agents/made-in-kiro.json" "a relaunch must keep an agent written inside the primary home"
  assert_equals "$before" "$(kiro_tree_snapshot "$ua")" "a primary launch must leave the user's agents folder untouched"

  rm -rf "$ua"
  HOME="$dir/login" PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home" \
    "$ROOT/bin/fm-kiro-primary.sh" >/dev/null 2>&1 || fail "the primary relaunch without user agents failed"
  [ -z "$(find "$ph/agents" -maxdepth 1 -type l)" ] \
    || fail "a relaunch must drop every user agent link once the user folder is gone: $(find "$ph/agents" -maxdepth 1 -type l)"
  assert_present "$ph/agents/firstmate-kiro-v2.json" "Firstmate's own agent must survive the cleanup"
  assert_present "$ph/agents/made-in-kiro.json" "an agent written inside the primary home must survive the cleanup"
  pass "fm-kiro-primary: the persistent home links the user's agents on every launch and drops stale links"
}

test_kiro_workspace_hash_matches_the_measured_store() {
  local h
  . "$ROOT/bin/fm-kiro-lib.sh"
  h=$(fm_kiro_workspace_hash /home/user/.treehouse/project-a2d2c7/44/project)
  [ "$h" = 38b4a889efcf4c9d ] || fail "hash mismatch: $h"
  [ "$(fm_kiro_workspace_hash /home/user/.treehouse/project-a2d2c7/44/project/)" = "$h" ] \
    || fail "a trailing slash must not change the hash"
  pass "fm-kiro-lib: workspace hash is sha256(path)[0:16], measured on kiro-cli 2.33.1"
}

test_kiro_trust_decoy_does_not_block_the_launch() {
  local id rec out rc
  id=kiro-trust-decoy-z3
  rec=$(make_kiro_spawn_case trust-decoy "$id")
  read_kiro_spawn_record "$rec"
  out=$(FM_FAKE_KIRO_TRUST=decoy FM_KIRO_READY_POLLS=4 run_kiro_spawn \
    "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id")
  rc=$?
  expect_code 0 "$rc" "a trust-phrase decoy without the options should not read as a dialog"
  assert_contains "$out" "spawned $id harness=kiro-cli" \
    "kiro-cli spawn did not survive a trust-phrase decoy in prose"
  [ ! -s "$CASE_DIR/trust-enter.log" ] \
    || fail "kiro-cli answered a trust-phrase decoy that was never a dialog"
  pass "fm-spawn: a kiro-cli trust-phrase decoy in prose neither answers nor blocks the spawn"
}

# --- 3. gate predicates, exercised directly --------------------------------

# The gate helpers run main() on load, so fm-spawn.sh cannot be sourced. Extract
# the pure predicates by line range (as other tests do) and exercise them
# directly; the same behavior is ALSO covered end-to-end through the spawns
# above and below.
extract_kiro_predicates() {
  local start out ready_end
  start=$(grep -n '^kiro_trust_dialog_is_visible() {' "$SPAWN" | head -1 | cut -d: -f1)
  ready_end=$(grep -n '^kiro_wait_for_launch() {' "$SPAWN" | head -1 | cut -d: -f1)
  [ -n "$start" ] && [ -n "$ready_end" ] || return 1
  ready_end=$((ready_end - 1))
  out="$TMP_ROOT/kiro-predicates.sh"
  {
    # kiro_tui_is_live calls fm_busy_kiro_tail_busy, whose owner is
    # bin/fm-busy-lib.sh; source it so the extracted predicates are
    # self-contained.
    printf '. %s\n' "$(printf '%q' "$ROOT/bin/fm-busy-lib.sh")"
    sed -n "${start},${ready_end}p" "$SPAWN"
  } > "$out"
  printf '%s\n' "$out"
}

test_kiro_predicates_require_the_complete_signals() {
  local snippet
  snippet=$(extract_kiro_predicates) || fail "could not extract kiro predicates by line range"

  # The trust dialog needs ALL THREE anchor strings.
  local complete decoy_prose partial live idle busy
  complete=$'Warning: Kiro is running in trust all tools mode\n\n  \u276f No, exit\n    Yes, I accept'
  decoy_prose='I noted that Kiro is running in trust all tools mode, nothing else.'
  partial=$'Warning: Kiro is running in trust all tools mode\nYes, I accept'
  live=$'› ask a question or describe a task ↵'
  idle='Trust All Tools active, confirmations are off'
  busy=$'Kiro is working · Type to steer · Ctrl+S to queue'

  # shellcheck source=/dev/null
  bash -c '. "$1"; kiro_trust_dialog_is_visible "$2"' _ "$snippet" "$complete" \
    || fail "kiro_trust_dialog_is_visible rejected a complete dialog"
  if bash -c '. "$1"; kiro_trust_dialog_is_visible "$2"' _ "$snippet" "$decoy_prose"; then
    fail "kiro_trust_dialog_is_visible accepted prose without the navigable options"
  fi
  if bash -c '. "$1"; kiro_trust_dialog_is_visible "$2"' _ "$snippet" "$partial"; then
    fail "kiro_trust_dialog_is_visible accepted a dialog missing 'No, exit'"
  fi

  # The live-TUI signal matches any of the persistent chrome, so a launch whose
  # first turn is already streaming is not mistaken for a dead pane.
  bash -c '. "$1"; kiro_tui_is_live "$2"' _ "$snippet" "$live" \
    || fail "kiro_tui_is_live missed the idle prompt placeholder"
  bash -c '. "$1"; kiro_tui_is_live "$2"' _ "$snippet" "$idle" \
    || fail "kiro_tui_is_live missed the trust-active footer"
  bash -c '. "$1"; kiro_tui_is_live "$2"' _ "$snippet" "$busy" \
    || fail "kiro_tui_is_live missed a streaming turn's busy footer"
  if bash -c '. "$1"; kiro_tui_is_live "$2"' _ "$snippet" "shell starting"; then
    fail "kiro_tui_is_live matched a bare booting shell"
  fi
  pass "fm-spawn: kiro trust detection needs all three anchors; live TUI matches its chrome"
}

test_kiro_launch_gate_refuses_a_dead_pane() {
  local id rec out rc
  id=kiro-not-ready-z4
  rec=$(make_kiro_spawn_case not-ready "$id")
  read_kiro_spawn_record "$rec"
  rc=0
  out=$(FM_FAKE_KIRO_READY=no run_kiro_spawn \
    "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "kiro-cli spawn without a live TUI should fail"
  assert_contains "$out" "kiro-cli" "kiro-cli launch failure lacked a harness-named diagnostic"
  [ ! -s "$CASE_DIR/pointer.log" ] || fail "kiro-cli must never type a pointer into the pane"
  pass "fm-spawn: kiro-cli fails loudly when no live TUI appears"
}

test_kiro_unreadable_viewport_fails_loudly() {
  local id rec out rc
  id=kiro-unreadable-z5
  rec=$(make_kiro_spawn_case unreadable "$id")
  read_kiro_spawn_record "$rec"
  rc=0
  out=$(FM_FAKE_TMUX_VISIBLE_FAILS=yes run_kiro_spawn \
    "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "a kiro-cli spawn whose viewport cannot be read should fail"
  assert_contains "$out" "could not read the visible viewport" \
    "an unreadable viewport must refuse rather than guess the dialog is absent"
  pass "fm-spawn: kiro-cli refuses when the visible viewport cannot be read"
}

# --- 4. turn-end wiring: the TRACKED hook in the per-task KIRO_HOME ---------

test_kiro_turn_end_wiring_lands_in_a_per_task_kiro_home() {
  local id rec out kh token pointer regfile target v2_agent v3_agent v3_hook hook_command
  id="kiro-wire-z6-$$"
  rec=$(make_kiro_spawn_case wire "$id")
  read_kiro_spawn_record "$rec"
  out=$(run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto)
  expect_code 0 "$?" "kiro-cli spawn should succeed"
  kh="$HOME_DIR/state/$id.kiro-home"
  assert_present "$kh/settings/cli.json" "per-task KIRO_HOME settings file is missing"
  assert_grep '"chat.enableKnowledge": false' "$kh/settings/cli.json"     "isolated Kiro settings must disable knowledge indexing"
  assert_grep 'disableTrustAllConfirmation' "$kh/settings/cli.json"     "settings must retain V2 trust-dialog suppression"
  v2_agent="$kh/agents/firstmate-kiro-v2-$id.json"
  assert_absent "$v2_agent"     "a V3 home must not contain a legacy agent that triggers Kiro's migration modal"
  v3_agent="$WT_DIR/.kiro/agents/firstmate-kiro-$id.json"
  v3_hook="$WT_DIR/.kiro/hooks/fm-firstmate-$id.json"
  home_agent="$kh/project/.kiro/agents/firstmate-kiro-$id.json"
  home_hook="$kh/project/.kiro/hooks/fm-firstmate-$id.json"
  assert_absent "$v3_agent" "a V3 ship runs on Kiro's default agent and must get no generated project agent"
  assert_absent "$home_agent" "a V3 ship must get no generated agent payload in KIRO_HOME"
  assert_present "$v3_hook" "the task-specific V3 project hook is missing"
  [ -f "$v3_hook" ] && [ ! -L "$v3_hook" ] || fail "the task-specific V3 project hook must be a regular isolated-home copy"
  assert_present "$home_hook" "the task-specific V3 hook payload is missing from KIRO_HOME"
  [ "$(cat "$kh/.fm-kiro-required-tools" 2>/dev/null | paste -sd' ' -)" = "read_file fs_write execute_bash invoke_sub_agent" ] \
    || fail "a V3 ship's KIRO_HOME must list the tools the worker tool check requires, got: $(cat "$kh/.fm-kiro-required-tools" 2>/dev/null)"
  hook_command=$(node -e '
    const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));
    const h=j.hooks?.find(x => x.trigger === "Stop");
    if(!h?.action?.command) process.exit(1);
    process.stdout.write(h.action.command);
  ' "$home_hook") || fail "V3 project hook is invalid"
  mkdir -p "$CASE_DIR/foreign-cwd"
  rm -f "$HOME_DIR/state/$id.turn-ended"
  printf '{"session_id":"sess_wire","hook_event_name":"Stop","cwd":"%s"}' "$WT_DIR" \
    | (cd "$CASE_DIR/foreign-cwd" && env -i HOME="$HOME_DIR" PATH="$BASE_PATH" /bin/sh -c "$hook_command")
  assert_present "$HOME_DIR/state/$id.turn-ended" \
    "V3 Stop hook must reach this task from a foreign folder without launcher environment"
  token=$(cat "$HOME_DIR/state/$id.kiro-turnend-token" 2>/dev/null) || fail "state token missing"
  pointer=$(cat "$kh/.fm-kiro-turnend" 2>/dev/null) || fail "isolated-home pointer missing"
  [ "$pointer" = "token=$token" ] || fail "isolated-home pointer '$pointer' does not name the state token '$token'"
  assert_absent "$WT_DIR/.fm-kiro-turnend" "a worker launch must not write its turn-end pointer into the worktree"
  [ -z "$(git -C "$WT_DIR" status --porcelain --untracked-files=all)" ] \
    || fail "isolated Kiro wiring must leave the worktree clean for synchronization"
  regfile="$kh/agents/fm-turn-end.d/$token"
  target=$(cat "$regfile" 2>/dev/null) || fail "registry entry for the token is missing"
  [ "$target" = "$HOME_DIR/state/$id.turn-ended" ]     || fail "registry entry must name this task's turn-ended path, got '$target'"
  assert_absent "$WT_DIR/.kiro/agents/firstmate-kiro.json"     "spawn must never replace a project's fixed firstmate-kiro agent name"
  pass "fm-spawn: V3 project scope and isolated knowledge-disabled home are both task-owned"
}

test_kiro_guarded_hook_touches_turn_ended_only_on_a_matching_pointer() {
  local id rec kh hook other_home
  id="kiro-hook-z7-$$"
  rec=$(make_kiro_spawn_case hook "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1
  kh="$HOME_DIR/state/$id.kiro-home"
  hook="$ROOT/bin/fm-kiro-turnend-hook.sh"
  [ -x "$hook" ] || fail "the tracked hook is missing or not executable at $hook"
  # The payload is required (the hook drains stdin), the task's KIRO_HOME is
  # passed the way the generated hook command passes it, and the home/state
  # overrides keep any ambient FM_* from leaking into the case.
  kiro_hook_stop() { # <workspace> <kiro-home>
    printf '%s\n' "{\"hook_event_name\":\"stop\",\"cwd\":\"$1\"}" \
      | (cd "$1" && env -u KIRO_HOME FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" \
        FM_KIRO_TASK_ID="$id" FM_KIRO_STATE="$HOME_DIR/state" bash "$hook" --kiro-home "$2")
  }
  rm -f "$HOME_DIR/state/$id.turn-ended"
  kiro_hook_stop "$WT_DIR" "$kh"
  assert_present "$HOME_DIR/state/$id.turn-ended" "a matching pointer must let the hook touch turn-ended"
  # A home carrying the registry but no pointer leaves the hook a no-op.
  other_home="$CASE_DIR/other-home"
  mkdir -p "$other_home/agents" "$CASE_DIR/other-ws"
  cp -R "$kh/agents/fm-turn-end.d" "$other_home/agents/"
  rm -f "$HOME_DIR/state/$id.turn-ended"
  kiro_hook_stop "$CASE_DIR/other-ws" "$other_home"
  assert_absent "$HOME_DIR/state/$id.turn-ended" "a home with no pointer must leave the hook a no-op"
  # A pointer naming a token the registry does not know is a no-op.
  printf 'token=fm.notarealtoken1\n' > "$other_home/.fm-kiro-turnend"
  kiro_hook_stop "$CASE_DIR/other-ws" "$other_home"
  assert_absent "$HOME_DIR/state/$id.turn-ended" "an unknown token must leave the hook a no-op"
  pass "fm-spawn: the tracked kiro-cli stop hook touches turn-ended only on a matching pointer+token"
}

test_kiro_primary_rearm_stands_down_outside_primary_scope() {
  # The same tracked hook carries the primary supervision re-arm. It must stand
  # down in a linked crew/scout worktree (a genuine linked git worktree fails
  # fm_primary_scope_matches) while still making its turn-ended touch, and it
  # must never arm a watcher for a home that is not the lock owner.
  local id rec kh hook wt arm_log
  id="kiro-rearm-z8-$$"
  rec=$(make_kiro_spawn_case rearm "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1
  kh="$HOME_DIR/state/$id.kiro-home"
  hook="$ROOT/bin/fm-kiro-turnend-hook.sh"
  arm_log="$CASE_DIR/arm.log"; : > "$arm_log"
  # A shim bin/fm-watch-arm.sh alongside copies of the real libs proves whether
  # the re-arm path was reached at all: it records and exits without starting a
  # watcher. The hook is invoked with FM_ROOT_OVERRIDE pointed at the shim so it
  # resolves every sibling script there.
  local shimroot="$CASE_DIR/shimroot"
  mkdir -p "$shimroot/bin"
  cp "$ROOT"/bin/fm-primary-scope-lib.sh "$ROOT"/bin/fm-supervision-lib.sh \
    "$ROOT"/bin/fm-wake-lib.sh "$ROOT"/bin/fm-session-lock-lib.sh \
    "$ROOT"/bin/fm-cursor-lib.sh "$shimroot/bin/" 2>/dev/null || true
  cat > "$shimroot/bin/fm-watch-arm.sh" <<SH
#!/usr/bin/env bash
printf 'armed\n' >> "$arm_log"
exit 0
SH
  chmod +x "$shimroot/bin/fm-watch-arm.sh"
  # In the linked crew/scout worktree the hook must NOT reach the arm path. A
  # genuine linked worktree fails fm_primary_scope_matches, so the hook stands
  # down after its turn-ended touch.
  rm -f "$HOME_DIR/state/$id.turn-ended"
  printf '{"hook_event_name":"stop","cwd":"%s"}\n' "$WT_DIR" \
    | FM_ROOT_OVERRIDE="$shimroot" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" \
      KIRO_WORKSPACE_ROOT="$WT_DIR" FM_KIRO_TASK_ID="$id" FM_KIRO_STATE="$HOME_DIR/state" bash "$hook" --kiro-home "$kh"
  assert_present "$HOME_DIR/state/$id.turn-ended" "the turn-ended touch must still fire in a crew worktree"
  [ ! -s "$arm_log" ] \
    || fail "the primary re-arm must stand down in a linked crew/scout worktree"
  pass "fm-spawn: the tracked kiro-cli hook re-arms only in primary scope"
}

# --- 5. hook commands: any folder, no launcher environment ------------------

# Print every command a Kiro hook document registers: the V3 `.kiro/hooks`
# array shape or the V2 agent's per-event map.
kiro_hook_commands() {  # <hook-document>
  jq -r 'if (.hooks | type) == "array" then .hooks[].action.command else .hooks[][].command end' "$1"
}

test_every_firstmate_kiro_hook_command_works_from_any_folder_without_launch_env() {
  # Kiro runs each hook command through /bin/sh, and a session resumed with
  # plain kiro-cli carries none of the launcher's exports. Every Firstmate-owned
  # registration must therefore reach the tracked adapter from an unrelated
  # folder with a scrubbed environment: a relative script path or an env-only
  # fallback exits 127 here and leaves no probe arrival. The tracked documents
  # are enumerated, so a new tracked hook file is covered without editing this.
  local id v2_id rec foreign probe entry workspace doc cmd rc before after checked=0
  local v2_case v2_home v2_wt primary_dir primary_fake
  local -a docs=()
  id="kiro-anyfolder-z15-$$"
  rec=$(make_kiro_spawn_case anyfolder "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1 \
    || fail "V3 Kiro spawn for the any-folder case failed"
  docs+=("$WT_DIR|$WT_DIR/.kiro/hooks/fm-firstmate-$id.json")

  v2_id="kiro-anyfolder-v2-z15-$$"
  rec=$(make_kiro_spawn_case anyfolder-v2 "$v2_id")
  IFS='|' read -r v2_case v2_home _ v2_wt _ <<EOF
$rec
EOF
  FM_KIRO_ENGINE=v2 run_kiro_spawn "$v2_case" "$v2_home" "$v2_case/project" "$v2_wt" "$v2_case/fake/fakebin" \
    "$v2_id" --model auto >/dev/null 2>&1 || fail "V2 Kiro spawn for the any-folder case failed"
  docs+=("$v2_wt|$v2_home/state/$v2_id.kiro-home/agents/firstmate-kiro-v2-$v2_id.json")

  primary_dir="$TMP_ROOT/anyfolder-primary"
  primary_fake=$(fm_fakebin "$primary_dir/fake")
  cat > "$primary_fake/kiro-cli" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = --version ] && echo "kiro-cli 2.22.1"
exit 0
SH
  chmod +x "$primary_fake/kiro-cli"
  mkdir -p "$primary_dir/home/state"
  PATH="$primary_fake:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$primary_dir/home" \
    "$ROOT/bin/fm-kiro-primary.sh" --v2 >/dev/null 2>&1 || fail "V2 primary launcher failed"
  docs+=("$ROOT|$primary_dir/home/state/.kiro-primary-home/agents/firstmate-kiro-v2.json")

  while IFS= read -r doc; do
    [ -n "$doc" ] && docs+=("$ROOT|$ROOT/$doc")
  done <<EOF
$(git -C "$ROOT" ls-files -- '.kiro/hooks/*.json')
EOF

  foreign="$TMP_ROOT/anyfolder-foreign"
  probe="$TMP_ROOT/anyfolder.probe"
  mkdir -p "$foreign"
  : > "$probe"
  for entry in "${docs[@]}"; do
    workspace=${entry%%|*}
    doc=${entry#*|}
    assert_present "$doc" "Firstmate-owned Kiro hook document is missing"
    while IFS= read -r cmd; do
      [ -n "$cmd" ] || continue
      before=$(grep -c '^at=' "$probe")
      rc=0
      printf '{"session_id":"sess_anyfolder","hook_event_name":"PostToolUse","cwd":"%s"}' "$workspace" \
        | (cd "$foreign" && env -i HOME="$foreign" PATH="$BASE_PATH" \
          FM_KIRO_HOOK_PROBE_FILE="$probe" FM_STATE_OVERRIDE="$foreign/no-state" /bin/sh -c "$cmd") \
        >/dev/null 2>&1 || rc=$?
      after=$(grep -c '^at=' "$probe")
      [ "$rc" -eq 0 ] && [ "$after" -eq $((before + 1)) ] \
        || fail "a hook command in $doc did not reach the tracked adapter from $foreign without launcher environment (exit $rc): $cmd"
      checked=$((checked + 1))
    done <<EOF
$(kiro_hook_commands "$doc")
EOF
  done
  [ "$checked" -ge 17 ] || fail "only $checked Kiro hook commands were exercised; the registrations were not all found"
  grep -q "^at=.* pwd=$foreign\$" "$probe" || fail "the probe did not record the foreign folder as the hook's working directory"
  pass "every Firstmate-owned Kiro hook command ($checked) reaches the adapter from any folder without launcher environment"
}

test_kiro_resumed_worker_hooks_bind_only_through_the_recorded_session() {
  # A worker resumed with plain `kiro-cli --resume-id` has no FM_KIRO_* or
  # KIRO_HOME in its environment. Its task hook still binds through the baked
  # KIRO_HOME, and it may write busy state only under the generation a launched
  # incarnation recorded for that same conversation, so a relaunch still
  # rejects every older conversation.
  local id rec state kh doc gen new_gen out foreign
  local -a launched relaunched
  id="kiro-resume-z16-$$"
  rec=$(make_kiro_spawn_case resume "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1 \
    || fail "Kiro spawn for the resume case failed"
  state="$HOME_DIR/state"
  kh="$state/$id.kiro-home"
  doc="$WT_DIR/.kiro/hooks/fm-firstmate-$id.json"
  gen=$(cat "$state/$id.busy-gen") || fail "Kiro spawn did not arm a busy generation"
  foreign="$CASE_DIR/foreign"
  mkdir -p "$foreign"
  launched=(FM_KIRO_TASK_ID="$id" FM_KIRO_STATE="$state" FM_KIRO_BUSY_GEN="$gen" KIRO_HOME="$kh")
  # The launched incarnation of sess_a passed the worker tool check, so its
  # resumed conversation keeps its tools.
  printf 'sess_a read_file\n' > "$kh/.fm-kiro-tools-ok"
  fire() {  # <trigger> <session-id> [launch environment...]
    local trigger=$1 session=$2 cmd
    shift 2
    cmd=$(jq -r --arg t "$trigger" '.hooks[] | select(.trigger == $t) | .action.command' "$doc")
    printf '{"session_id":"%s","hook_event_name":"%s","cwd":"%s"}' "$session" "$trigger" "$WT_DIR" \
      | (cd "$foreign" && env -i HOME="$HOME_DIR" PATH="$BASE_PATH" FM_STATE_OVERRIDE="$foreign/no-state" \
        "$@" /bin/sh -c "$cmd")
  }
  classify() { fm_busy_classify tmux fake:win kiro-cli "$id" "$state" 'no rendered anchors'; }

  rm -f "$state/$id.turn-ended"
  fire Stop sess_a
  assert_present "$state/$id.turn-ended" "a resumed worker's Stop must still notify its own task"
  out=$(classify)
  [ "$out" = "busy fm-spawn" ] || fail "no launched incarnation spoke for sess_a yet, so busy state must not move, got '$out'"

  fire UserPromptSubmit sess_a "${launched[@]}"
  [ "$(classify)" = "busy kiro-hook" ] || fail "the launched incarnation's prompt must open busy"

  rm -f "$state/$id.turn-ended" "$state/$id.progress"
  fire Stop sess_a
  [ "$(classify)" = "idle kiro-hook" ] || fail "the resumed conversation's Stop must close busy state"
  assert_present "$state/$id.turn-ended" "the resumed conversation's Stop must notify the task"
  fire UserPromptSubmit sess_a
  [ "$(classify)" = "busy kiro-hook" ] || fail "the resumed conversation's prompt must open busy state"
  fire PreToolUse sess_a
  assert_present "$state/$id.progress" "the resumed conversation's tool use must publish progress"
  fire Stop sess_a
  [ "$(classify)" = "idle kiro-hook" ] || fail "the resumed conversation's final Stop must close busy state"

  fire UserPromptSubmit sess_other
  [ "$(classify)" = "idle kiro-hook" ] || fail "a conversation the incarnation never recorded must change nothing"

  new_gen=$("$ROOT/bin/fm-busy-event.sh" arm "$state" "$id") || fail "Kiro generation replacement failed"
  relaunched=(FM_KIRO_TASK_ID="$id" FM_KIRO_STATE="$state" FM_KIRO_BUSY_GEN="$new_gen" KIRO_HOME="$kh")
  fire UserPromptSubmit sess_a
  [ "$(classify)" = "busy fm-spawn" ] || fail "an older resumed conversation must not write under a replacement generation"
  fire Stop sess_b "${relaunched[@]}"
  [ "$(classify)" = "idle kiro-hook" ] || fail "the replacement incarnation's Stop must close busy state"
  fire UserPromptSubmit sess_a
  fire UserPromptSubmit sess_a "${launched[@]}"
  [ "$(classify)" = "idle kiro-hook" ] || fail "no older conversation or incarnation may reopen busy after a relaunch"
  fire UserPromptSubmit sess_b
  [ "$(classify)" = "busy kiro-hook" ] || fail "the replacement incarnation's own conversation must bind when resumed"
  pass "Kiro: a resumed worker reaches its task and binds only through its recorded conversation"
}

test_kiro_resumed_primary_retakes_a_dead_lock_and_stop_returns_promptly() {
  # Kiro fires SessionStart only for a conversation's first prompt, so a
  # primary resumed after its old process died reaches UserPromptSubmit with a
  # dead lock owner. The tracked hook must take the helm there, never while a
  # live session holds the lock. With a task in flight, no watcher, and no
  # endpoint, its Stop answers at once with one block reply and forks no arm,
  # because the continuation's own checkpoint starts the watcher.
  local dir root state log harness dead owner prompt_cmd stop_cmd out elapsed arm_secs
  dir="$TMP_ROOT/resumed-primary"
  root="$dir/firstmate"
  state="$root/state"
  log="$dir/calls.log"
  mkdir -p "$root/bin" "$state" "$dir/foreign"
  git -C "$root" init -q
  : > "$root/AGENTS.md"
  for f in "$ROOT"/bin/*; do ln -s "$f" "$root/bin/${f##*/}"; done
  rm -f "$root/bin/fm-sessionstart-run.sh" "$root/bin/fm-watch-arm.sh" "$root/bin/fm-wake-drain.sh"
  cat > "$root/bin/fm-sessionstart-run.sh" <<SH
#!/usr/bin/env bash
printf 'session-open %s\n' "\$*" >> '$log'
"\$(dirname "\$0")/fm-lock.sh" >/dev/null 2>&1 || printf 'lock refused\n' >> '$log'
printf 'DIGEST: fake session start\n'
SH
  # A Stop that waited on this arm would take at least its full sleep, so the
  # bound below sits at the sleep rather than at a wall-clock guess a loaded
  # host can exceed.
  arm_secs=20
  cat > "$root/bin/fm-watch-arm.sh" <<SH
#!/usr/bin/env bash
sleep $arm_secs
printf 'arm\n' >> '$log'
SH
  cat > "$root/bin/fm-wake-drain.sh" <<SH
#!/usr/bin/env bash
printf 'drain\n' >> '$log'
SH
  chmod +x "$root/bin/fm-sessionstart-run.sh" "$root/bin/fm-watch-arm.sh" "$root/bin/fm-wake-drain.sh"
  : > "$state/task.meta"
  : > "$log"
  harness=$(fm_fakebin "$dir/harness")
  ln -s /bin/bash "$harness/kiro-cli"
  prompt_cmd=$(jq -r '.hooks[] | select(.trigger == "UserPromptSubmit") | .action.command' "$ROOT/.kiro/hooks/fm-firstmate.json")
  stop_cmd=$(jq -r '.hooks[] | select(.trigger == "Stop") | .action.command' "$ROOT/.kiro/hooks/fm-firstmate.json")
  cat > "$dir/session.sh" <<'SH'
fire() {  # <event> <command>
  printf '{"session_id":"sess_resumed","hook_event_name":"%s","cwd":"%s"}' "$1" "$FM_TEST_ROOT" | /bin/sh -c "$2"
}
printf '%s\n' "$$" > "$FM_TEST_DIR/session.pid"
fire UserPromptSubmit "$FM_TEST_PROMPT_CMD" > "$FM_TEST_DIR/prompt.out"
fire UserPromptSubmit "$FM_TEST_PROMPT_CMD" >> "$FM_TEST_DIR/prompt.out"
[ "${FM_TEST_STOP:-0}" = 1 ] || exit 0
start=$SECONDS
fire Stop "$FM_TEST_STOP_CMD" > "$FM_TEST_DIR/stop.out"
printf '%s\n' $((SECONDS - start)) > "$FM_TEST_DIR/stop.seconds"
SH
  run_session() {  # [FM_TEST_STOP=1]
    (cd "$dir/foreign" && env -i HOME="$dir" PATH="$BASE_PATH" FM_TEST_DIR="$dir" FM_TEST_ROOT="$root" \
      FM_TEST_PROMPT_CMD="$prompt_cmd" FM_TEST_STOP_CMD="$stop_cmd" "$@" "$harness/kiro-cli" "$dir/session.sh")
  }

  "$harness/kiro-cli" -c 'sleep 30; :' &
  owner=$!
  printf '%s\n' "$owner" > "$state/.lock"
  run_session
  kill "$owner" 2>/dev/null || true
  wait "$owner" 2>/dev/null || true
  assert_not_contains "$(cat "$log")" "session-open" "a live lock owner must keep a second session read-only"
  [ "$(cat "$state/.lock")" = "$owner" ] || fail "a second session must never rewrite a live owner's lock"

  sh -c 'exit 0' &
  dead=$!
  wait "$dead" 2>/dev/null || true
  printf '%s\n' "$dead" > "$state/.lock"
  : > "$log"
  printf '{"session_id":"sess_inherited","hook_event_name":"UserPromptSubmit","cwd":"%s"}' "$dir/foreign" \
    | (cd "$dir/foreign" && env -i HOME="$dir" PATH="$BASE_PATH" FM_KIRO_PRIMARY_HOOK=1 \
      "$harness/kiro-cli" "$root/bin/fm-kiro-turnend-hook.sh") >/dev/null
  assert_not_contains "$(cat "$log")" "session-open" \
    "a primary registration declared by another workspace must never open this home's session"
  run_session FM_TEST_STOP=1
  out=$(cat "$dir/prompt.out")
  [ "$(grep -c '^session-open --source startup$' "$log")" -eq 1 ] \
    || fail "a resumed primary's first prompt must run the session-open path exactly once: $(cat "$log")"
  assert_contains "$out" "DIGEST: fake session start" "the session-open digest must reach the prompt's context"
  assert_contains "$out" "KIRO_PRIMARY_ENDPOINT:" "the session-open path must report the doorbell endpoint"
  [ "$(head -n 1 "$state/.lock")" = "$(cat "$dir/session.pid")" ] \
    || fail "the resumed primary did not retake the dead owner's lock"
  elapsed=$(cat "$dir/stop.seconds")
  [ "$elapsed" -lt "$arm_secs" ] || fail "the Stop held the turn end for ${elapsed}s"
  [ "$(jq -r '.decision' "$dir/stop.out" 2>/dev/null)" = block ] \
    || fail "the resumed primary's blind Stop did not answer with a block reply: $(cat "$dir/stop.out")"
  sleep 1
  ! grep -q '^arm$' "$log" || fail "the resumed primary's blocked Stop also forked an arm"
  pass "Kiro: a resumed primary retakes a dead lock on its first prompt and its blind Stop answers with one block reply without holding the turn"
}

test_kiro_effort_xhigh_and_max_ride_the_launch() {
  local id rec launch
  id="kiro-xhigh-z9-$$"
  rec=$(make_kiro_spawn_case xhigh "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" \
    --model auto --effort xhigh >/dev/null 2>&1
  launch=$(cat "$CASE_DIR/launch.log")
  assert_contains "$launch" "--effort 'xhigh'" "kiro-cli natively supports --effort xhigh and must pass it"
  pass "fm-spawn: kiro-cli passes the native xhigh effort level"
}

test_kiro_v2_is_only_an_explicit_compatibility_fallback() {
  local id rec launch
  id="kiro-v2-fallback-z10-$$"
  rec=$(make_kiro_spawn_case v2-fallback "$id")
  read_kiro_spawn_record "$rec"
  FM_KIRO_ENGINE=v2 run_kiro_spawn     "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1
  launch=$(cat "$CASE_DIR/launch.log")
  assert_contains "$launch" "chat --v2 --trust-all-tools --agent 'firstmate-kiro-v2-$id'"     "explicit V2 fallback lost its engine, trust flag, or distinct agent"
  assert_absent "$WT_DIR/.kiro/agents/firstmate-kiro-$id.json"     "V2 fallback must not install the V3 project agent"
  assert_absent "$WT_DIR/.kiro/hooks/fm-firstmate-$id.json"     "V2 fallback must not install expanded V3 hooks"
  assert_present "$HOME_DIR/state/$id.kiro-home/agents/firstmate-kiro-v2-$id.json"     "explicit V2 fallback did not materialize its legacy embedded-hook agent"
  pass "fm-spawn: V2 remains available only through explicit FM_KIRO_ENGINE=v2"
}

test_kiro_raw_launch_command_gets_the_default_engine() {
  local id rec out rc
  id="kiro-raw-engine-$$"
  rec=$(make_kiro_spawn_case raw-engine "$id")
  read_kiro_spawn_record "$rec"
  out=$(run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" \
    --harness "kiro-cli chat --v3 -a raw"); rc=$?
  expect_code 0 "$rc" "a raw launch command whose executable is kiro-cli should spawn: $out"
  assert_grep 'harness=kiro-cli' "$HOME_DIR/state/$id.meta" "the raw launch should be recorded as a kiro-cli task"
  assert_present "$WT_DIR/.kiro/hooks/fm-firstmate-$id.json" "a raw kiro-cli launch should get the default V3 project hooks"
  rec=$(make_kiro_spawn_case raw-engine-bad "$id-bad")
  read_kiro_spawn_record "$rec"
  out=$(FM_KIRO_ENGINE=v9 run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id-bad" \
    --harness "kiro-cli chat --v3 -a raw"); rc=$?
  expect_code 2 "$rc" "a raw kiro-cli launch with an unknown FM_KIRO_ENGINE should refuse"
  assert_contains "$out" "FM_KIRO_ENGINE must be v3" "the refusal should name the engine variable"
  assert_absent "$HOME_DIR/state/$id-bad.meta" "a refused spawn must not publish a task record"
  pass "fm-spawn: a raw kiro-cli launch command resolves the Kiro engine like the verified launch"
}

test_kiro_v3_project_files_are_regular_copies_and_refuse_different_existing() {
  local ws kh id hook rc clean_ws clean_kh agent
  id="kiro-copy-z14-$$"
  ws="$TMP_ROOT/v3-copy-refuse-ws"; kh="$TMP_ROOT/v3-copy-refuse-home"
  mkdir -p "$ws/.kiro/hooks" "$kh"
  hook="$ws/.kiro/hooks/fm-firstmate-$id.json"
  printf '%s\n' '{"captain-owned":"different"}' > "$hook"
  # shellcheck source=/dev/null
  . "$ROOT/bin/fm-kiro-lib.sh"
  rc=0
  fm_kiro_install_v3_project_config "$ws" "$id" "$kh" || rc=$?
  [ "$rc" -ne 0 ] || fail "a different existing Kiro hook file must refuse installation"
  [ ! -L "$hook" ] || fail "a refused destination must not be converted to a symlink"
  [ "$(cat "$hook")" = '{"captain-owned":"different"}' ] \
    || fail "a different existing Kiro hook file must remain untouched"

  clean_ws="$TMP_ROOT/v3-copy-clean-ws"; clean_kh="$TMP_ROOT/v3-copy-clean-home"
  mkdir -p "$clean_ws" "$clean_kh"
  fm_kiro_install_v3_project_config "$clean_ws" "$id" "$clean_kh" \
    || fail "regular Kiro project copies should install"
  agent="$clean_ws/.kiro/agents/firstmate-kiro-$id.json"
  hook="$clean_ws/.kiro/hooks/fm-firstmate-$id.json"
  assert_absent "$agent" "no kind gets a generated Kiro agent; every V3 session runs on the default agent"
  [ -f "$hook" ] && [ ! -L "$hook" ] || fail "the Kiro hook bridge must be a regular file"
  cmp -s "$hook" "$clean_kh/project/.kiro/hooks/fm-firstmate-$id.json" \
    || fail "the Kiro hook bridge must match its isolated-home payload"
  fm_kiro_remove_v3_project_config "$clean_ws" "$id" \
    || fail "Kiro project copy cleanup should succeed"
  assert_absent "$hook" "Kiro cleanup must remove the regular hook bridge"
  # A relaunch over a session spawned before the default-agent move drops its
  # generated agent, so the replacement can never select it.
  mkdir -p "${agent%/*}"
  printf '{}\n' > "$agent"
  fm_kiro_install_v3_project_config "$clean_ws" "$id" "$clean_kh" secondmate \
    || fail "reinstalling over a retired generated agent should succeed"
  assert_absent "$agent" "a reinstall must remove a retired generated Kiro agent"
  pass "fm-kiro-lib: Kiro uses regular isolated-home copies and refuses a different file"
}

test_kiro_v3_workers_consult_a_read_only_opus_oracle_and_nobody_else_does() {
  # A ship or scout worker runs on Kiro's default agent and may call a
  # read-only Opus advisor through Kiro's V3 sub-agent tool, which its tool
  # check then requires. A secondmate and a caller that names no kind also run
  # on the default agent but get no oracle and no oracle rule. The oracle must
  # read and search but never write, run shell, or delegate, by tool list AND by
  # permission rule (a rule holds under -a; verified live on kiro-cli 2.29.0).
  local kind ws kh id agent oracle section
  . "$ROOT/bin/fm-kiro-lib.sh"
  for kind in ship scout; do
    id="kiro-oracle-$kind-$$"; ws="$TMP_ROOT/oracle-$kind-ws"; kh="$TMP_ROOT/oracle-$kind-home"
    mkdir -p "$ws" "$kh"
    fm_kiro_install_v3_project_config "$ws" "$id" "$kh" "$kind" || fail "$kind V3 project config install failed"
    agent="$ws/.kiro/agents/firstmate-kiro-$id.json"
    oracle="$ws/.kiro/agents/firstmate-oracle-$id.json"
    assert_absent "$agent" "a $kind worker runs on Kiro's default agent and must get no generated agent"
    grep -qx invoke_sub_agent "$kh/.fm-kiro-required-tools" \
      || fail "a $kind worker with an oracle must require the sub-agent tool"
    section=$(fm_kiro_worker_brief_section "$id" "$kind")
    case "$section" in
      *"hard architecture question"*"never for routine coding"*"Call invoke_sub_agent with name firstmate-oracle-$id "*) ;;
      *) fail "a $kind worker's launch brief section must carry the oracle rule naming its oracle agent: $section" ;;
    esac
    assert_contains "$section" "# Kiro turn limit" "a $kind worker's launch brief must tell it about Kiro's turn limit"
    [ -f "$oracle" ] && [ ! -L "$oracle" ] || fail "a $kind worker's oracle must be a regular project copy"
    cmp -s "$oracle" "$kh/project/.kiro/agents/firstmate-oracle-$id.json" \
      || fail "the $kind oracle copy must match its isolated-home payload"
    jq -e --arg n "firstmate-oracle-$id" '.name == $n and .model == "claude-opus-5.5"' "$oracle" >/dev/null \
      || fail "the $kind oracle must be named for its task and run on claude-opus-5.5"
    jq -e '(.tools == .allowedTools) and ((.tools | index("read_file") != null and index("grep_search") != null and index("file_search") != null and index("web_fetch") != null and index("remote_web_search") != null)) and ((.tools + .allowedTools) | all(. != "*" and . != "execute_bash" and . != "fs_write" and . != "invoke_sub_agent" and . != "write_file" and . != "str_replace"))' "$oracle" >/dev/null \
      || fail "the $kind oracle must read and search but carry no write, shell, or sub-agent tool: $(jq -c .tools "$oracle")"
    jq -e '[.permissions.rules[] | select(.effect == "deny") | .capability] | sort == ["fs_write", "shell", "subagent"]' "$oracle" >/dev/null \
      || fail "the $kind oracle must deny shell, fs_write, and subagent by permission rule"
    if command -v kiro-cli >/dev/null 2>&1 && case "$(kiro-cli --version 2>/dev/null)" in 'kiro-cli '*) true ;; *) false ;; esac; then
      KIRO_HOME="$kh" kiro-cli agent validate --path "$oracle" >"$TMP_ROOT/oracle-validate.log" 2>&1 \
        || fail "installed kiro-cli rejected the generated $kind oracle: $(cat "$TMP_ROOT/oracle-validate.log")"
    fi
    fm_kiro_remove_v3_project_config "$ws" "$id" || fail "$kind cleanup should succeed"
    assert_absent "$oracle" "cleanup must remove the $kind oracle copy"
  done
  for kind in secondmate ''; do
    id="kiro-nooracle-${kind:-none}-$$"; ws="$TMP_ROOT/nooracle-${kind:-none}-ws"; kh="$TMP_ROOT/nooracle-${kind:-none}-home"
    mkdir -p "$ws" "$kh"
    fm_kiro_install_v3_project_config "$ws" "$id" "$kh" $kind || fail "install without an oracle failed (kind='$kind')"
    assert_absent "$ws/.kiro/agents/firstmate-oracle-$id.json" "kind '$kind' must not receive an oracle"
    assert_absent "$ws/.kiro/agents/firstmate-kiro-$id.json" "kind '$kind' runs on Kiro's default agent and must get no generated agent"
    [ -z "$(fm_kiro_worker_brief_section "$id" "$kind")" ] || fail "kind '$kind' must not be told about an oracle or the worker turn limit"
    ! grep -qx invoke_sub_agent "$kh/.fm-kiro-required-tools" 2>/dev/null \
      || fail "kind '$kind' has no oracle, so its tool check must not require the sub-agent tool"
  done
  pass "fm-kiro-lib: every V3 kind runs on the default agent; only ship and scout workers get a read-only Opus oracle"
  id="kiro-oracle-off-$$"; ws="$TMP_ROOT/oracle-off-ws"; kh="$TMP_ROOT/oracle-off-home"
  mkdir -p "$ws" "$kh" "$TMP_ROOT/oracle-off-config"
  printf 'off\n' >"$TMP_ROOT/oracle-off-config/kiro-oracle"
  for kind in ship scout; do
    rm -rf "$ws" "$kh"; mkdir -p "$ws" "$kh"
    fm_kiro_install_v3_project_config "$ws" "$id" "$kh" "$kind" "$TMP_ROOT/oracle-off-config" || fail "install with the oracle off failed ($kind)"
    assert_absent "$ws/.kiro/agents/firstmate-oracle-$id.json" "an off home must not install an oracle for a $kind"
    assert_absent "$kh/project/.kiro/agents/firstmate-oracle-$id.json" "an off home must not publish an oracle payload for a $kind"
    assert_absent "$ws/.kiro/agents/firstmate-kiro-$id.json" "an off home's $kind worker still runs on Kiro's default agent"
    ! grep -qx invoke_sub_agent "$kh/.fm-kiro-required-tools" \
      || fail "an off home's $kind worker must not require the sub-agent tool"
    section=$(fm_kiro_worker_brief_section "$id" "$kind" "$TMP_ROOT/oracle-off-config")
    assert_not_contains "$section" "# Kiro oracle" "an off home's $kind worker must carry no oracle rule"
    assert_contains "$section" "# Kiro turn limit" "an off home's $kind worker must still be told about Kiro's turn limit"
  done
  printf 'on\n' >"$TMP_ROOT/oracle-off-config/kiro-oracle"
  rm -rf "$ws" "$kh"; mkdir -p "$ws" "$kh"
  fm_kiro_install_v3_project_config "$ws" "$id" "$kh" ship "$TMP_ROOT/oracle-off-config" || fail "install with the oracle setting on failed"
  [ -f "$ws/.kiro/agents/firstmate-oracle-$id.json" ] || fail "any setting other than off must keep the oracle"
  pass "fm-kiro-lib: config/kiro-oracle off removes the oracle and its tool; any other content keeps it"
}

test_kiro_project_skills_resolve_to_the_firstmate_skill_tree() {
  local kiro_skills agents_skills
  kiro_skills=$(cd "$ROOT/.kiro/skills" 2>/dev/null && pwd -P) \
    || fail "kiro-cli discovers project skills only in .kiro/skills, which does not resolve in this checkout"
  agents_skills=$(cd "$ROOT/.agents/skills" && pwd -P)
  assert_equals "$agents_skills" "$kiro_skills" ".kiro/skills must resolve to .agents/skills"
  assert_present "$ROOT/.kiro/skills/stow/SKILL.md" "kiro-cli must reach the stow skill through .kiro/skills"
  pass "Kiro project skills: .kiro/skills resolves to the Firstmate .agents/skills tree"
}

test_kiro_v3_sessions_get_no_generated_agent_and_check_their_tools() {
  # Every V3 kind runs on Kiro's default agent: a generated agent's tool list
  # silently resolved CLI aliases to no tool on kiro-cli 2.32.0, so no kind gets
  # one, and every kind fm-spawn launches lists the tools its worker tool check
  # requires. A caller naming no kind gets hooks only.
  local ws id kh kind want got
  # shellcheck source=/dev/null
  . "$ROOT/bin/fm-kiro-lib.sh"
  for kind in ship scout secondmate ''; do
    id="kiro-noagent-${kind:-none}-$$"; ws="$TMP_ROOT/noagent-${kind:-none}-ws"; kh="$TMP_ROOT/noagent-${kind:-none}-home"
    mkdir -p "$ws" "$kh"
    fm_kiro_install_v3_project_config "$ws" "$id" "$kh" $kind || fail "V3 project config install failed (kind='$kind')"
    assert_absent "$ws/.kiro/agents/firstmate-kiro-$id.json" "kind '$kind' must get no generated workspace agent"
    assert_absent "$kh/project/.kiro/agents/firstmate-kiro-$id.json" "kind '$kind' must get no generated agent payload"
    assert_present "$ws/.kiro/hooks/fm-firstmate-$id.json" "kind '$kind' must still get its task hooks"
    case "$kind" in
      ship|scout) want="read_file fs_write execute_bash invoke_sub_agent" ;;
      secondmate) want="read_file fs_write execute_bash" ;;
      *) want= ;;
    esac
    got=$(cat "$kh/.fm-kiro-required-tools" 2>/dev/null | paste -sd' ' -)
    [ "$got" = "$want" ] || fail "kind '$kind' must require exactly '$want' from its worker tool check, got '$got'"
  done
  pass "fm-kiro-lib: no V3 kind gets a generated agent, and every spawned kind's tools are checked"
}

test_kiro_primary_launcher_defaults_v3_and_persists_its_home() {
  local dir fakebin log out
  dir="$TMP_ROOT/primary-launcher"; fakebin=$(fm_fakebin "$dir/fake")
  mkdir -p "$dir/home/state"; log="$dir/launch.log"
  cat > "$fakebin/kiro-cli" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then printf 'kiro-cli 2.22.1\n'; exit 0; fi
printf 'args=' >> "$FM_PRIMARY_KIRO_LOG"
printf ' <%s>' "$@" >> "$FM_PRIMARY_KIRO_LOG"
printf '\nhome=%s\ndata=%s\nlog=%s\n'   "${KIRO_HOME:-}" "${KIRO_DATA_DIR:-}" "${KIRO_CHAT_LOG_FILE:-}"   >> "$FM_PRIMARY_KIRO_LOG"
SH
  chmod +x "$fakebin/kiro-cli"
  PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home"     FM_PRIMARY_KIRO_LOG="$log" "$ROOT/bin/fm-kiro-primary.sh" --model auto
  assert_grep 'args= <chat> <--v3> <-a> <--model> <auto>' "$log"     "primary launcher did not default to trusted V3 on Kiro's default agent"
  assert_not_contains "$(cat "$log")" "<--agent>" "a V3 primary must run on Kiro's default agent, not a named one"
  assert_grep "home=$dir/home/state/.kiro-primary-home" "$log"     "primary launcher did not use its persistent isolated home"
  assert_grep '"chat.enableKnowledge": false'     "$dir/home/state/.kiro-primary-home/settings/cli.json"     "primary home did not disable knowledge"
  mkdir -p "$dir/home/state/.kiro-primary-home/sessions"
  printf 'keep\n' > "$dir/home/state/.kiro-primary-home/sessions/preserved"
  : > "$log"
  PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home"     FM_PRIMARY_KIRO_LOG="$log" "$ROOT/bin/fm-kiro-primary.sh" --v2
  assert_grep 'args= <chat> <--v2> <--trust-all-tools> <--agent> <firstmate-kiro-v2>' "$log"     "primary launcher's explicit V2 fallback lost its legacy trust or agent"
  assert_present "$dir/home/state/.kiro-primary-home/sessions/preserved"     "relaunch rewrote the persistent primary home instead of preserving sessions"
  out=$(PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home"     FM_PRIMARY_KIRO_LOG="$log" "$ROOT/bin/fm-kiro-primary.sh" --agent other 2>&1) &&     fail "primary launcher accepted a caller-supplied agent: $out"
  assert_contains "$out" 'owned by fm-kiro-primary.sh'     "primary launcher did not explain its fixed agent boundary"
  pass "fm-kiro-primary: V3 is default, V2 explicit, and the isolated home persists"
}

test_kiro_secondmate_uses_v3_project_scope_and_isolated_home() {
  local id rec mate out rc launch
  id="kiro-secondmate-v3-z11-$$"
  rec=$(make_kiro_spawn_case secondmate-v3 "$id")
  read_kiro_spawn_record "$rec"
  mate="$CASE_DIR/mate"
  git clone -q "$ROOT" "$CASE_DIR/mate-base"
  git -C "$CASE_DIR/mate-base" worktree add -q --detach "$mate" HEAD
  mkdir -p "$mate/data" "$mate/state" "$mate/config" "$mate/projects"
  printf '%s\n' "$id" > "$mate/.fm-secondmate-home"
  out=$(HOME="$HOME_DIR" FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR"     FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data"     FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config"     FM_SKIP_SECONDMATE_INHERIT=1 FM_SKIP_SECONDMATE_SYNC=1 FM_SPAWN_NO_GUARD=1     FM_FAKE_PANE_PATH="$mate" TMUX="fake,1,0"     FM_FAKE_LAUNCH_LOG="$CASE_DIR/launch.log" FM_FAKE_POINTER_LOG="$CASE_DIR/pointer.log"     FM_FAKE_KIRO_STATE="$CASE_DIR/kiro.state" FM_FAKE_KIRO_TRUST_ENTER_LOG="$CASE_DIR/trust-enter.log"     FM_FAKE_KIRO_TRUST=suppressed FM_FAKE_KIRO_READY=yes     FM_FAKE_TMUX_VISIBLE_FAILS=no FM_FAKE_TMUX_CALL_LOG="$CASE_DIR/tmux-calls.log"     FM_FAKE_TMUX_KILLED="$CASE_DIR/tmux-killed" FM_KIRO_READY_POLLS=3 FM_KIRO_POLL_INTERVAL=0     PATH="$FAKEBIN_DIR:$BASE_PATH"     "$SPAWN" "$id" "$mate" --harness kiro-cli --secondmate 2>&1); rc=$?
  expect_code 0 "$rc" "Kiro secondmate spawn should succeed"$'\n'"$out"
  launch=$(cat "$CASE_DIR/launch.log")
  assert_contains "$launch" "chat --v3 -a " "secondmate did not launch trusted on V3"
  assert_not_contains "$launch" "--agent " "a V3 secondmate must run on Kiro's default agent, not a generated one"
  assert_contains "$launch" "KIRO_DUMP_REQUESTS=1 KIRO_DUMP_REQUESTS_DIR='$HOME_DIR/state/$id.kiro-home/requests'" \
    "a V3 secondmate must record its model requests where the worker tool check reads them"
  assert_absent "$mate/.kiro/agents/firstmate-kiro-$id.json"     "a secondmate home must get no generated agent"
  assert_present "$mate/.kiro/hooks/fm-firstmate-$id.json"     "secondmate home lacks its project-scoped V3 hook"
  assert_absent "$mate/.kiro/agents/firstmate-oracle-$id.json" "a secondmate must not receive the worker oracle"
  assert_absent "$HOME_DIR/state/$id.kiro-home/.fm-kiro-steer-inject" "a secondmate keeps its typed doorbell, not worker in-turn steering"
  [ "$(paste -sd' ' - < "$HOME_DIR/state/$id.kiro-home/.fm-kiro-required-tools")" = "read_file fs_write execute_bash" ] \
    || fail "a secondmate's KIRO_HOME must list the tools its worker tool check requires"
  assert_not_contains "$(cat "$HOME_DIR/data/$id/launch-brief.md" 2>/dev/null)" "# Kiro oracle" "a secondmate must not be told about an oracle"
  assert_not_contains "$(cat "$HOME_DIR/data/$id/launch-brief.md" 2>/dev/null)" "# Kiro turn limit" "a secondmate is not resumed at Kiro's turn limit, so its brief must not promise it"
  assert_grep '"chat.enableKnowledge": false'     "$HOME_DIR/state/$id.kiro-home/settings/cli.json"     "secondmate Kiro home did not disable knowledge"
  assert_grep 'kind=secondmate' "$HOME_DIR/state/$id.meta"     "successful Kiro launch did not record secondmate kind"
  pass "fm-spawn: a Kiro secondmate runs on the default agent with its hooks, tool check, and a knowledge-disabled home"
}

test_kiro_missing_binary_refuses_before_pane_creation() {
  local id rec out rc sans_path
  id="kiro-missing-z10-$$"
  rec=$(make_kiro_spawn_case missing "$id")
  read_kiro_spawn_record "$rec"
  rm "$FAKEBIN_DIR/kiro-cli"
  # A dev host commonly has a real kiro-cli on BASE_PATH (~/.local/bin), which
  # would defeat the "binary absent" simulation; hide only kiro-cli.
  sans_path=$(fm_test_base_path_sans "$BASE_PATH" kiro-cli)
  rc=0
  out=$(HOME="$HOME_DIR" FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" \
    FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$WT_DIR" TMUX="fake,1,0" \
    FM_FAKE_LAUNCH_LOG="$CASE_DIR/launch.log" FM_FAKE_TMUX_CALL_LOG="$CASE_DIR/tmux-calls.log" \
    PATH="$FAKEBIN_DIR:$sans_path" \
    "$SPAWN" "$id" "$PROJ_DIR" --harness kiro-cli --mode no-mistakes --yolo off 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "a missing kiro-cli executable should refuse the spawn"
  assert_contains "$out" "kiro-cli executable not found on PATH" "missing kiro-cli diagnostic lacked its concrete reason"
  assert_contains "$out" "NOT the /usr/bin/kiro" "the diagnostic must warn against the Electron IDE"
  [ -s "$CASE_DIR/launch.log" ] && fail "a missing kiro-cli executable created a launch command" || true
  pass "fm-spawn: a missing kiro-cli executable refuses before pane creation and names the IDE hazard"
}

test_kiro_secondmate_is_supported() {
  # kiro-cli carries a verified primary supervision protocol, so a secondmate
  # launch must be ACCEPTED (never refused the way muse/gemini/agy are). The
  # spawn is expected to proceed into launch composition; it is stopped by a
  # missing binary here so the case never needs a live pane, while still proving
  # the kind gate let it through.
  local id rec out rc sans_path
  id="kiro-secondmate-z11-$$"
  rec=$(make_kiro_spawn_case secondmate-ok "$id")
  read_kiro_spawn_record "$rec"
  rm "$FAKEBIN_DIR/kiro-cli"
  sans_path=$(fm_test_base_path_sans "$BASE_PATH" kiro-cli)
  rc=0
  out=$(HOME="$HOME_DIR" FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" \
    FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    FM_SPAWN_NO_GUARD=1 PATH="$FAKEBIN_DIR:$sans_path" \
    "$SPAWN" "$id" --secondmate kiro-cli 2>&1) || rc=$?
  assert_not_contains "$out" "crewmate/scout adapter only" \
    "kiro-cli must not be refused as a crewmate/scout-only adapter; it has a primary supervision protocol"
  pass "fm-spawn: kiro-cli is accepted as a secondmate harness"
}

test_kiro_refuses_outside_an_isolated_worktree() {
  # Point the fake pane at the spawning project itself so the worktree
  # isolation assertion must refuse rather than tangle the primary checkout.
  local id rec out rc
  id="kiro-isolation-z12-$$"
  rec=$(make_kiro_spawn_case isolation "$id")
  read_kiro_spawn_record "$rec"
  rc=0
  out=$(HOME="$HOME_DIR" FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" \
    FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$PROJ_DIR" TMUX="fake,1,0" \
    FM_FAKE_LAUNCH_LOG="$CASE_DIR/launch.log" FM_FAKE_TMUX_CALL_LOG="$CASE_DIR/tmux-calls.log" \
    PATH="$FAKEBIN_DIR:$BASE_PATH" \
    "$SPAWN" "$id" "$PROJ_DIR" --harness kiro-cli --mode no-mistakes --yolo off 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "a spawn that never reaches an isolated worktree must refuse"
  assert_contains "$out" "isolated worktree" "the refusal must name the isolation requirement"
  [ -s "$CASE_DIR/launch.log" ] && fail "an un-isolated spawn must not compose a launch command" || true
  pass "fm-spawn: kiro-cli refuses to launch outside an isolated worktree"
}

# --- worker account pin (config/kiro-account) --------------------------------

# make_kiro_account_fake <fakebin> <case-dir>
# A kiro-cli that answers `whoami` the way the real one does - logged in only
# when $XDG_DATA_HOME/kiro-cli/data.sqlite3 exists - and records the
# XDG_DATA_HOME every check and the launched chat receive. The sign-in check
# runs with a cleared environment, so the log paths are written into it here.
make_kiro_account_fake() {
  local fakebin=$1 dir=$2
  cat > "$fakebin/kiro-cli" <<SH
#!/usr/bin/env bash
share=\${XDG_DATA_HOME:-\$HOME/.local/share}
case "\${1:-}" in
  whoami)
    printf '%s\n' "\${XDG_DATA_HOME-unset}" >> '$dir/kiro-checks'
    if [ -f "\$share/kiro-cli/data.sqlite3" ]; then
      echo 'Logged in'
      [ ! -f "\$share/kiro-cli/email" ] || printf 'Email: %s\n' "\$(cat "\$share/kiro-cli/email")"
      exit 0
    fi
    echo 'Not logged in'
    exit 1
    ;;
  --version) echo 'kiro-cli 2.35.1' ;;
  chat) printf 'XDG_DATA_HOME=%s\n' "\${XDG_DATA_HOME-unset}" > '$dir/kiro-worker' ;;
esac
exit 0
SH
  chmod +x "$fakebin/kiro-cli"
}

# kiro_logged_in_root <dir> [<email>]: a data root holding a Kiro login, whose
# whoami names <email> when one is given.
kiro_logged_in_root() {
  mkdir -p "$1/kiro-cli"
  : > "$1/kiro-cli/data.sqlite3"
  [ -z "${2:-}" ] || printf '%s\n' "$2" > "$1/kiro-cli/email"
}

# run_kiro_account_pane: execute the recorded launch in a pane whose ambient
# XDG_DATA_HOME names another, logged-in, account.
run_kiro_account_pane() {
  env -i HOME="$HOME_DIR" PATH="$FAKEBIN_DIR:$BASE_PATH" TERM=xterm \
    XDG_DATA_HOME="$CASE_DIR/ambient-share" \
    bash -c "$(cat "$CASE_DIR/launch.log")" || fail "the recorded Kiro launch failed in the synthetic pane"
}

new_kiro_account_case() {
  rec=$(make_kiro_spawn_case "$1" "$2")
  read_kiro_spawn_record "$rec"
  make_kiro_account_fake "$FAKEBIN_DIR" "$CASE_DIR"
  kiro_logged_in_root "$CASE_DIR/ambient-share"
}

test_kiro_account_pin_selects_the_data_root() {
  local id rec out rc launch
  id="kiro-acct-root-$$"
  new_kiro_account_case acct-root "$id"
  kiro_logged_in_root "$CASE_DIR/dev10"
  printf '%s\n' "$CASE_DIR/dev10" > "$HOME_DIR/config/kiro-account"
  out=$(XDG_DATA_HOME="$CASE_DIR/ambient-share" run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id"); rc=$?
  expect_code 0 "$rc" "a Kiro spawn pinned to a logged-in root should succeed: $out"
  assert_contains "$out" "account=$CASE_DIR/dev10" "the spawn should report the pinned account"
  assert_grep "account=$CASE_DIR/dev10" "$HOME_DIR/state/$id.meta" "the task record should carry the pinned account"
  [ "$(cat "$CASE_DIR/kiro-checks")" = "$CASE_DIR/dev10" ] \
    || fail "the login check should ask about the pinned root only: $(cat "$CASE_DIR/kiro-checks")"
  launch=$(cat "$CASE_DIR/launch.log")
  assert_contains "$launch" "XDG_DATA_HOME='$CASE_DIR/dev10' " "the launch should carry the pinned root"
  run_kiro_account_pane
  assert_grep "XDG_DATA_HOME=$CASE_DIR/dev10" "$CASE_DIR/kiro-worker" \
    "the worker should run under the pinned root, not the pane's ambient one"
  pass "fm-spawn: config/kiro-account launches Kiro with the pinned XDG_DATA_HOME"
}

test_kiro_account_pin_absent_or_ordinary_keeps_xdg_data_home() {
  local id rec out rc body
  for body in absent ordinary; do
    id="kiro-acct-$body-$$"
    new_kiro_account_case "acct-$body" "$id"
    [ "$body" = absent ] || printf 'ordinary\n' > "$HOME_DIR/config/kiro-account"
    out=$(XDG_DATA_HOME="$CASE_DIR/ambient-share" run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id"); rc=$?
    expect_code 0 "$rc" "a Kiro spawn with the pin $body should succeed: $out"
    assert_not_contains "$(cat "$CASE_DIR/launch.log")" "XDG_DATA_HOME=" \
      "a launch with the pin $body must not set XDG_DATA_HOME"
    run_kiro_account_pane
    assert_grep "XDG_DATA_HOME=$CASE_DIR/ambient-share" "$CASE_DIR/kiro-worker" \
      "a launch with the pin $body must keep the pane's XDG_DATA_HOME"
    if [ "$body" = absent ]; then
      assert_not_contains "$out" "account=" "an unpinned spawn must not report an account"
      assert_absent "$CASE_DIR/kiro-checks" "an unpinned spawn must not run a login check"
    else
      assert_contains "$out" "account=ordinary" "the spawn should report the ordinary account"
      [ "$(cat "$CASE_DIR/kiro-checks")" = "$CASE_DIR/ambient-share" ] \
        || fail "the ordinary check should ask about the XDG_DATA_HOME the launch keeps: $(cat "$CASE_DIR/kiro-checks")"
    fi
  done
  pass "fm-spawn: an absent or ordinary Kiro pin leaves XDG_DATA_HOME as it is"
}

test_kiro_account_pin_refuses_a_logged_out_root() {
  local id rec out rc
  id="kiro-acct-out-$$"
  new_kiro_account_case acct-out "$id"
  mkdir -p "$CASE_DIR/dev10"
  printf '%s\n' "$CASE_DIR/dev10" > "$HOME_DIR/config/kiro-account"
  out=$(XDG_DATA_HOME="$CASE_DIR/ambient-share" run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id"); rc=$?
  expect_code 1 "$rc" "a Kiro pin to a logged-out root must refuse even with an ambient login"
  assert_contains "$out" "config/kiro-account pins Kiro workers to $CASE_DIR/dev10, which is not logged in" \
    "the refusal should name the file and the root"
  assert_contains "$out" "XDG_DATA_HOME=$CASE_DIR/dev10 kiro-cli login" "the refusal should give the login command"
  assert_absent "$HOME_DIR/state/$id.meta" "a refused spawn must not publish a task record"
  [ ! -s "$CASE_DIR/launch.log" ] || fail "a refused spawn must not launch a worker"
  assert_no_grep "new-window" "$CASE_DIR/tmux-calls.log" "a refused spawn must not create an endpoint"
  printf 'relative/root\n' > "$HOME_DIR/config/kiro-account"
  out=$(run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id-bad"); rc=$?
  expect_code 1 "$rc" "a malformed Kiro pin must refuse"
  assert_contains "$out" "config/kiro-account must hold 'ordinary' or one absolute path" "the refusal should name the format"
  printf '%s\n' "$CASE_DIR/dev10" > "$HOME_DIR/config/kiro-account"
  out=$(run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id-raw" \
    --harness "XDG_DATA_HOME=$CASE_DIR/other kiro-cli chat --v3 -a raw"); rc=$?
  expect_code 1 "$rc" "a raw Kiro command overriding XDG_DATA_HOME must refuse under a pin"
  assert_contains "$out" "the raw launch command sets XDG_DATA_HOME" "the refusal should name the overriding variable"
  pass "fm-spawn: a logged-out, malformed, or overridden Kiro pin refuses before any endpoint or record"
}

# kiro_pool <root>...: this case's config/kiro-account-pool, in order.
kiro_pool() {
  printf '# workers spend these in order\n\n' > "$HOME_DIR/config/kiro-account-pool"
  printf '%s\n' "$@" >> "$HOME_DIR/config/kiro-account-pool"
}

kiro_pool_ledger() {
  printf '%s/state/kiro-accounts/exhausted-%s\n' "$HOME_DIR" "$(date -u +%Y-%m)"
}

# new_kiro_pool_case <name> <id>: a Kiro spawn case whose pool lists a
# logged-out dev9, then dev10 and dev11, beside a config/kiro-account pin and
# an ordinary login, each its own account.
new_kiro_pool_case() {
  new_kiro_account_case "$1" "$2"
  kiro_logged_in_root "$CASE_DIR/ambient-share" ordinary@example.invalid
  mkdir -p "$CASE_DIR/dev9"
  kiro_logged_in_root "$CASE_DIR/dev10" dev10@example.invalid
  kiro_logged_in_root "$CASE_DIR/dev11" dev11@example.invalid
  kiro_logged_in_root "$CASE_DIR/pinned" pinned@example.invalid
  printf '%s\n' "$CASE_DIR/pinned" > "$HOME_DIR/config/kiro-account"
  kiro_pool "$CASE_DIR/dev9" "$CASE_DIR/dev10" "$CASE_DIR/dev11"
}

test_kiro_account_pool_takes_the_first_open_account() {
  local id out rc ledger
  id="kiro-pool-$$"
  new_kiro_pool_case pool "$id"
  out=$(XDG_DATA_HOME="$CASE_DIR/ambient-share" run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id"); rc=$?
  expect_code 0 "$rc" "a pooled Kiro ship should launch: $out"
  assert_contains "$out" "account=$CASE_DIR/dev10" "the ship should take the first logged-in pool account, ahead of config/kiro-account"
  assert_contains "$out" "skips $CASE_DIR/dev9: not logged in" "a logged-out pool account should be named as skipped"
  assert_grep "account=$CASE_DIR/dev10" "$HOME_DIR/state/$id.meta" "the task record should carry the pool account"
  assert_contains "$(cat "$CASE_DIR/launch.log")" "XDG_DATA_HOME='$CASE_DIR/dev10' " "the launch should carry the pool account's root"
  run_kiro_account_pane
  assert_grep "XDG_DATA_HOME=$CASE_DIR/dev10" "$CASE_DIR/kiro-worker" "the worker should run on the pool account"

  id="kiro-pool-next-$$"
  new_kiro_pool_case pool-next "$id"
  ledger=$(kiro_pool_ledger)
  mkdir -p "${ledger%/*}"
  printf '%s\n' "$CASE_DIR/dev10" > "$ledger"
  out=$(XDG_DATA_HOME="$CASE_DIR/ambient-share" run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id"); rc=$?
  expect_code 0 "$rc" "a ship launched after the first account is exhausted should launch: $out"
  assert_contains "$out" "account=$CASE_DIR/dev11" "an exhausted account should send the next ship to the next account"
  pass "fm-spawn: config/kiro-account-pool launches each ship on the first open account, skipping exhausted and logged-out ones"
}

test_kiro_account_pool_starts_a_new_month_with_no_exhausted_account() {
  local id out rc ledger
  id="kiro-pool-month-$$"
  new_kiro_pool_case pool-month "$id"
  ledger="$HOME_DIR/state/kiro-accounts/exhausted-2000-01"
  mkdir -p "${ledger%/*}"
  printf '%s\n' "$CASE_DIR/dev10" "$CASE_DIR/dev11" > "$ledger"
  out=$(XDG_DATA_HOME="$CASE_DIR/ambient-share" run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id"); rc=$?
  expect_code 0 "$rc" "a ledger of an earlier month must not stop a launch: $out"
  assert_contains "$out" "account=$CASE_DIR/dev10" "an account exhausted in an earlier month is open again"
  pass "fm-spawn: config/kiro-account-pool ignores the exhausted ledger of an earlier month"
}

test_kiro_account_pool_refuses_when_spent_or_shared_with_the_ordinary_login() {
  local id out rc ledger
  id="kiro-pool-out-$$"
  new_kiro_account_case pool-out "$id"
  kiro_logged_in_root "$CASE_DIR/ambient-share" ordinary@example.invalid
  kiro_logged_in_root "$CASE_DIR/same" ordinary@example.invalid
  kiro_logged_in_root "$CASE_DIR/dev10" dev10@example.invalid
  kiro_pool "$CASE_DIR/same" "$CASE_DIR/dev10"
  ledger=$(kiro_pool_ledger)
  mkdir -p "${ledger%/*}"
  printf '%s\n' "$CASE_DIR/dev10" > "$ledger"
  out=$(XDG_DATA_HOME="$CASE_DIR/ambient-share" run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id"); rc=$?
  expect_code 1 "$rc" "a pool with no open account must refuse, even with an ordinary login"
  assert_contains "$out" "skips $CASE_DIR/same: it is logged in as ordinary@example.invalid, the ordinary login" \
    "a pool account that is the ordinary login must be skipped"
  assert_contains "$out" "config/kiro-account-pool has no Kiro account left" "the refusal should say the pool is spent"
  assert_absent "$HOME_DIR/state/$id.meta" "a refused spawn must not publish a task record"
  [ ! -s "$CASE_DIR/launch.log" ] || fail "a refused spawn must not launch a worker"
  assert_no_grep "new-window" "$CASE_DIR/tmux-calls.log" "a refused spawn must not create an endpoint"
  printf 'relative/root\n' > "$HOME_DIR/config/kiro-account-pool"
  out=$(run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id-bad"); rc=$?
  expect_code 1 "$rc" "a malformed pool must refuse"
  assert_contains "$out" "config/kiro-account-pool line 1 must be one absolute data root" "the refusal should name the line"
  pass "fm-spawn: a spent or malformed pool refuses, and a pool account shared with the ordinary login is never used"
}

test_kiro_account_pool_serves_only_ships_and_scouts() {
  local dir fakebin
  dir="$TMP_ROOT/primary-pool"; fakebin=$(fm_fakebin "$dir/fake")
  mkdir -p "$dir/home/state" "$dir/home/config"
  make_kiro_account_fake "$fakebin" "$dir"
  kiro_logged_in_root "$dir/dev10" dev10@example.invalid
  printf '%s\n' "$dir/dev10" > "$dir/home/config/kiro-account-pool"
  XDG_DATA_HOME="$dir/ambient" PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home" \
    "$ROOT/bin/fm-kiro-primary.sh" >/dev/null 2>&1 || fail "the primary launcher should start beside a pool"
  assert_grep "XDG_DATA_HOME=$dir/ambient" "$dir/kiro-worker" "the primary must keep its own login, never a pool account"
  pass "fm-kiro-primary: config/kiro-account-pool never moves the primary off its login"
}

test_kiro_secondmate_account_override() {
  local id rec out rc mate
  id="kiro-acct-sm-$$"
  new_kiro_account_case acct-sm "$id"
  kiro_logged_in_root "$CASE_DIR/primary"
  kiro_logged_in_root "$CASE_DIR/mate"
  printf '%s\n' "$CASE_DIR/primary" > "$HOME_DIR/config/kiro-account"
  mkdir -p "$HOME_DIR/config/secondmate-accounts/$id"
  printf '%s\n' "$CASE_DIR/mate" > "$HOME_DIR/config/secondmate-accounts/$id/kiro-account"
  kiro_logged_in_root "$CASE_DIR/pooled"
  kiro_pool "$CASE_DIR/pooled"
  mate="$CASE_DIR/mate-home"
  mkdir -p "$mate/bin" "$mate/data" "$mate/config"
  git init -q -b main "$mate"
  printf '# Firstmate\n' > "$mate/AGENTS.md"
  printf '%s\n' "$id" > "$mate/.fm-secondmate-home"
  printf 'charter for %s\n' "$id" > "$mate/data/charter.md"
  out=$(HOME="$HOME_DIR" FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" \
    FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    FM_SKIP_SECONDMATE_INHERIT=1 FM_SKIP_SECONDMATE_SYNC=1 FM_SPAWN_NO_GUARD=1 \
    FM_FAKE_PANE_PATH="$mate" TMUX="fake,1,0" \
    FM_FAKE_LAUNCH_LOG="$CASE_DIR/launch.log" FM_FAKE_POINTER_LOG="$CASE_DIR/pointer.log" \
    FM_FAKE_KIRO_STATE="$CASE_DIR/kiro.state" FM_FAKE_KIRO_TRUST_ENTER_LOG="$CASE_DIR/trust-enter.log" \
    FM_FAKE_KIRO_TRUST=suppressed FM_FAKE_KIRO_READY=yes \
    FM_FAKE_TMUX_VISIBLE_FAILS=no FM_FAKE_TMUX_CALL_LOG="$CASE_DIR/tmux-calls.log" \
    FM_FAKE_TMUX_KILLED="$CASE_DIR/tmux-killed" FM_KIRO_READY_POLLS=3 FM_KIRO_POLL_INTERVAL=0 \
    PATH="$FAKEBIN_DIR:$BASE_PATH" \
    "$SPAWN" "$id" "$mate" --harness kiro-cli --secondmate 2>&1); rc=$?
  expect_code 0 "$rc" "a Kiro secondmate with its own account should launch: $out"
  assert_contains "$out" "account=$CASE_DIR/mate" "the per-mate pin must override the home-wide pin, and the ship pool must not apply"
  assert_contains "$(cat "$CASE_DIR/launch.log")" "XDG_DATA_HOME='$CASE_DIR/mate' " \
    "the secondmate launch should carry its own root"
  assert_absent "$mate/config/kiro-account" "the pin must not be copied into the secondmate home"
  pass "fm-spawn: config/secondmate-accounts/<id>/kiro-account pins one local Kiro secondmate"
}

test_kiro_primary_launcher_uses_the_account_pin() {
  local dir fakebin log out rc
  dir="$TMP_ROOT/primary-account"; fakebin=$(fm_fakebin "$dir/fake")
  mkdir -p "$dir/home/state" "$dir/home/config"; log="$dir/launch.log"
  make_kiro_account_fake "$fakebin" "$dir"
  kiro_logged_in_root "$dir/dev10"
  printf '%s\n' "$dir/dev10" > "$dir/home/config/kiro-account"
  XDG_DATA_HOME="$dir/ambient" PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home" \
    "$ROOT/bin/fm-kiro-primary.sh" >/dev/null 2>&1 || fail "the primary launcher should start under a logged-in pin"
  assert_grep "XDG_DATA_HOME=$dir/dev10" "$dir/kiro-worker" "the primary should run under the pinned root"
  rm -rf "$dir/dev10/kiro-cli" "$dir/kiro-worker"
  out=$(XDG_DATA_HOME="$dir/ambient" PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home" \
    "$ROOT/bin/fm-kiro-primary.sh" 2>&1); rc=$?
  expect_code 1 "$rc" "the primary launcher must refuse a logged-out pin"
  assert_contains "$out" "config/kiro-account pins Kiro workers to $dir/dev10, which is not logged in" \
    "the primary refusal should name the file"
  assert_absent "$dir/kiro-worker" "a refused primary must not start Kiro"
  rm "$dir/home/config/kiro-account"
  XDG_DATA_HOME="$dir/ambient" PATH="$fakebin:$BASE_PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$dir/home" \
    "$ROOT/bin/fm-kiro-primary.sh" >/dev/null 2>&1 || fail "the primary launcher should start without a pin"
  assert_grep "XDG_DATA_HOME=$dir/ambient" "$dir/kiro-worker" "an unpinned primary must keep its XDG_DATA_HOME"
  pass "fm-kiro-primary: config/kiro-account pins the primary's Kiro login"
}

# --- teardown ---------------------------------------------------------------

test_kiro_teardown_removes_every_artifact() {
  local id rec kh
  id="kiro-teardown-z13-$$"
  rec=$(make_kiro_spawn_case teardown "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1
  kh="$HOME_DIR/state/$id.kiro-home"
  assert_present "$kh" "spawn must create the per-task KIRO_HOME before teardown"
  assert_absent "$WT_DIR/.kiro/agents/firstmate-kiro-$id.json" "a ship runs on Kiro's default agent and gets no generated agent"
  assert_present "$WT_DIR/.kiro/hooks/fm-firstmate-$id.json" "spawn must create its V3 project hook copy"
  assert_present "$WT_DIR/.kiro/agents/firstmate-oracle-$id.json" "spawn must create a ship's oracle agent copy"
  # A worker spawned before ships moved to the default agent still holds one.
  printf '{}\n' > "$WT_DIR/.kiro/agents/firstmate-kiro-$id.json"
  [ -f "$WT_DIR/.kiro/hooks/fm-firstmate-$id.json" ] && [ ! -L "$WT_DIR/.kiro/hooks/fm-firstmate-$id.json" ] || fail "teardown fixture must use a regular isolated-home hook copy"
  # The watcher's Kiro relaunch and turn-stop ledgers for this task.
  printf '1\tsess_a\trelaunched\n' > "$HOME_DIR/state/.kiro-auto-relaunch-$id"
  printf '1\tsess_a\tturn-a\tresumed\tx:1\t-\n' > "$HOME_DIR/state/.kiro-turn-limit-$id"
  HOME="$HOME_DIR" FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" \
    FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    FM_FAKE_TMUX_CALL_LOG="$CASE_DIR/tmux-calls.log" FM_FAKE_TMUX_KILLED="$CASE_DIR/tmux-killed" \
    PATH="$FAKEBIN_DIR:$BASE_PATH" \
    "$TEARDOWN" "$id" >/dev/null 2>&1 || fail "teardown of an idle kiro-cli task should succeed"
  assert_absent "$kh" "teardown must remove the per-task KIRO_HOME directory"
  assert_absent "$HOME_DIR/state/$id.kiro-turnend-token" "teardown must remove the state token"
  assert_absent "$HOME_DIR/state/.kiro-auto-relaunch-$id" "teardown must remove the auto-relaunch ledger"
  assert_absent "$HOME_DIR/state/.kiro-turn-limit-$id" "teardown must remove the turn-stop ledger"
  assert_absent "$WT_DIR/.kiro/agents/firstmate-kiro-$id.json" "teardown must remove an earlier spawn's V3 project agent"
  assert_absent "$WT_DIR/.kiro/hooks/fm-firstmate-$id.json" "teardown must remove the V3 project hook"
  assert_absent "$WT_DIR/.kiro/agents/firstmate-oracle-$id.json" "teardown must remove the oracle agent"
  assert_absent "$HOME_DIR/state/$id.meta" "teardown must remove the task record"
  pass "fm-spawn+fm-teardown: a full kiro-cli cycle removes every artifact"
}

test_kiro_teardown_keeps_what_the_sessions_spent() {
  local id rec kh rc out
  id="kiro-credits-z14-$$"
  rec=$(make_kiro_spawn_case credits "$id")
  read_kiro_spawn_record "$rec"
  run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto >/dev/null 2>&1
  kh="$HOME_DIR/state/$id.kiro-home"
  assert_present "$kh" "spawn must create the per-task KIRO_HOME before teardown"
  cp -R "$ROOT/tests/fixtures/kiro-3.10.0-credits/kiro-home/sessions" "$kh/sessions"
  cp -R "$ROOT/tests/fixtures/kiro-3.10.0-credits/kiro-home/logs" "$kh/logs"
  cp "$ROOT/tests/fixtures/kiro-3.10.0-credits/status" "$HOME_DIR/state/$id.status"
  mkdir -p "$HOME_DIR/data/$id/kiro-credits.json"
  kiro_teardown() {
    HOME="$HOME_DIR" FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" \
      FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
      FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
      FM_FAKE_TMUX_CALL_LOG="$CASE_DIR/tmux-calls.log" FM_FAKE_TMUX_KILLED="$CASE_DIR/tmux-killed" \
      PATH="$FAKEBIN_DIR:$BASE_PATH" \
      "$TEARDOWN" "$id" 2>&1
  }
  rc=0
  out=$(kiro_teardown) || rc=$?
  expect_code 1 "$rc" "teardown must refuse when the credit record cannot be written"
  assert_contains "$out" "rerun teardown" "the refusal must say how to retry"
  assert_present "$kh/sessions" "a refused teardown must keep the Kiro sessions"
  assert_present "$HOME_DIR/state/$id.meta" "a refused teardown must keep the task record"
  rmdir "$HOME_DIR/data/$id/kiro-credits.json"
  rc=0
  out=$(kiro_teardown) || rc=$?
  expect_code 0 "$rc" "a rerun after the cause is fixed must finish the teardown: $out"
  assert_absent "$kh" "teardown must remove the per-task KIRO_HOME after keeping its credits"
  assert_absent "$HOME_DIR/state/$id.meta" "teardown must remove the task record"
  assert_equals 3 "$(jq '.sessions | length' "$HOME_DIR/data/$id/kiro-credits.json")" \
    "teardown must keep every Kiro session of the task in its data folder"
  assert_equals '"claude-haiku-5.5"' \
    "$(jq '.sessions[] | select(.agent == "pstack-haiku") | .model' "$HOME_DIR/data/$id/kiro-credits.json")" \
    "the kept record must carry each sub-agent's own model"
  pass "fm-teardown: a kiro-cli task's Kiro credits are kept before its home goes, and an unwritable record refuses until a rerun"
}

# --- shared engine: config/kiro-engine-reflink ---------------------------------
# Kiro extracts about 430 MB of engine into every KIRO_DATA_DIR it is given and
# each task has its own. An opted-in home clones the ordinary login's engine into
# the task's data directory first (fm_kiro_seed_engine in bin/fm-kiro-lib.sh).

# make_engine_source <dir>: the files an extracted Kiro engine leaves, plus the
# login and state files that must never be cloned.
make_engine_source() {
  local dir=$1
  mkdir -p "$dir/kas/3.6.2-abc"
  printf 'bun-bytes\n' > "$dir/bun"; chmod +x "$dir/bun"
  printf 'node-bytes\n' > "$dir/node"; chmod +x "$dir/node"
  printf 'tui\n' > "$dir/tui.js"
  printf 'h-bun\n' > "$dir/bun.sha256"
  printf 'h-node\n' > "$dir/node.sha256"
  printf 'h-tui\n' > "$dir/tui.js.sha256"
  printf 'kas-bytes\n' > "$dir/kas/3.6.2-abc/kas"
  printf 'SECRET-LOGIN\n' > "$dir/data.sqlite3"
  printf '{}\n' > "$dir/feed.json"
  mkdir -p "$dir/run/chat-cli-3.6.2"
}

# make_clone_cp <dir> <log> <mode>: a cp that logs its argv and either clones by
# plain copy (mode ok) or fails on the third item (mode fail-node), standing in
# for a filesystem that can or cannot clone.
make_clone_cp() {
  local dir=$1 log=$2 mode=$3
  mkdir -p "$dir"
  cat > "$dir/cp" <<SH
#!/bin/bash
printf '%s\n' "\$*" >> '$log'
args=()
for a in "\$@"; do [ "\$a" = --reflink=always ] || args+=("\$a"); done
if [ '$mode' = fail-node ]; then
  case "\$*" in *node) exit 1 ;; esac
fi
if [ '$mode' = fail-runtime ]; then
  case "\$*" in */runtime/*) /bin/cp "\${args[@]}"; rm -f "\${args[\${#args[@]}-1]}/node"; exit 1 ;; esac
fi
exec /bin/cp "\${args[@]}"
SH
  chmod +x "$dir/cp"
}

test_kiro_engine_seed_clones_only_the_engine_and_each_payload_before_its_hash() {
  local w src home log out
  w="$TMP_ROOT/engine-seed"; src="$w/src"; home="$w/kiro-home"; log="$w/cp.log"
  mkdir -p "$home"
  make_engine_source "$src"
  : > "$log"
  make_clone_cp "$w/bin" "$log" ok
  PATH="$w/bin:$BASE_PATH" bash -c '. "$0/bin/fm-kiro-lib.sh"; fm_kiro_seed_engine "$1" "$2"' "$ROOT" "$home" "$src" \
    || fail "a complete source on a cloning filesystem must seed"
  for f in bun bun.sha256 node node.sha256 tui.js tui.js.sha256 kas/3.6.2-abc/kas; do
    cmp -s "$src/$f" "$home/data/$f" || fail "the engine file $f must be cloned byte for byte"
  done
  [ -x "$home/data/bun" ] || fail "a cloned engine binary must keep its execute bit"
  assert_absent "$home/data/data.sqlite3" "a login database must never be cloned into a task"
  assert_absent "$home/data/feed.json" "Kiro's own state files are not engine"
  assert_absent "$home/data/run" "the run directory is runtime state, not engine"
  out=$(cat "$log")
  assert_contains "$out" "--reflink=always" "every clone must demand copy-on-write, never a full copy"
  [ "$(grep -n 'bun$' "$log" | head -1 | cut -d: -f1)" -lt "$(grep -n 'bun.sha256$' "$log" | head -1 | cut -d: -f1)" ] \
    || fail "a payload must land before its .sha256 file"
  pass "fm_kiro_seed_engine: clones the engine files and nothing else, each payload before its hash"
}

test_kiro_engine_seed_is_all_or_nothing_and_needs_a_complete_source() {
  local w src home log
  w="$TMP_ROOT/engine-seed-refused"; src="$w/src"; home="$w/kiro-home"; log="$w/cp.log"
  mkdir -p "$home"
  make_engine_source "$src"
  : > "$log"
  make_clone_cp "$w/bin" "$log" fail-node
  if PATH="$w/bin:$BASE_PATH" bash -c '. "$0/bin/fm-kiro-lib.sh"; fm_kiro_seed_engine "$1" "$2"' "$ROOT" "$home" "$src"; then
    fail "a filesystem that cannot clone one engine file must refuse the whole seed"
  fi
  [ -z "$(find "$home/data" -mindepth 1 2>/dev/null | head -1)" ] \
    || fail "a refused seed must leave no half-cloned engine behind: $(find "$home/data" -mindepth 1)"
  rm -f "$src/tui.js"
  make_clone_cp "$w/bin" "$log" ok
  if PATH="$w/bin:$BASE_PATH" bash -c '. "$0/bin/fm-kiro-lib.sh"; fm_kiro_seed_engine "$1" "$2"' "$ROOT" "$home" "$src"; then
    fail "a source with no tui.js is not an extracted engine and must be refused"
  fi
  [ -z "$(find "$home/data" -mindepth 1 2>/dev/null | head -1)" ] || fail "an incomplete source must clone nothing"
  pass "fm_kiro_seed_engine: all or nothing, and only from a complete extracted engine"
}

test_kiro_engine_seed_never_overwrites_or_removes_an_engine_already_in_the_data_directory() {
  local w src home log
  w="$TMP_ROOT/engine-seed-existing"; src="$w/src"; home="$w/kiro-home"; log="$w/cp.log"
  mkdir -p "$home/data/kas/3.6.2-abc"
  make_engine_source "$src"
  : > "$log"
  # An engine Kiro extracted itself (a relaunch finds one): the payloads differ
  # from the source and the kas directory already exists.
  printf 'own-bun\n' > "$home/data/bun"
  printf 'own-kas\n' > "$home/data/kas/3.6.2-abc/kas"
  make_clone_cp "$w/bin" "$log" ok
  PATH="$w/bin:$BASE_PATH" bash -c '. "$0/bin/fm-kiro-lib.sh"; fm_kiro_seed_engine "$1" "$2"' "$ROOT" "$home" "$src" \
    || fail "seeding a data directory that already holds part of an engine must succeed"
  [ "$(cat "$home/data/bun")" = own-bun ] || fail "an existing engine file must not be cloned over"
  [ "$(cat "$home/data/kas/3.6.2-abc/kas")" = own-kas ] || fail "an existing kas payload must not be replaced"
  assert_absent "$home/data/kas/kas" "cloning onto an existing kas directory must not nest a second one inside it"
  assert_present "$home/data/node" "an engine file the data directory lacks must still be cloned"
  PATH="$w/bin:$BASE_PATH" bash -c '. "$0/bin/fm-kiro-lib.sh"; fm_kiro_seed_engine "$1" "$2"' "$ROOT" "$home" "$src" \
    || fail "seeding twice must succeed"
  assert_absent "$home/data/kas/kas" "a second seed must not nest kas either"
  # A clone that fails halfway removes what this call created and keeps what was there.
  make_clone_cp "$w/bin" "$log" fail-node
  rm -f "$home/data/node" "$home/data/node.sha256" "$home/data/tui.js" "$home/data/tui.js.sha256" "$home/data/bun.sha256"
  if PATH="$w/bin:$BASE_PATH" bash -c '. "$0/bin/fm-kiro-lib.sh"; fm_kiro_seed_engine "$1" "$2"' "$ROOT" "$home" "$src"; then
    fail "a clone failure must still refuse the seed"
  fi
  [ "$(cat "$home/data/bun")" = own-bun ] || fail "a failed seed must not delete an engine that was already there"
  [ "$(cat "$home/data/kas/3.6.2-abc/kas")" = own-kas ] || fail "a failed seed must not delete an existing kas payload"
  assert_absent "$home/data/bun.sha256" "a failed seed must remove the items it created"
  pass "fm_kiro_seed_engine: leaves an engine already in the data directory alone, on success and on failure"
}

# make_runtime_source <dir> <runtime> [<age>]: the layout kiro-cli 3.10.0 and
# later extract, runtime/<version>-<hash>/ finished by its .complete marker,
# beside the lock Kiro holds while extracting and the login it must never share.
# <age> (a touch -d date) backdates the marker.
make_runtime_source() {
  local dir=$1 name=$2 age=${3:-} rt
  rt="$dir/runtime/$name"
  mkdir -p "$rt/kas/node_modules/pkg"
  printf 'bun-%s\n' "$name" > "$rt/bun"; chmod +x "$rt/bun"
  printf 'node-%s\n' "$name" > "$rt/node"; chmod +x "$rt/node"
  printf 'tui-%s\n' "$name" > "$rt/tui.js"
  printf 'jsc-%s\n' "$name" > "$rt/tui.js.jsc"
  printf 'kas-%s\n' "$name" > "$rt/kas/node_modules/pkg/index.js"
  printf '%s\n' "$name" > "$rt/.complete"
  [ -z "$age" ] || touch -d "$age" "$rt/.complete"
  : > "$dir/runtime/$name.lock"
  printf 'SECRET-LOGIN\n' > "$dir/data.sqlite3"
}

# seed_engine <home> <source> [<kiro-bin>]: fm_kiro_seed_engine as fm-spawn calls it.
seed_engine() {
  PATH="$w/bin:$BASE_PATH" bash -c '. "$0/bin/fm-kiro-lib.sh"; fm_kiro_seed_engine "$1" "$2" "${3:-}"' "$ROOT" "$@"
}

test_kiro_engine_seed_clones_a_versioned_runtime_whole_and_nothing_beside_it() {
  local w src home log f rt=3.10.0-684e1e0685aebdae
  w="$TMP_ROOT/engine-seed-runtime"; src="$w/src"; home="$w/kiro-home"; log="$w/cp.log"
  mkdir -p "$home"
  make_runtime_source "$src" "$rt"
  # What 3.10.0 leaves of an older engine beside its runtime is not an engine.
  printf 'old-node\n' > "$src/node"; printf 'h\n' > "$src/node.sha256"
  mkdir -p "$src/runtime/3.11.0-unfinished"; printf 'half\n' > "$src/runtime/3.11.0-unfinished/bun"
  : > "$log"
  make_clone_cp "$w/bin" "$log" ok
  seed_engine "$home" "$src" || fail "a complete versioned runtime on a cloning filesystem must seed"
  for f in bun node tui.js tui.js.jsc kas/node_modules/pkg/index.js .complete; do
    cmp -s "$src/runtime/$rt/$f" "$home/data/runtime/$rt/$f" || fail "the runtime file $f must be cloned byte for byte"
  done
  [ -x "$home/data/runtime/$rt/bun" ] || fail "a cloned runtime binary must keep its execute bit"
  assert_absent "$home/data/runtime/$rt.lock" "the lock Kiro holds while extracting must never be cloned"
  assert_absent "$home/data/runtime/3.11.0-unfinished" "a runtime without its .complete marker is not an engine"
  assert_absent "$home/data/node" "the older layout's leftovers must not be cloned beside a versioned runtime"
  assert_absent "$home/data/data.sqlite3" "a login database must never be cloned into a task"
  [ "$(find "$home/data/runtime" -mindepth 1 -maxdepth 1 | wc -l)" -eq 1 ] \
    || fail "only the runtime itself may land, no staging copy: $(ls -A "$home/data/runtime")"
  assert_contains "$(cat "$log")" "--reflink=always" "the runtime clone must demand copy-on-write, never a full copy"
  pass "fm_kiro_seed_engine: clones a complete versioned runtime whole, without its lock or anything beside it"
}

test_kiro_engine_seed_of_a_versioned_runtime_is_all_or_nothing() {
  local w src home log
  w="$TMP_ROOT/engine-seed-runtime-refused"; src="$w/src"; home="$w/kiro-home"; log="$w/cp.log"
  mkdir -p "$home"
  make_runtime_source "$src" 3.10.0-abc
  : > "$log"
  make_clone_cp "$w/bin" "$log" fail-runtime
  if seed_engine "$home" "$src"; then
    fail "a filesystem that cannot clone the runtime must refuse the seed"
  fi
  assert_absent "$home/data" "a refused seed must leave no half-cloned runtime and no directory it made"
  # A data directory that already held another runtime keeps it, and only it.
  mkdir -p "$home/data/runtime/3.9.0-old"; printf 'own\n' > "$home/data/runtime/3.9.0-old/bun"
  if seed_engine "$home" "$src"; then
    fail "a clone failure must still refuse the seed"
  fi
  [ "$(ls -A "$home/data/runtime")" = 3.9.0-old ] \
    || fail "a refused seed must remove only what it created: $(ls -A "$home/data/runtime")"
  rm -f "$src/runtime/3.10.0-abc/.complete"
  make_clone_cp "$w/bin" "$log" ok
  rm -rf "$home/data"
  if seed_engine "$home" "$src"; then
    fail "a runtime Kiro has not marked complete, and no older engine, must be refused"
  fi
  assert_absent "$home/data" "an incomplete source must clone nothing"
  pass "fm_kiro_seed_engine: a versioned runtime is cloned all or nothing, and only once Kiro marked it complete"
}

test_kiro_engine_seed_leaves_a_runtime_already_in_the_data_directory_alone() {
  local w src home log rt=3.10.0-abc
  w="$TMP_ROOT/engine-seed-runtime-existing"; src="$w/src"; home="$w/kiro-home"; log="$w/cp.log"
  mkdir -p "$home/data/runtime/$rt"
  printf 'own-bun\n' > "$home/data/runtime/$rt/bun"
  make_runtime_source "$src" "$rt"
  : > "$log"
  make_clone_cp "$w/bin" "$log" ok
  seed_engine "$home" "$src" || fail "a data directory that already holds the runtime must count as seeded"
  [ "$(cat "$home/data/runtime/$rt/bun")" = own-bun ] || fail "an existing runtime must not be cloned over"
  assert_absent "$home/data/runtime/$rt/node" "an existing runtime must not be filled in or nested"
  [ ! -s "$log" ] || fail "an existing runtime must not be cloned at all: $(cat "$log")"
  pass "fm_kiro_seed_engine: leaves a runtime already in the data directory alone"
}

test_kiro_engine_seed_picks_the_runtime_of_the_running_kiro_version() {
  local w src home log
  w="$TMP_ROOT/engine-seed-runtime-version"; src="$w/src"; home="$w/kiro-home"; log="$w/cp.log"
  mkdir -p "$home"
  make_runtime_source "$src" 3.10.0-aaa '2026-12-01 10:00'
  make_runtime_source "$src" 3.11.0-bbb '2026-12-08 10:00'
  : > "$log"
  make_clone_cp "$w/bin" "$log" ok
  printf '#!/bin/sh\necho "kiro-cli 3.10.0"\n' > "$w/bin/kiro-310"; chmod +x "$w/bin/kiro-310"
  seed_engine "$home" "$src" "$w/bin/kiro-310" || fail "a source with two complete runtimes must seed"
  assert_present "$home/data/runtime/3.10.0-aaa/.complete" "the runtime of the version the task runs must be chosen"
  assert_absent "$home/data/runtime/3.11.0-bbb" "only one runtime is cloned"
  rm -rf "$home/data"
  seed_engine "$home" "$src" "$w/bin/no-such-kiro" || fail "an unknown version must still seed"
  assert_present "$home/data/runtime/3.11.0-bbb/.complete" "with no version to match, the newest complete runtime is chosen"
  assert_absent "$home/data/runtime/3.10.0-aaa" "only one runtime is cloned"
  pass "fm_kiro_seed_engine: picks the runtime of the running Kiro version, else the newest complete one"
}

test_kiro_spawn_seeds_the_engine_only_when_the_home_opts_in() {
  local id rec out kh
  # Every case pins the ordinary data root inside its own home, so the seed
  # never reads the engine of whoever runs the suite.
  id="kiro-engine-z14-$$"
  rec=$(make_kiro_spawn_case engine-optin "$id")
  read_kiro_spawn_record "$rec"
  make_engine_source "$HOME_DIR/.local/share/kiro-cli"
  make_clone_cp "$FAKEBIN_DIR" "$CASE_DIR/cp.log" ok
  kh="$HOME_DIR/state/$id.kiro-home"
  out=$(XDG_DATA_HOME="$HOME_DIR/.local/share" run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto)
  assert_absent "$kh/data/bun" "a home that did not opt in must not clone anything"
  if grep -q '/kiro-cli/' "$CASE_DIR/cp.log" 2>/dev/null; then fail "a home that did not opt in must not run the engine clone"; fi

  id="kiro-engine-z15-$$"
  rec=$(make_kiro_spawn_case engine-optin2 "$id")
  read_kiro_spawn_record "$rec"
  make_engine_source "$HOME_DIR/.local/share/kiro-cli"
  make_clone_cp "$FAKEBIN_DIR" "$CASE_DIR/cp.log" ok
  : > "$HOME_DIR/config/kiro-engine-reflink"
  kh="$HOME_DIR/state/$id.kiro-home"
  out=$(XDG_DATA_HOME="$HOME_DIR/.local/share" run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto)
  assert_present "$kh/data/bun" "an opted-in home must clone the shared engine into the task's data directory"
  assert_present "$kh/data/tui.js.sha256" "the hash files must come with the engine"
  assert_absent "$kh/data/data.sqlite3" "the shared login database must never reach a task"
  assert_not_contains "$out" "could not be seeded" "a successful clone must not warn"

  id="kiro-engine-z17-$$"
  rec=$(make_kiro_spawn_case engine-optin-runtime "$id")
  read_kiro_spawn_record "$rec"
  make_runtime_source "$HOME_DIR/.local/share/kiro-cli" 3.10.0-abc
  make_clone_cp "$FAKEBIN_DIR" "$CASE_DIR/cp.log" ok
  : > "$HOME_DIR/config/kiro-engine-reflink"
  kh="$HOME_DIR/state/$id.kiro-home"
  out=$(XDG_DATA_HOME="$HOME_DIR/.local/share" run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto)
  assert_present "$kh/data/runtime/3.10.0-abc/.complete" "an opted-in home must clone a kiro-cli 3.10.0 runtime into the task"
  assert_not_contains "$out" "could not be seeded" "a successful runtime clone must not warn"

  id="kiro-engine-z16-$$"
  rec=$(make_kiro_spawn_case engine-optin3 "$id")
  read_kiro_spawn_record "$rec"
  : > "$HOME_DIR/config/kiro-engine-reflink"
  kh="$HOME_DIR/state/$id.kiro-home"
  out=$(XDG_DATA_HOME="$HOME_DIR/.local/share" run_kiro_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" --model auto)
  assert_contains "$out" "config/kiro-engine-reflink is set but $id's Kiro data directory could not be seeded" \
    "an opted-in home with no engine to share must say so once and carry on"
  assert_present "$kh" "a failed seed must never stop the launch"
  pass "fm-spawn: a Kiro task is seeded with the shared engine only when the home opts in, and a failed seed never blocks the launch"
}

test_kiro_teardown_does_not_treat_the_pointer_as_unlanded_work() {
  # The .fm-kiro-turnend pointer is an untracked firstmate file; teardown must
  # exclude it from the dirty check so it is not mistaken for unlanded work.
  local out
  out=$(bash -c '
    dirty_raw="?? .fm-kiro-turnend"
    printf "%s\n" "$dirty_raw" | grep -vE "^\?\? (\.claude/|\.fm-(grok|kimi|kiro)-turnend\$)" | head -1')
  [ -z "$out" ] || fail ".fm-kiro-turnend must be excluded from the dirty check, but survived: '$out'"
  # A genuinely dirty file still survives the same exclusion.
  out=$(bash -c '
    dirty_raw="?? src/real-change.ts"
    printf "%s\n" "$dirty_raw" | grep -vE "^\?\? (\.claude/|\.fm-(grok|kimi|kiro)-turnend\$)" | head -1')
  assert_contains "$out" "src/real-change.ts" "a genuine untracked change must still be seen as unlanded work"
  pass "fm-teardown: the .fm-kiro-turnend pointer is excluded from the unlanded-work dirty check"
}

test_kiro_ancestry_detects_the_native_and_inner_command_names
test_kiro_ancestry_rejects_unrelated_mentions
test_kiro_env_family_does_not_claim_identity_and_ancestry_outranks_claudecode
test_kiro_is_in_the_session_lock_vocabulary
test_kiro_detection_and_lock_agree_at_shallow_and_deep_vantages
test_kiro_control_mechanics_are_the_verified_ones
test_kiro_control_wiring_and_token_paths
test_kiro_idle_placeholder_is_exact_and_harness_scoped
test_kiro_busy_tail_needs_a_pinned_anchor
test_kiro_busy_signatures_are_harness_scoped
test_kiro_classify_busy_on_anchor_unknown_when_scrolled_out
test_kiro_classify_dead_agent_outranks_a_busy_record
test_kiro_semantic_busy_source_is_registered
test_kiro_hooks_drive_semantic_busy_idle_and_progress
test_kiro_pretool_denies_a_backgrounded_worker_command
test_kiro_pretool_worker_guard_refuses_credentials_and_broad_kills
test_kiro_worker_tool_check_stops_a_session_without_its_tools
test_kiro_subagent_session_runs_its_tools_and_leaves_the_worker_lifecycle_alone
test_kiro_pretool_delivers_a_steer_mid_turn_exactly_once
test_kiro_launch_is_the_interactive_tui_with_brief_model_effort_and_scope
test_kiro_trust_dialog_refuses_without_answering
test_kiro_workspace_trust_is_preregistered_and_gate_handles_the_dialog
test_kiro_workspace_hash_matches_the_measured_store
test_kiro_user_skills_are_linked_into_the_task_home
test_kiro_user_agents_are_linked_into_the_task_home
test_kiro_primary_home_links_user_skills_and_drops_a_stale_link
test_kiro_primary_home_links_user_agents_and_drops_stale_links
test_kiro_trust_decoy_does_not_block_the_launch
test_kiro_predicates_require_the_complete_signals
test_kiro_launch_gate_refuses_a_dead_pane
test_kiro_unreadable_viewport_fails_loudly
test_kiro_turn_end_wiring_lands_in_a_per_task_kiro_home
test_kiro_guarded_hook_touches_turn_ended_only_on_a_matching_pointer
test_kiro_primary_rearm_stands_down_outside_primary_scope
test_every_firstmate_kiro_hook_command_works_from_any_folder_without_launch_env
test_kiro_resumed_worker_hooks_bind_only_through_the_recorded_session
test_kiro_resumed_primary_retakes_a_dead_lock_and_stop_returns_promptly
test_kiro_effort_xhigh_and_max_ride_the_launch
test_kiro_v2_is_only_an_explicit_compatibility_fallback
test_kiro_raw_launch_command_gets_the_default_engine
test_kiro_v3_project_files_are_regular_copies_and_refuse_different_existing
test_kiro_v3_sessions_get_no_generated_agent_and_check_their_tools
test_kiro_v3_workers_consult_a_read_only_opus_oracle_and_nobody_else_does
test_kiro_project_skills_resolve_to_the_firstmate_skill_tree
test_kiro_primary_launcher_defaults_v3_and_persists_its_home
test_kiro_secondmate_uses_v3_project_scope_and_isolated_home
test_kiro_missing_binary_refuses_before_pane_creation
test_kiro_secondmate_is_supported
test_kiro_refuses_outside_an_isolated_worktree
test_kiro_account_pin_selects_the_data_root
test_kiro_account_pin_absent_or_ordinary_keeps_xdg_data_home
test_kiro_account_pin_refuses_a_logged_out_root
test_kiro_account_pool_takes_the_first_open_account
test_kiro_account_pool_starts_a_new_month_with_no_exhausted_account
test_kiro_account_pool_refuses_when_spent_or_shared_with_the_ordinary_login
test_kiro_account_pool_serves_only_ships_and_scouts
test_kiro_secondmate_account_override
test_kiro_primary_launcher_uses_the_account_pin
test_kiro_engine_seed_clones_only_the_engine_and_each_payload_before_its_hash
test_kiro_engine_seed_is_all_or_nothing_and_needs_a_complete_source
test_kiro_engine_seed_never_overwrites_or_removes_an_engine_already_in_the_data_directory
test_kiro_engine_seed_clones_a_versioned_runtime_whole_and_nothing_beside_it
test_kiro_engine_seed_of_a_versioned_runtime_is_all_or_nothing
test_kiro_engine_seed_leaves_a_runtime_already_in_the_data_directory_alone
test_kiro_engine_seed_picks_the_runtime_of_the_running_kiro_version
test_kiro_spawn_seeds_the_engine_only_when_the_home_opts_in
test_kiro_teardown_removes_every_artifact
test_kiro_teardown_keeps_what_the_sessions_spent
test_kiro_teardown_does_not_treat_the_pointer_as_unlanded_work
