#!/usr/bin/env bash
# tests/fm-backend-hc.test.sh - fake-hc-CLI unit tests for the herdr-core
# session-provider adapter (bin/backends/hc.sh) and its dispatcher arms in
# bin/fm-backend.sh. tests/fm-backend-hc-smoke.test.sh drives a real isolated
# hc core; this suite pins selection, identity, keys, liveness, and close
# behavior with a stub so it runs everywhere.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-backend-hc-tests)

# The stub answers `get` from <dir>/<address>.json (exit from <address>.exit,
# 3 = not_found when no file exists), `ls` from <dir>/ls.json, `run` with
# <dir>/run.json, removes <address>.json on `rm` unless <dir>/rm-sticks
# exists, and writes the labels of `label` into <address>.json unless
# <dir>/label-fails exists. Every call is logged with its HC_SESSION and
# HC_SOCKET.
make_hc_fakebin() {  # <dir> -> echoes fakebin dir
  local fb="$1/fakebin"
  mkdir -p "$fb"
  cat > "$fb/hc" <<'SH'
#!/usr/bin/env bash
set -u
D="${FAKE_HC_DIR:?}"
{
  printf 'HC_SESSION=%s HC_SOCKET=%s' "${HC_SESSION:-}" "${HC_SOCKET:-}"
  printf '%s|%s|%s\n' "${HC_TERMINAL_ID-unset}" "${HC_TERMINAL_SOCKET-unset}" "${HC_SCOPE-unset}" >> "$D/ambient"
  for a in "$@"; do printf '\x1f%s' "$a"; done
  printf '\n'
} >> "$D/log"
cmd=${1:-}
last=""
for a in "$@"; do last=$a; done
case "$cmd" in
  --version) printf 'hc %s\n' "${FAKE_HC_VERSION:-0.1.14}" ;;
  server) printf '{"live":0}\n' ;;
  connect)
    IFS= read -r _req || true
    printf '{"jsonrpc":"2.0","id":1,"result":{"generation":%s}}\n' "${FAKE_HC_GENERATION:-1}"
    ;;
  ls) cat "$D/ls.json" 2>/dev/null || printf '{"terminals":[]}\n' ;;
  run) cat "$D/run.json" ;;
  get)
    [ -f "$D/$last.exit" ] && exit "$(cat "$D/$last.exit")"
    [ -f "$D/$last.json" ] || { printf '{"error":{"kind":"not_found"}}\n' >&2; exit 3; }
    cat "$D/$last.json"
    ;;
  rm) [ -e "$D/rm-sticks" ] || rm -f "$D/$last.json"; printf '{}\n' ;;
  label)
    [ ! -e "$D/label-fails" ] || exit 1
    shift; [ "${1:-}" != --json ] || shift
    addr=$1; shift
    for kv in "$@"; do
      jq --arg k "${kv%%=*}" --arg v "${kv#*=}" '.labels[$k] = $v' "$D/$addr.json" > "$D/$addr.tmp" \
        && mv "$D/$addr.tmp" "$D/$addr.json"
    done
    printf '{}\n'
    ;;
  read) if [ -f "$D/$last.screen" ]; then cat "$D/$last.screen"; else printf 'screen of %s\n' "$last"; fi ;;
  send)
    if [ -f "$D/send.exit" ]; then
      printf '{"error":{"kind":"%s"}}\n' "$(cat "$D/send.kind" 2>/dev/null || echo blocked)" >&2
      exit "$(cat "$D/send.exit")"
    fi
    cat "$D/send.json" 2>/dev/null || printf '{"started":true,"wait":{"status":"working"}}\n'
    ;;
  *) printf '{}\n' ;;
esac
SH
  chmod +x "$fb/hc"
  # The Herdr.app stub logs every call to <dir>/app.log. `ls` fails when
  # <dir>/app-down exists, answers no spaces for the first <dir>/app-late
  # calls, and otherwise answers <dir>/app-ls.json.
  cat > "$fb/herdr-app" <<'SH'
#!/usr/bin/env bash
set -u
D="${FAKE_HC_DIR:?}"
{ for a in "$@"; do printf '%s\x1f' "$a"; done; printf '\n'; } >> "$D/app.log"
case "${1:-}" in
  ls)
    [ ! -e "$D/app-down" ] || exit 1
    late=$(cat "$D/app-late" 2>/dev/null || echo 0)
    if [ "$late" -gt 0 ]; then echo $((late - 1)) > "$D/app-late"; printf '{"spaces":[]}\n'; exit 0; fi
    cat "$D/app-ls.json" 2>/dev/null || printf '{"spaces":[]}\n'
    ;;
  *) printf '{}\n' ;;
esac
SH
  chmod +x "$fb/herdr-app"
  printf '%s\n' "$fb"
}

# Each case runs in its own shell with a fresh stub directory and home.
setup_case() {  # <name> -> sets D, FB, HOMEDIR
  D="$TMP_ROOT/$1"
  mkdir -p "$D"
  FB=$(make_hc_fakebin "$D")
  HOMEDIR="$D/home"
  mkdir -p "$HOMEDIR"
}

# hc_shell <script>: run <script> in bash with the adapter sourced against the
# stub. FM_HC_BIN pins the stub so an inherited FM_HC_BIN or an installed
# herdr-core never wins; CASE_HC_BIN overrides it for binary-resolution cases,
# and CASE_PATH_PREFIX puts stub tools such as a platform `uname` first on PATH.
# HOMETAG is exported so the script can build matching labels.
hc_shell() {  # <script>
  FAKE_HC_DIR=$D PATH="${CASE_PATH_PREFIX:+$CASE_PATH_PREFIX:}$FB:$PATH" FM_HC_BIN=${CASE_HC_BIN:-$FB/hc} \
    FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$HOMEDIR \
    HC_SESSION=fmtest FM_HC_KEEP_TASKS=${CASE_HC_KEEP_TASKS:-0} bash -c '
      . "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"
      fm_backend_source hc || { echo "source failed" >&2; exit 90; }
      HOMETAG=$(fm_backend_hometag)
      '"$1"
}

# terminal_json <address> <state> <task-label> <home> <fg-name> <fg-argv0>
write_terminal() {
  jq -n --arg a "$2" --arg s "$3" --arg t "$4" --arg h "$5" --arg n "$6" --arg v "$7" '
    {address: $a, state: $s, labels: {"firstmate.task": $t, "firstmate.home": $h},
     cwd: "/start", foreground: (if $n == "" then null else {name: $n, argv: [$v], cwd: "/live", pid: 1} end)}' \
    > "$1/$2.json"
}

hometag_of() {
  FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$HOMEDIR bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"; fm_backend_source hc; fm_backend_hometag'
}

# expect_refused <cmd...>: the command must exit nonzero.
expect_refused() {
  local rc=0
  "$@" >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "expected a refusal from: ${*: -1}"
}

FM_TEST_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

test_hc_is_spawn_capable_and_its_marker_alone_never_selects_it() {
  local out
  # HC_TERMINAL_ID alone is never a selection: it reaches every process an hc
  # terminal starts. This env lacks the app-terminal claim defined in
  # docs/hc-backend.md "Runtime auto-detection"; an open window is irrelevant.
  out=$(bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"
    fm_backend_validate_spawn hc && echo spawn-ok
    unset TMUX HERDR_ENV CMUX_WORKSPACE_ID TERM_PROGRAM REX_BLOCK __CFBundleIdentifier HC_TERMINAL_SOCKET
    HC_TERMINAL_ID=t7 HC_SESSION=x HERDR_APP_HOME="'"$TMP_ROOT"'/no-app-home" fm_backend_detect >/dev/null && echo detected || echo not-detected
    fm_backend_required_tools hc' 2>&1)
  assert_contains "$out" spawn-ok "hc must be spawn-capable"
  assert_contains "$out" not-detected "bare HC_TERMINAL_* markers without the launcher proof or an app signal must not select hc"
  assert_contains "$out" "hc jq treehouse" "hc needs hc, jq and treehouse"
  pass "hc: spawn-capable, with its tool set, and never selected by its marker alone"
}

test_create_task_is_independent_labeled_and_refuses_duplicates() {
  local out tag
  setup_case create
  printf '{"address":"t9"}\n' > "$D/run.json"
  out=$(hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj')
  assert_equals "$out" t9 "create_task prints the new address"
  tag=$(hometag_of)
  out=$(grep $'\x1frun\x1f' "$D/log")
  for want in HC_SESSION=fmtest --keep --no-parent --outlive-parent --no-notify $'--cwd\x1f/proj' \
    "firstmate.task=fm-a1" "firstmate.home=$tag" "firstmate.home-path=$(cd "$HOMEDIR" && pwd -P)" "herdr.space=fm-p-proj" "herdr.tab=$tag-fm-a1"; do
    assert_contains "$out" "$want" "hc run must carry $want"
  done
  [ ! -e "$D/app.log" ] || fail "a task on a session Herdr.app does not show must not call the app"
  printf '{"terminals":[{"address":"t9"}]}\n' > "$D/ls.json"
  : > "$D/log"
  expect_refused hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj'
  assert_not_contains "$(cat "$D/log")" $'\x1frun\x1f' "a live duplicate must not start a second terminal"
  pass "hc: create_task starts an independent labeled terminal and refuses a duplicate"
}

# app_ls_with <space> <tab>...: the app shows <space> holding these tabs.
app_ls_with() {
  local space=$1
  shift
  jq -n --arg s "$space" '{spaces: [{id: $s, name: "folder", tabs: ($ARGS.positional | map({id: ., name: "1"}))}]}' \
    --args "$@" > "$D/app-ls.json"
}

# primary_endpoint <target>: this home's published primary terminal.
primary_endpoint() {
  mkdir -p "$HOMEDIR/state"
  printf 'schema=fm-primary-endpoint.v1\nharness=kiro-cli\nbackend=hc\ntarget=%s\n' "$1" > "$HOMEDIR/state/.primary-endpoint"
}

app_calls() { cut -d $'\x1f' -f1-3 "$D/app.log" 2>/dev/null | grep -v '^ls' || true; }

# A crewmate or scout opens the space of its project, whichever space the
# primary sits in, and the app names the tab after the task and the space after
# the project.
test_worker_opens_as_a_named_tab_in_its_projects_space() {
  local tag out
  setup_case project-space
  tag=$(hometag_of)
  primary_endpoint default:t1
  jq -n '{address: "t1", state: "live", labels: {"herdr.space": "sp9ba4", "herdr.tab": "tbprimary"}}' > "$D/t1.json"
  printf '{"address":"t9"}\n' > "$D/run.json"
  app_ls_with fm-p-proj "$tag-fm-a1"
  echo 2 > "$D/app-late"
  out=$(hc_shell 'fm_backend_hc_create_task default fm-a1 /projects/proj' 2>&1)
  assert_equals "$out" t9 "create_task prints only the new address"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log")" "herdr.space=fm-p-proj" "the task must open its project's space"
  assert_not_contains "$(grep $'\x1frun\x1f' "$D/log")" "sp9ba4" "the primary's space must not take a worker"
  assert_equals "$(app_calls)" \
    "do"$'\x1f'"tab.rename"$'\x1f''{"id":"'"$tag"'-fm-a1","name":"a1"}'$'\n'"do"$'\x1f'"space.rename"$'\x1f''{"id":"fm-p-proj","name":"proj"}' \
    "once the app shows the tab, only the new tab and its space are renamed, after the task and the project"
  assert_not_contains "$(cat "$D/app.log")" tbprimary "the primary's own tab must never be touched"
  pass "hc: a worker opens as a tab named after it in its project's space, named after the project"
}

test_workers_of_one_project_share_a_space_from_every_home_and_whatever_the_primary_answers() {
  local mate mate_tag
  setup_case project-shared
  mate="$D/mate"
  mkdir -p "$mate/state"
  mate_tag=$(HOMEDIR=$mate hometag_of)
  printf '{"address":"t9"}\n' > "$D/run.json"
  hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /projects/proj' >/dev/null 2>&1 || fail "create_task must succeed"
  jq -n '{address: "t1", state: "live", labels: {"herdr.space": "sp9ba4"}}' > "$D/t1.json"
  primary_endpoint fmtest:t1
  hc_shell 'fm_backend_hc_create_task fmtest fm-a2 /projects/proj' >/dev/null 2>&1 || fail "create_task must succeed"
  HOMEDIR=$mate hc_shell 'fm_backend_hc_create_task fmtest fm-c1 /elsewhere/proj' >/dev/null 2>&1 || fail "create_task must succeed"
  assert_equals "$(grep $'\x1frun\x1f' "$D/log" | grep -c 'herdr.space=fm-p-proj')" 3 \
    "the same project's workers share its space from any home, with or without a primary space"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log" | tail -1)" "firstmate.home=$mate_tag" "each worker keeps its own home's identity labels"
  pass "hc: workers of one project share its space from every home"
}

test_project_space_id_is_a_valid_label_value() {
  setup_case project-name
  printf '{"address":"t9"}\n' > "$D/run.json"
  hc_shell 'fm_backend_hc_create_task fmtest fm-a1 "/projects/my proj"' >/dev/null 2>&1 || fail "create_task must succeed"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log")" "herdr.space=fm-p-my-proj" "a project folder with a space still gets a plain space id"
  pass "hc: a project space id is made of plain label characters"
}

test_a_reopened_project_space_is_named_again_on_every_spawn() {
  local tag
  setup_case project-space-again
  tag=$(hometag_of)
  printf '{"address":"t9"}\n' > "$D/run.json"
  app_ls_with fm-p-proj "$tag-fm-a1"
  hc_shell 'fm_backend_hc_create_task default fm-a1 /projects/proj' >/dev/null 2>&1 || fail "create_task must succeed"
  # The last task ended and its space closed; the next one names it again.
  : > "$D/app.log"
  app_ls_with fm-p-proj "$tag-fm-a2"
  hc_shell 'fm_backend_hc_create_task default fm-a2 /projects/proj' >/dev/null 2>&1 || fail "create_task must succeed"
  assert_contains "$(app_calls)" "space.rename"$'\x1f''{"id":"fm-p-proj","name":"proj"}' "a reopened project space gets the project's name back"
  assert_contains "$(app_calls)" '{"id":"'"$tag"'-fm-a2","name":"a2"}' "the new task's tab is named after it"
  pass "hc: a project space is named after the project on every spawn"
}

# A secondmate is a supervisor: it opens a tab in the primary's own space, the
# bridge, under this home's identity labels. Its crew, started from its own
# home, open their project spaces like any other worker.
test_secondmate_opens_in_the_primarys_space_and_its_crew_in_their_projects() {
  local tag mate mate_tag run
  setup_case secondmate-space
  tag=$(hometag_of)
  mate="$D/mate"
  mkdir -p "$mate/state"
  printf 'sm1\n' > "$mate/.fm-secondmate-home"
  mate_tag=$(HOMEDIR=$mate hometag_of)
  primary_endpoint default:t1
  jq -n '{address: "t1", state: "live", labels: {"herdr.space": "sp9ba4", "herdr.tab": "tbprimary"}}' > "$D/t1.json"
  printf '{"address":"t2"}\n' > "$D/run.json"
  app_ls_with sp9ba4 "$tag-fm-sm1"
  hc_shell 'fm_backend_hc_create_task default fm-sm1 "'"$mate"'" secondmate' >/dev/null 2>&1 \
    || fail "secondmate create_task must succeed"
  run=$(grep $'\x1frun\x1f' "$D/log")
  for want in $'--cwd\x1f'"$mate" "firstmate.task=fm-sm1" "firstmate.home=$tag" "firstmate.home-path=$(cd "$HOMEDIR" && pwd -P)" \
    "herdr.space=sp9ba4" "herdr.tab=$tag-fm-sm1"; do
    assert_contains "$run" "$want" "a secondmate's hc run must carry $want"
  done
  assert_equals "$(app_calls)" \
    "do"$'\x1f'"tab.rename"$'\x1f''{"id":"'"$tag"'-fm-sm1","name":"sm1"}'$'\n'"do"$'\x1f'"space.rename"$'\x1f''{"id":"sp9ba4","name":"home"}' \
    "the secondmate's tab is named after it and the bridge after the launching home"
  assert_not_contains "$(cat "$D/app.log")" tbprimary "the primary's own tab must never be touched"
  : > "$D/log"
  printf '{"address":"t3"}\n' > "$D/run.json"
  FM_HC_SPACE=elsewhere hc_shell 'fm_backend_hc_create_task fmtest fm-sm2 "'"$mate"'" secondmate' >/dev/null 2>&1 \
    || fail "secondmate create_task must succeed"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log")" "herdr.space=elsewhere" "FM_HC_SPACE pins a secondmate too"
  : > "$D/log"
  rm -f "$HOMEDIR/state/.primary-endpoint"
  hc_shell 'fm_backend_hc_create_task fmtest fm-sm3 "'"$mate"'" secondmate' >/dev/null 2>&1 \
    || fail "secondmate create_task must succeed"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log")" "herdr.space=fm-$tag" "with no primary space the bridge is the home's own space"
  : > "$D/log"
  printf '{"address":"t4"}\n' > "$D/run.json"
  HOMEDIR=$mate hc_shell 'fm_backend_hc_create_task fmtest fm-c1 /projects/proj' >/dev/null 2>&1 || fail "crew create_task must succeed"
  run=$(grep $'\x1frun\x1f' "$D/log")
  assert_contains "$run" "herdr.space=fm-p-proj" "the secondmate's crew open their project's space"
  assert_contains "$run" "firstmate.home=$mate_tag" "the secondmate's crew carry the secondmate's own labels"
  pass "hc: a secondmate opens a tab in the primary's space, and its crew open their project spaces"
}

# A relaunch adopts the terminal whose agent ended; the terminal keeps the
# labels it was born with, so the rule is applied to it again.
test_place_moves_an_adopted_terminal_to_the_rule_and_then_leaves_it() {
  local tag out
  setup_case place
  tag=$(hometag_of)
  write_terminal "$D" t4 live fm-a1 "$tag" zsh /bin/zsh
  jq '.labels["herdr.space"] = "fm-old" | .labels["herdr.tab"] = "old-tab"' "$D/t4.json" > "$D/t4.tmp" && mv "$D/t4.tmp" "$D/t4.json"
  hc_shell 'fm_backend_hc_place fmtest:t4 fm-a1 /projects/proj' || fail "place must succeed"
  out=$(jq -c '.labels' "$D/t4.json")
  assert_equals "$out" \
    '{"firstmate.task":"fm-a1","firstmate.home":"'"$tag"'","herdr.space":"fm-p-proj","herdr.tab":"'"$tag"'-fm-a1"}' \
    "the adopted terminal ends with the rule's space and tab and its identity labels untouched"
  : > "$D/log"
  hc_shell 'fm_backend_hc_place fmtest:t4 fm-a1 /projects/proj' || fail "a second place must succeed"
  assert_not_contains "$(cat "$D/log")" $'\x1flabel\x1f' "a terminal already in place is not relabeled"
  assert_equals "$out" "$(jq -c '.labels' "$D/t4.json")" "placing twice ends where placing once did"
  [ ! -e "$D/app.log" ] || fail "a session Herdr.app does not show must not call the app"
  pass "hc: place applies the rule to an adopted terminal once and then leaves it alone"
}

# Herdr.app keeps a shown tab where it is when its labels change, so a
# relabeled tab is only renamed; a tab already in place gets the full naming.
test_place_names_a_relabeled_tab_and_says_the_app_moves_it_at_its_next_start() {
  local tag out
  setup_case place-names
  tag=$(hometag_of)
  write_terminal "$D" t4 live fm-a1 "$tag" zsh /bin/zsh
  jq '.labels["herdr.space"] = "fm-old"' "$D/t4.json" > "$D/t4.tmp" && mv "$D/t4.tmp" "$D/t4.json"
  out=$(hc_shell 'fm_backend_hc_place default:t4 fm-a1 /projects/proj' 2>&1) || fail "place must succeed"
  assert_equals "$(app_calls)" "do"$'\x1f'"tab.rename"$'\x1f''{"id":"'"$tag"'-fm-a1","name":"a1"}' \
    "a relabeled tab is renamed at once and no space is renamed or waited for"
  assert_contains "$out" "moves the tab there when it next starts" "the lag until the app next starts is reported"
  assert_equals "$(jq -r '.labels["herdr.space"]' "$D/t4.json")" fm-p-proj "the labels name the project's space"
  pass "hc: place renames a relabeled tab and says the app moves it at its next start"
}

test_place_names_a_tab_that_is_already_in_place_in_its_space() {
  local tag
  setup_case place-in-place
  tag=$(hometag_of)
  write_terminal "$D" t4 live fm-a1 "$tag" zsh /bin/zsh
  jq --arg t "$tag-fm-a1" '.labels["herdr.space"] = "fm-p-proj" | .labels["herdr.tab"] = $t' "$D/t4.json" > "$D/t4.tmp" && mv "$D/t4.tmp" "$D/t4.json"
  app_ls_with fm-p-proj "$tag-fm-a1"
  hc_shell 'fm_backend_hc_place default:t4 fm-a1 /projects/proj' >/dev/null 2>&1 || fail "place must succeed"
  assert_equals "$(app_calls)" \
    "do"$'\x1f'"tab.rename"$'\x1f''{"id":"'"$tag"'-fm-a1","name":"a1"}'$'\n'"do"$'\x1f'"space.rename"$'\x1f''{"id":"fm-p-proj","name":"proj"}' \
    "a tab already in its space is named after the task and the space after the project"
  assert_not_contains "$(cat "$D/log")" $'\x1flabel\x1f' "a tab already in place is not relabeled"
  pass "hc: place names a tab that is already in its project's space"
}

test_place_puts_an_adopted_secondmate_in_the_bridge() {
  local tag mate
  setup_case place-secondmate
  tag=$(hometag_of)
  mate="$D/mate"
  mkdir -p "$mate"
  primary_endpoint fmtest:t1
  jq -n '{address: "t1", state: "live", labels: {"herdr.space": "sp9ba4"}}' > "$D/t1.json"
  write_terminal "$D" t4 live fm-sm1 "$tag" zsh /bin/zsh
  jq '.labels["herdr.space"] = "fm-2ndmate-old"' "$D/t4.json" > "$D/t4.tmp" && mv "$D/t4.tmp" "$D/t4.json"
  hc_shell 'fm_backend_hc_place fmtest:t4 fm-sm1 "'"$mate"'" secondmate' || fail "place must succeed"
  assert_equals "$(jq -r '.labels["herdr.space"]' "$D/t4.json")" sp9ba4 "an adopted secondmate moves to the primary's space"
  pass "hc: place moves an adopted secondmate into the primary's space"
}

test_place_never_touches_a_terminal_that_is_not_the_tasks_own() {
  local tag out
  setup_case place-foreign
  tag=$(hometag_of)
  write_terminal "$D" t3 live fm-other "$tag" zsh /bin/zsh
  write_terminal "$D" t4 live fm-a1 other-home zsh /bin/zsh
  write_terminal "$D" t5 finished fm-a1 "$tag" "" ""
  for t in t3 t4 t5 t6; do
    out=$(hc_shell 'fm_backend_hc_place fmtest:'"$t"' fm-a1 /projects/proj' 2>&1) || fail "place must not fail the relaunch for $t"
    assert_contains "$out" "keeps its place" "a terminal that is not the task's live one is reported and left"
  done
  assert_not_contains "$(cat "$D/log")" $'\x1flabel\x1f' "no label may reach another task's, another home's, a finished or an absent terminal"
  pass "hc: place leaves another task's, another home's, a finished and an absent terminal alone"
}

test_place_that_cannot_label_warns_and_does_not_fail() {
  local tag out
  setup_case place-label-fails
  tag=$(hometag_of)
  write_terminal "$D" t4 live fm-a1 "$tag" zsh /bin/zsh
  touch "$D/label-fails"
  out=$(hc_shell 'fm_backend_hc_place default:t4 fm-a1 /projects/proj' 2>&1) || fail "a refused label must not fail the relaunch"
  assert_contains "$out" "keeps its place" "a refused label is reported"
  assert_equals "$(app_calls)" "" "nothing is renamed for a terminal that was not moved"
  pass "hc: place warns and goes on when hc refuses the labels"
}

# fm-spawn.sh end to end against the stub: a --secondmate spawn on hc is
# accepted, opens a tab in the primary's space (here the home's own space, for
# lack of a primary) under this home's labels, and stages a launch that runs in
# the secondmate home.
test_secondmate_spawn_lands_in_the_bridge_on_hc() {
  local id="hcsm$$" mate mate_abs tag out rc=0 run meta launch staged
  setup_case spawn-secondmate
  mate="$D/mate"
  mkdir -p "$mate/bin" "$mate/data" "$HOMEDIR/state" "$HOMEDIR/data" "$HOMEDIR/config"
  printf '# Firstmate\n' > "$mate/AGENTS.md"
  git -C "$mate" init -q
  git -C "$mate" add AGENTS.md
  git -C "$mate" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm initial
  printf 'Lab charter.\n' > "$mate/data/charter.md"
  printf '%s\n' "$id" > "$mate/.fm-secondmate-home"
  mate_abs=$(cd "$mate" && pwd -P)
  printf '#!/bin/sh\nexit 0\n' > "$FB/treehouse"
  chmod +x "$FB/treehouse"
  tag=$(FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"; fm_backend_source hc; fm_backend_hometag')
  printf '{"address":"t9"}\n' > "$D/run.json"
  jq -n --arg t "fm-$id" --arg h "$tag" '{address: "t9", state: "live", labels: {"firstmate.task": $t, "firstmate.home": $h}, cwd: "/start"}' > "$D/t9.json"
  out=$(FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT HC_SESSION=fmtest \
    FM_SPAWN_NO_GUARD=1 FM_SKIP_SECONDMATE_SYNC=1 FM_SKIP_SECONDMATE_INHERIT=1 \
    "$FM_TEST_ROOT/bin/fm-spawn.sh" "$id" "$mate" "sh -c 'sleep 60'" --secondmate --backend hc 2>&1) || rc=$?
  launch=$(grep $'\x1fsend\x1f' "$D/log" | sed -n "s/.*\. '\(\/tmp\/fm-$id+[^']*\)'.*/\1/p" | tail -1)
  staged=no
  [ -n "$launch" ] && grep -qF "FM_HOME='$mate_abs'" "$launch" && staged=yes
  rm -rf "/tmp/fm-$id" "/tmp/fm-$id+"*
  expect_code 0 "$rc" "a --secondmate spawn on hc must succeed"$'\n'"$out"
  assert_equals yes "$staged" "the staged launch must run in the secondmate home"
  run=$(grep $'\x1frun\x1f' "$D/log")
  for want in $'--cwd\x1f'"$mate_abs" "firstmate.task=fm-$id" "firstmate.home=$tag" "herdr.space=fm-$tag"; do
    assert_contains "$run" "$want" "the secondmate's hc run must carry $want"
  done
  meta="$HOMEDIR/state/$id.meta"
  for want in kind=secondmate backend=hc hc_session=fmtest hc_terminal=t9 "home=$mate_abs"; do
    assert_contains "$(cat "$meta")" "$want" "the secondmate's record must carry $want"
  done
  pass "hc: fm-spawn --secondmate opens a tab in the bridge space and launches it in its home"
}

# fm-spawn.sh --relaunch end to end against the stub: the terminal a relaunch
# adopts comes out in the space of its project, which is where the task would
# open today, whatever space it was born in.
test_relaunch_that_adopts_a_terminal_places_it_in_its_project_space() {
  local id="hcrl$$" proj wt tag out rc=0
  setup_case relaunch-place
  proj="$D/projects/proj"
  wt="$D/wt"
  fm_git_worktree "$proj" "$wt" "task-$id"
  mkdir -p "$HOMEDIR/state" "$HOMEDIR/data/$id" "$HOMEDIR/config"
  printf '# Task\n## Captain'"'"'s intent\nRelaunch placement.\n\n## Firstmate spec\nKeep the task.\n' > "$HOMEDIR/data/$id/brief.md"
  tag=$(FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"; fm_backend_source hc; fm_backend_hometag')
  {
    echo "window=fmtest:t9"
    echo "endpoint_task_id=$id"
    echo "worktree=$wt"
    echo "project=$proj"
    echo "harness=claude"
    echo "kind=scout"
    echo "mode=scout"
    echo "yolo=off"
    echo "tasktmp=/tmp/fm-$id"
    echo "backend=hc"
    echo "hc_session=fmtest"
    echo "hc_terminal=t9"
  } > "$HOMEDIR/state/$id.meta"
  write_terminal "$D" t9 live "fm-$id" "$tag" zsh /bin/zsh
  jq --arg wt "$wt" '.labels["herdr.space"] = "fm-old" | .labels["herdr.tab"] = "old-tab" | .foreground.cwd = $wt' "$D/t9.json" > "$D/t9.tmp" \
    && mv "$D/t9.tmp" "$D/t9.json"
  out=$(FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT HC_SESSION=fmtest \
    FM_SPAWN_NO_GUARD=1 "$FM_TEST_ROOT/bin/fm-spawn.sh" "$id" --relaunch --harness "sh -c 'sleep 60'" 2>&1) || rc=$?
  rm -rf "/tmp/fm-$id" "/tmp/fm-$id+"*
  expect_code 0 "$rc" "a relaunch that adopts an hc terminal must succeed"$'\n'"$out"
  assert_equals "$(jq -c '.labels | [.["herdr.space"], .["herdr.tab"]]' "$D/t9.json")" \
    '["fm-p-proj","'"$tag"'-fm-'"$id"'"]' "the adopted terminal must come out in its project's space"
  assert_not_contains "$(cat "$D/log")" $'\x1frun\x1f' "a relaunch adopts the terminal and must not start another"
  pass "hc: fm-spawn --relaunch applies the placement rule to the terminal it adopts"
}

# A restart that loses a terminal outright (not-found, or a program that ended)
# leaves a task whose record names an address nothing answers on. The control
# plane proves that absence and a relaunch starts ONE fresh terminal in the
# recorded session, then republishes the record with its address.
test_relaunch_that_finds_its_terminal_gone_starts_one_in_the_recorded_session() {
  local id="hcgone$$" proj wt tag out rc=0 verdict runs
  setup_case relaunch-gone
  proj="$D/projects/proj"
  wt="$D/wt"
  fm_git_worktree "$proj" "$wt" "task-$id"
  mkdir -p "$HOMEDIR/state" "$HOMEDIR/data/$id" "$HOMEDIR/config"
  printf '# Task\n## Captain'"'"'s intent\nReclaim.\n\n## Firstmate spec\nKeep the task.\n' > "$HOMEDIR/data/$id/brief.md"
  tag=$(FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"; fm_backend_source hc; fm_backend_hometag')
  {
    echo "window=fmtest:t9"
    echo "endpoint_task_id=$id"
    echo "worktree=$wt"
    echo "project=$proj"
    echo "harness=claude"
    echo "kind=scout"
    echo "mode=scout"
    echo "yolo=off"
    echo "tasktmp=/tmp/fm-$id"
    echo "backend=hc"
    echo "hc_session=fmtest"
    echo "hc_terminal=t9"
  } > "$HOMEDIR/state/$id.meta"
  # t9 answers not-found (no stub file); the core starts t10 for the task.
  printf '{"address":"t10"}\n' > "$D/run.json"
  write_terminal "$D" t10 live "fm-$id" "$tag" zsh /bin/zsh
  jq --arg wt "$wt" '.foreground.cwd = $wt' "$D/t10.json" > "$D/t10.tmp" && mv "$D/t10.tmp" "$D/t10.json"
  verdict=$(hc_shell '. "'"$FM_TEST_ROOT"'/bin/fm-control-lib.sh"; fm_control_endpoint_absence_verdict hc fmtest:t9')
  assert_equals "$verdict" "gone	" "a terminal hc answers not-found for is proven gone"
  out=$(FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT HC_SESSION=fmtest \
    FM_SPAWN_NO_GUARD=1 "$FM_TEST_ROOT/bin/fm-spawn.sh" "$id" --relaunch --harness "sh -c 'sleep 60'" 2>&1) || rc=$?
  rm -rf "/tmp/fm-$id" "/tmp/fm-$id+"*
  expect_code 0 "$rc" "a relaunch whose hc terminal is gone must start a fresh one"$'\n'"$out"
  runs=$(grep -c $'\x1frun\x1f' "$D/log")
  assert_equals "$runs" 1 "exactly one terminal is started for the task"
  assert_contains "$(cat "$D/log")" $'\x1f--cwd\x1f'"$wt" "the terminal opens in the task's recorded worktree"
  assert_contains "$(cat "$D/log")" $'\x1fherdr.space=fm-p-proj' "the terminal is placed by its project, not by its worktree's name"
  assert_grep 'hc_terminal=t10' "$HOMEDIR/state/$id.meta" "the record must name the new terminal"
  assert_grep 'window=fmtest:t10' "$HOMEDIR/state/$id.meta" "the record's endpoint must follow the new terminal"
  assert_grep 'hc_session=fmtest' "$HOMEDIR/state/$id.meta" "the task stays in its recorded hc session"
  pass "hc: a relaunch whose terminal is gone starts one fresh terminal in the recorded session and rebinds the record"
}

test_naming_is_best_effort_and_never_blocks_the_task() {
  local out
  setup_case app-down
  printf '{"address":"t9"}\n' > "$D/run.json"
  touch "$D/app-down"
  out=$(hc_shell 'fm_backend_hc_create_task default fm-a1 /proj' 2>/dev/null) || fail "a closed app must not fail the task"
  assert_equals "$out" t9 "the task starts without the app"
  assert_equals "$(app_calls)" "" "no rename is sent to an app that does not answer"
  rm -f "$D/app-down"
  out=$(FM_HC_APP_WAIT_TRIES=3 hc_shell 'fm_backend_hc_create_task default fm-a2 /proj' 2>&1 >/dev/null)
  assert_contains "$out" "did not show tab" "a tab the app never shows is reported"
  assert_equals "$(app_calls)" "" "nothing is renamed before the app shows the tab"
  pass "hc: naming is best effort: no app, or no tab in time, still starts the task"
}

test_create_task_keeps_terminal_on_opt_in() {
  setup_case keep
  printf '{"address":"t9"}\n' > "$D/run.json"
  CASE_HC_KEEP_TASKS=1 hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /worktree' \
    >/dev/null || fail "opted-in create_task must succeed"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log")" $'\x1f--keep\x1f' "an opted-in terminal must pass --keep to hc run"
  pass "hc: create_task passes --keep on opt-in"
}

# make_platform_fakebin <dir>: a `uname` that reports FAKE_UNAME (or fails
# when FAKE_UNAME_FAIL is set) and a `cygpath` that logs its arguments and,
# per FAKE_CYGPATH (ok|fail|empty), prints a Windows bash path, fails, or
# prints nothing. Prepended to PATH, it stands in for the host platform.
make_platform_fakebin() {  # <dir> -> echoes fakebin dir
  local pb="$1/platformbin"
  mkdir -p "$pb"
  cat > "$pb/uname" <<'SH'
#!/usr/bin/env bash
[ -z "${FAKE_UNAME_FAIL:-}" ] || exit 1
printf '%s\n' "${FAKE_UNAME:?}"
SH
  cat > "$pb/cygpath" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_HC_DIR:?}/cygpath.log"
case "${FAKE_CYGPATH:-ok}" in
  ok) printf '%s\n' 'C:\Git\usr\bin\bash.exe' ;;
  empty) : ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$pb/uname" "$pb/cygpath"
  printf '%s\n' "$pb"
}

# expected_run_line <hometag> [program...]: the exact logged `hc run` call for
# task fm-a1 in /proj, with any program appended after the labels.
expected_run_line() {  # <hometag> [program...]
  local tag=$1 a
  shift
  printf 'HC_SESSION=fmtest HC_SOCKET='
  for a in run --bg --json --keep --no-parent --outlive-parent --no-notify --cwd /proj \
    --label firstmate.task=fm-a1 --label "firstmate.home=$tag" \
    --label "firstmate.home-path=$(cd "$HOMEDIR" && pwd -P)" \
    --label "herdr.space=fm-p-proj" --label "herdr.tab=$tag-fm-a1" "$@"; do
    printf '\x1f%s' "$a"
  done
  printf '\n'
}

# Workers must start in the shell fm-spawn types into: on a native-Windows bash
# (uname MINGW*, MSYS*, CYGWIN*) hc run gets Git Bash as a login shell, while
# every other platform keeps hc's default shell with unchanged arguments.
test_create_task_shell_follows_the_host_platform() {
  local tag pb os want out
  setup_case platform
  printf '{"address":"t9"}\n' > "$D/run.json"
  pb=$(make_platform_fakebin "$D")
  tag=$(hometag_of)
  for os in MINGW64_NT-10.0-26100 MINGW32_NT-10.0 MSYS_NT-10.0-26100 CYGWIN_NT-10.0-26100 \
    Linux Darwin FreeBSD; do
    : > "$D/log"
    rm -f "$D/cygpath.log"
    case "$os" in
      MINGW*|MSYS*|CYGWIN*) want=$(expected_run_line "$tag" 'C:\Git\usr\bin\bash.exe' -l) ;;
      *) want=$(expected_run_line "$tag") ;;
    esac
    out=$(FAKE_UNAME=$os CASE_PATH_PREFIX=$pb hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj')
    assert_equals t9 "$out" "create_task on $os prints the new address"
    assert_equals "$want" "$(grep $'\x1frun\x1f' "$D/log")" "hc run arguments on $os"
    case "$os" in
      MINGW*|MSYS*|CYGWIN*)
        assert_equals "-w /usr/bin/bash" "$(cat "$D/cygpath.log")" "$os resolves Git Bash as a Windows path" ;;
      *) [ ! -e "$D/cygpath.log" ] || fail "$os must not consult cygpath" ;;
    esac
  done
  : > "$D/log"
  out=$(FAKE_UNAME_FAIL=1 CASE_PATH_PREFIX=$pb hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj')
  assert_equals t9 "$out" "create_task without a readable platform prints the new address"
  assert_equals "$(expected_run_line "$tag")" "$(grep $'\x1frun\x1f' "$D/log")" \
    "an unreadable platform keeps hc's default shell"
  pass "hc: create_task starts Git Bash on native-Windows bash and the default shell elsewhere"
}

# A Windows host whose Git Bash path cannot be resolved must refuse before any
# hc call instead of starting hc's default shell or an empty program.
test_create_task_refuses_an_unresolved_git_bash() {
  local pb mode err rc
  setup_case nobash
  printf '{"address":"t9"}\n' > "$D/run.json"
  pb=$(make_platform_fakebin "$D")
  for mode in fail empty; do
    : > "$D/log"
    rc=0
    err=$(FAKE_UNAME=MINGW64_NT-10.0 FAKE_CYGPATH=$mode CASE_PATH_PREFIX=$pb \
      hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj' 2>&1 >/dev/null) || rc=$?
    [ "$rc" -ne 0 ] || fail "an unresolved Git Bash ($mode) must refuse"
    assert_contains "$err" "Git Bash" "the refusal ($mode) names Git Bash"
    assert_equals "" "$(cat "$D/log")" "an unresolved Git Bash ($mode) must not reach hc"
  done
  pass "hc: create_task refuses when Git Bash cannot be resolved on Windows"
}

test_control_interrupt_delivers_the_harness_keys() {
  local tag out rc=0 id=hcint1
  setup_case interrupt
  tag=$(hometag_of)
  write_terminal "$D" t2 live "fm-$id" "$tag" 2.1.312 claude
  mkdir -p "$HOMEDIR/state" "$HOMEDIR/data"
  printf 'window=fmtest:t2\nendpoint_task_id=%s\nworktree=%s\nproject=%s\nharness=claude\nkind=scout\nbackend=hc\nhc_session=fmtest\nhc_terminal=t2\n' \
    "$id" "$D" "$D" > "$HOMEDIR/state/$id.meta"
  out=$(FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$HOMEDIR \
    FM_STATE_OVERRIDE="$HOMEDIR/state" FM_DATA_OVERRIDE="$HOMEDIR/data" FM_CONTROL_POLL=0.05 \
    "$FM_TEST_ROOT/bin/fm-control.sh" "$id" interrupt 2>&1) || rc=$?
  expect_code 0 "$rc" "interrupt on an hc task should succeed"$'\n'"$out"
  assert_contains "$(grep $'\x1fkeys\x1f' "$D/log")" $'keys\x1f--json\x1ft2\x1f--\x1fesc' "interrupt must press Escape on the recorded terminal"
  pass "hc: fm-control interrupt delivers the harness's interrupt key"
}

test_foreign_or_unlabeled_terminal_gets_no_input_and_no_close() {
  local tag
  setup_case foreign
  tag=$(hometag_of)
  write_terminal "$D" t3 live fm-other "$tag" zsh /bin/zsh
  write_terminal "$D" t4 live fm-a1 other-home zsh /bin/zsh
  write_terminal "$D" t5 live "" "" zsh /bin/zsh
  expect_refused hc_shell 'fm_backend_send_key hc fmtest:t3 Enter fm-a1'
  expect_refused hc_shell 'fm_backend_send_key hc fmtest:t4 Enter fm-a1'
  expect_refused hc_shell 'fm_backend_kill hc fmtest:t5'
  expect_refused hc_shell 'fm_backend_kill hc fmtest:t4'
  assert_not_contains "$(cat "$D/log")" $'\x1fkeys\x1f' "no key may reach a foreign terminal"
  assert_not_contains "$(cat "$D/log")" $'\x1fkill\x1f' "no foreign terminal may be closed"
  pass "hc: another task's, another home's, or an unlabeled terminal gets no input and no close"
}

test_invalid_session_never_reaches_hc() {
  setup_case session
  expect_refused hc_shell 'fm_backend_hc_cli "" ls'
  expect_refused hc_shell 'fm_backend_send_key hc :t2 Enter'
  assert_equals "$(cat "$D/log" 2>/dev/null)" "" "an empty or malformed session must not call hc"
  pass "hc: an empty session never falls through to the ambient core"
}

# hc 0.1.14 lets an exported HC_SOCKET win over HC_SESSION, so an inherited one
# would send every call to another core.
test_inherited_socket_never_overrides_the_session() {
  setup_case socket
  HC_SOCKET=/elsewhere/other.sock hc_shell 'fm_backend_hc_cli fmtest ls' >/dev/null
  assert_contains "$(cat "$D/log")" "HC_SESSION=fmtest HC_SOCKET="$'\x1f'"ls" "hc must run with HC_SOCKET unset"
  pass "hc: an inherited HC_SOCKET never overrides the session pin"
}

# hc 0.1.20 wraps `hc send` text in <hc from="tN"> when it sees the caller's
# terminal markers, which broke a relaunch run from inside an hc terminal.
test_ambient_terminal_markers_never_reach_hc() {
  setup_case markers
  HC_TERMINAL_ID=t7 HC_TERMINAL_SOCKET=/run/herdr-core/default.sock HC_SCOPE=scope7 \
    hc_shell 'fm_backend_hc_cli fmtest ls' >/dev/null
  assert_equals "unset|unset|unset" "$(cat "$D/ambient")" "hc must run without HC_TERMINAL_ID, HC_TERMINAL_SOCKET, HC_SCOPE"
  pass "hc: ambient terminal markers never reach hc"
}

test_agent_state_classifies_foreground_and_absence() {
  local tag out
  setup_case state
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-a1 "$tag" 2.1.312 claude
  write_terminal "$D" t2 live fm-a1 "$tag" zsh /bin/zsh
  write_terminal "$D" t3 finished fm-a1 "$tag" "" ""
  write_terminal "$D" t4 live fm-a1 "$tag" node node
  write_terminal "$D" t5 live fm-a1 "$tag" "" ""
  printf '1\n' > "$D/t6.exit"
  # shellcheck disable=SC2016 # the inner shell expands it
  out=$(hc_shell 'for a in t1 t2 t3 t4 t5 t6 t7; do printf "%s=%s " $a "$(fm_backend_agent_state hc fmtest:$a)"; done')
  assert_equals "$out" "t1=alive t2=dead t3=missing t4=ambiguous t5=unreadable t6=unreadable t7=missing " \
    "agent_state over claude, shell, finished, other, no foreground, core error, not found"
  pass "hc: agent_state maps foreground, finished, not_found and core errors onto the shared vocabulary"
}

test_agent_state_reads_a_shell_wrappers_group() {
  local tag out wrapper
  setup_case wrapper
  tag=$(hometag_of)
  # A shell wrapper in its own process group, waiting on a harness child.
  set -m
  bash -c '(exec -a claude sleep 30); :' &
  wrapper=$!
  set +m
  write_terminal "$D" t9 live fm-a1 "$tag" bash bash
  jq --argjson p "$wrapper" '.foreground.pid = $p' "$D/t9.json" > "$D/t9.tmp" && mv "$D/t9.tmp" "$D/t9.json"
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -g "$wrapper" -f '^claude' >/dev/null && break; sleep 0.1; done
  out=$(hc_shell 'fm_backend_agent_state hc fmtest:t9')
  kill -- "-$wrapper" 2>/dev/null || true
  wait "$wrapper" 2>/dev/null || true
  assert_equals "$out" alive "a shell wrapper running a harness child is alive"
  pass "hc: agent_state reads a shell wrapper's process group before calling it dead"
}

test_kill_proves_the_terminal_is_gone() {
  local tag
  setup_case kill
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-a1 "$tag" zsh /bin/zsh
  hc_shell 'fm_backend_kill hc fmtest:t1' || fail "closing a live own terminal must succeed"
  assert_contains "$(cat "$D/log")" $'\x1fkill\x1f--json\x1ft1' "kill must end the program"
  assert_contains "$(cat "$D/log")" $'\x1frm\x1f--json\x1ft1' "kill must remove the terminal"
  hc_shell 'fm_backend_kill hc fmtest:t1' || fail "an already-gone terminal is a silent success"
  write_terminal "$D" t2 live fm-a1 "$tag" zsh /bin/zsh
  touch "$D/rm-sticks"
  expect_refused hc_shell 'fm_backend_kill hc fmtest:t2'
  pass "hc: kill ends and removes the terminal and refuses when it survives"
}

test_kill_refuses_another_tasks_terminal() {
  local tag
  setup_case kill-label
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-other "$tag" zsh /bin/zsh
  write_terminal "$D" t2 live fm-a1 "$tag" zsh /bin/zsh
  expect_refused hc_shell 'fm_backend_kill hc fmtest:t1 "" fm-a1'
  [ -f "$D/t1.json" ] || fail "another task's terminal must stay alive"
  assert_not_contains "$(cat "$D/log")" $'\x1fkill\x1f' "another task's terminal must not be closed"
  hc_shell 'fm_backend_kill hc fmtest:t2 "" fm-a1' || fail "closing the task's own labeled terminal must succeed"
  [ ! -f "$D/t2.json" ] || fail "the task's own terminal must be removed"
  pass "hc: teardown's expected label refuses another task's terminal and closes the matching one"
}

# Forced retirement of an hc secondmate closes its own terminal as this home
# and each of its crew as the secondmate home whose labels they carry.
test_forced_secondmate_teardown_closes_its_crew_as_their_home() {
  local tag mate mate_tag out rc=0
  setup_case teardown-secondmate
  mate="$D/mate"
  mkdir -p "$mate/state" "$mate/data" "$mate/config" "$HOMEDIR/state" "$HOMEDIR/data" "$HOMEDIR/config"
  printf 'sm' > "$mate/.fm-secondmate-home"
  tag=$(hometag_of)
  mate_tag=$(HOMEDIR=$mate hometag_of)
  write_terminal "$D" t2 live fm-sm "$tag" zsh /bin/zsh
  write_terminal "$D" t3 live fm-crew "$mate_tag" zsh /bin/zsh
  printf 'window=fmtest:t2\nendpoint_task_id=sm\nworktree=%s\nproject=%s\nhome=%s\nmode=secondmate\nprojects=\nharness=claude\nyolo=off\nkind=secondmate\nbackend=hc\nhc_session=fmtest\nhc_terminal=t2\n' \
    "$mate" "$mate" "$mate" > "$HOMEDIR/state/sm.meta"
  printf 'window=fmtest:t3\nendpoint_task_id=crew\nworktree=%s\nproject=%s\nharness=claude\nkind=ship\nbackend=hc\nhc_session=fmtest\nhc_terminal=t3\n' \
    "$D/no-crew-copy" "$D/no-crew-copy" > "$mate/state/crew.meta"
  out=$(FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$HOMEDIR \
    "$FM_TEST_ROOT/bin/fm-teardown.sh" sm --force 2>&1) || rc=$?
  expect_code 0 "$rc" "forced teardown of an hc secondmate must succeed"$'\n'"$out"
  [ ! -f "$D/t3.json" ] || fail "the secondmate's crew terminal must be closed"
  [ ! -f "$D/t2.json" ] || fail "the secondmate's own terminal must be closed"
  pass "hc: forced secondmate teardown closes its crew as their own home and its own terminal as this one"
}

test_capture_and_current_path_read_the_recorded_terminal() {
  local tag out
  setup_case read
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-a1 "$tag" zsh /bin/zsh
  out=$(hc_shell 'fm_backend_capture hc fmtest:t1 40 fm-a1; fm_backend_visible_capture hc fmtest:t1 fm-a1; fm_backend_hc_current_path fmtest:t1 fm-a1')
  assert_contains "$out" "screen of t1" "capture reads the recorded terminal"
  assert_contains "$out" "/live" "current_path prefers the foreground cwd"
  assert_contains "$(cat "$D/log")" $'read\x1f--lines\x1f40\x1ft1' "capture asks for the requested history"
  assert_contains "$(cat "$D/log")" $'read\x1f--lines\x1f0\x1ft1' "visible capture reads the screen only"
  pass "hc: capture, visible capture, and current path read the recorded terminal"
}

test_endpoint_validation_binds_hc_meta() {
  local meta out
  setup_case meta
  meta="$D/a1.meta"
  printf 'window=fmtest:t4\nendpoint_task_id=a1\nworktree=/wt\nproject=/p\nbackend=hc\nhc_session=fmtest\nhc_terminal=t4\n' > "$meta"
  out=$(bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"; fm_backend_validate_task_endpoint "'"$meta"'" a1 && echo "$FM_BACKEND_VALIDATED_BACKEND $FM_BACKEND_VALIDATED_TARGET"')
  assert_equals "$out" "hc fmtest:t4" "a consistent hc record validates to its target"
  printf 'window=fmtest:t5\nendpoint_task_id=a1\nworktree=/wt\nproject=/p\nbackend=hc\nhc_session=fmtest\nhc_terminal=t4\n' > "$meta"
  expect_refused bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"; fm_backend_validate_task_endpoint "'"$meta"'" a1 2>/dev/null'
  pass "hc: endpoint validation requires window to equal hc_session:hc_terminal"
}

# make_hc_socket: a real unix socket where hc keeps <session>'s, under a
# private XDG_RUNTIME_DIR, so the launcher probe's socket check is genuine.
make_hc_socket() {  # <session> -> sets RUNDIR and SOCK
  RUNDIR="$D/run"
  SOCK="$RUNDIR/herdr-core/$1.sock"
  mkdir -p "${SOCK%/*}"
  python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$SOCK" \
    || fail "could not create a unix socket for the launcher probe"
}

# launcher_terminal <address> <pid>: the terminal Firstmate itself runs in. It
# carries no task labels, like the captain's own Herdr.app terminal.
launcher_terminal() {
  jq -n --arg a "$1" --argjson p "$2" '{address: $a, state: "live", pid: $p, labels: {}}' > "$D/$1.json"
}

# in_launcher <pid> <script>: run <script> as a process whose environment names
# terminal t1 on the private socket, plus the stale TMUX and Herdr 1 variables
# a herdr-core started from such a pane hands to every terminal.
in_launcher() {  # <pid> <script>
  launcher_terminal t1 "$1"
  FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$HOMEDIR \
    XDG_RUNTIME_DIR=$RUNDIR HC_TERMINAL_ID=t1 HC_TERMINAL_SOCKET=$SOCK \
    TMUX='/tmp/tmux-1/default,1,0' TMUX_PANE='%3' HERDR_ENV=1 HERDR_PANE_ID='w28G:p6E' \
    bash -c '
      unset HC_SESSION HC_SOCKET HERDR_SOCKET_PATH HERDR_SESSION
      . "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"
      '"$2"
}

# The captain's case: a herdr-core started from a Herdr 1 pane hands that pane's
# variables to its terminals. Only the terminal whose own shell is an ancestor
# selects hc; the same markers on a process outside that terminal (a tmux or
# Herdr 1 pane started from it, whose server detached) keep their own backend.
test_detect_needs_the_terminal_shell_among_ancestors() {
  local out other
  setup_case detect
  make_hc_socket fmtest
  # shellcheck disable=SC2016 # the inner shell expands it
  out=$(in_launcher $$ 'fm_backend_detect; echo " $FM_BACKEND_DETECT_SIGNAL"; fm_backend_name')
  assert_equals "$out" "hc HC_TERMINAL_ID"$'\n'"hc" "a live hc terminal running this process selects hc over its inherited TMUX and HERDR_ENV"
  assert_contains "$(cat "$D/log")" "HC_SESSION= HC_SOCKET=$SOCK"$'\x1fget\x1f--json\x1ft1' "the probe must ask the terminal's own socket"
  sleep 30 &
  other=$!
  out=$(in_launcher "$other" 'fm_backend_detect')
  kill "$other" 2>/dev/null || true
  wait "$other" 2>/dev/null || true
  assert_equals "$out" tmux "an hc terminal that is not this process's ancestor must not select hc"
  out=$(in_launcher $$ 'XDG_RUNTIME_DIR=/elsewhere fm_backend_detect')
  assert_equals "$out" tmux "a socket outside hc's own path for its session must not select hc"
  jq '.state = "finished"' "$D/t1.json" > "$D/t1.tmp"
  out=$(in_launcher $$ 'cp "'"$D"'/t1.tmp" "'"$D"'/t1.json"; fm_backend_detect')
  assert_equals "$out" tmux "a finished hc terminal must not select hc"
  rm -f "$SOCK"
  out=$(in_launcher $$ 'fm_backend_detect')
  assert_equals "$out" tmux "a missing socket must not select hc, and no core may be asked"
  pass "hc: runtime detection selects hc only when the named live terminal's shell is an ancestor"
}

# Herdr 1 must not take an inherited pane id for the launcher's own pane, which
# refused every spawn when that pane was gone. A real Herdr 1 pane has no hc
# ancestor, so its claimed identity is still checked exactly as before.
test_herdr_launcher_ignores_a_pane_inherited_by_an_hc_terminal() {
  local out other
  setup_case launcher
  make_hc_socket default
  out=$(in_launcher $$ 'fm_backend_source herdr; fm_backend_herdr_launcher_identity default 2>&1; echo "rc=$?"')
  assert_equals "$out" "rc=2" "an inherited Herdr pane inside a live hc terminal reads as no Herdr launcher"
  sleep 30 &
  other=$!
  out=$(in_launcher "$other" 'fm_backend_source herdr; fm_backend_herdr_launcher_identity default 2>&1; echo "rc=$?"')
  kill "$other" 2>/dev/null || true
  wait "$other" 2>/dev/null || true
  assert_contains "$out" "rc=1" "outside an hc terminal a claimed Herdr pane is still verified and refused when it cannot be read"
  pass "hc: Herdr 1 placement ignores a pane id an hc terminal inherited and keeps checking real panes"
}

test_supervisor_target_names_the_hc_terminal() {
  local out other
  setup_case supervisor
  make_hc_socket default
  out=$(in_launcher $$ '. "'"$FM_TEST_ROOT"'/bin/fm-supervisor-target-lib.sh"; discover_supervisor_backend; echo; discover_supervisor_target')
  assert_equals "$out" "hc"$'\n'"default:t1" "the supervisor pane is the hc terminal, not the inherited tmux or Herdr pane"
  sleep 30 &
  other=$!
  out=$(in_launcher "$other" '. "'"$FM_TEST_ROOT"'/bin/fm-supervisor-target-lib.sh"; discover_supervisor_backend; echo; discover_supervisor_target')
  kill "$other" 2>/dev/null || true
  wait "$other" 2>/dev/null || true
  assert_equals "$out" "tmux"$'\n''%3' "without the ancestry proof the tmux pane keeps the supervisor"
  pass "hc: supervisor discovery names the hc terminal Firstmate runs in"
}

# hc's screen read carries no styling, so Kiro's idle placeholder is only
# provably idle when the caller names the Kiro harness, as the doorbell does.
test_kiro_composer_reads_unstyled_idle_as_empty() {
  local out
  setup_case kiro-composer
  launcher_terminal t1 1
  printf 'transcript\n\n› ask a question or describe a task ↵\n' > "$D/t1.screen"
  out=$(hc_shell 'fm_backend_composer_state hc fmtest:t1 "" kiro-cli; echo; fm_backend_composer_state hc fmtest:t1')
  assert_equals "$out" "empty"$'\n'"unknown" "the Kiro idle row reads empty only with the kiro-cli harness"
  printf 'transcript\n\n› half typed command\n' > "$D/t1.screen"
  out=$(hc_shell 'fm_backend_composer_state hc fmtest:t1 "" kiro-cli')
  [ "$out" != empty ] || fail "a typed Kiro draft must never read empty"
  pass "hc: the Kiro composer reads idle as empty for the kiro-cli harness and never calls a draft empty"
}

test_control_can_prove_an_hc_agent_stopped() {
  bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-control-lib.sh"; fm_control_backend_state_verified hc' \
    || fail "hc has a process-level agent-state classifier, so exit and relaunch may rely on it"
  bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-control-lib.sh"; fm_control_backend_relaunch_supported hc' \
    || fail "an hc terminal's shell outlives its agent, so a replacement can be launched into it"
  pass "hc: the control plane accepts hc's agent state as proof for exit and relaunch"
}

test_container_ensure_gates_binary_version_and_generation() {
  local out
  setup_case gate
  out=$(hc_shell 'fm_backend_hc_container_ensure')
  assert_equals "$out" fmtest "container_ensure prints the session after every gate passes"
  : > "$D/log"
  FAKE_HC_VERSION=0.1.9 expect_refused hc_shell 'fm_backend_hc_container_ensure'
  FAKE_HC_VERSION=bogus expect_refused hc_shell 'fm_backend_hc_container_ensure'
  CASE_HC_KEEP_TASKS=1 FAKE_HC_VERSION=0.1.14 expect_refused hc_shell 'fm_backend_hc_container_ensure'
  CASE_HC_KEEP_TASKS=1 FAKE_HC_VERSION=0.1.15 hc_shell 'fm_backend_hc_container_ensure' >/dev/null \
    || fail "hc 0.1.15 must accept kept tasks"
  FAKE_HC_GENERATION=2 expect_refused hc_shell 'fm_backend_hc_container_ensure'
  FAKE_HC_GENERATION=1 hc_shell 'fm_backend_hc_container_ensure' >/dev/null \
    || fail "generation 1 must be accepted"
  assert_contains "$(cat "$D/log")" $'\x1fconnect\x1f' "container_ensure must run the hello handshake"
  pass "hc: container_ensure refuses a misnamed, old, or wrong-generation binary"
}

test_send_text_submit_confirms_through_send_wait() {
  local tag out log
  setup_case submit
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-a1 "$tag" zsh /bin/zsh
  out=$(hc_shell 'fm_backend_hc_send_text_submit fmtest:t1 "deploy now" 3 0.4 0 fm-a1')
  assert_equals "$out" empty "a started turn confirms the submit"
  log=$(grep $'\x1fsend\x1f' "$D/log")
  assert_contains "$log" $'--wait\x1f--timeout\x1f' "submit must confirm through send --wait"
  assert_contains "$log" $'\x1f--\x1fdeploy now' "the text must arrive after the -- delimiter"
  printf '9\n' > "$D/send.exit"
  printf 'blocked\n' > "$D/send.kind"
  out=$(hc_shell 'fm_backend_hc_send_text_submit fmtest:t1 "deploy now" 3 0.4 0 fm-a1' 2>&1)
  assert_contains "$out" unknown "a blocked terminal is unknown, never forced"
  assert_contains "$out" blocked "the refusal must name the blocked cause"
  printf '11\n' > "$D/send.exit"
  out=$(hc_shell 'fm_backend_hc_send_text_submit fmtest:t1 "deploy now" 3 0.4 0 fm-a1')
  assert_equals "$out" send-failed "a finished terminal is send-failed"
  printf '3\n' > "$D/send.exit"
  out=$(hc_shell 'fm_backend_hc_send_text_submit fmtest:t1 "deploy now" 3 0.4 0 fm-a1')
  assert_equals "$out" send-failed "a missing terminal is send-failed"
  rm -f "$D/send.exit" "$D/send.kind"
  printf '{"started":null,"wait":{"status":"idle","timed_out":true}}\n' > "$D/send.json"
  out=$(hc_shell 'fm_backend_hc_send_text_submit fmtest:t1 "deploy now" 3 0.4 0 fm-a1')
  assert_equals "$out" unknown "a silent program falls back to the composer screen, which cannot prove empty on a plain pane"
  pass "hc: send_text_submit proves the turn through send --wait and never forces a blocked terminal"
}

test_send_delimiters_and_binary_socket_pins() {
  local tag out
  setup_case pins
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-a1 "$tag" zsh /bin/zsh
  hc_shell 'fm_backend_hc_send_text_line fmtest:t1 "-rf / --force" fm-a1' \
    || fail "send_text_line must accept flag-looking text"
  assert_contains "$(cat "$D/log")" $'send\x1f--json\x1ft1\x1f--\x1f-rf / --force' \
    "flag-looking text must arrive after the -- delimiter"
  out=$(FM_HC_SOCKET=/tmp/pinned.sock hc_shell 'fm_backend_hc_cli fmtest ls'; cat "$D/log")
  assert_contains "$out" "HC_SOCKET=/tmp/pinned.sock" "FM_HC_SOCKET must pin the socket for the call"
  CASE_HC_BIN=/nonexistent/hc expect_refused hc_shell 'fm_backend_hc_cli fmtest ls'
  mkdir -p "$D/pinned"
  cp "$FB/hc" "$D/pinned/hc"
  out=$(CASE_HC_BIN="$D/pinned/hc" hc_shell 'fm_backend_hc_bin')
  assert_equals "$out" "$D/pinned/hc" "FM_HC_BIN must win over an hc on PATH"
  pass "hc: send text is -- delimited, and FM_HC_BIN/FM_HC_SOCKET pin the call"
}

test_required_tool_check_uses_the_adapter_resolver() {
  local out
  setup_case tools
  mkdir -p "$D/core-only" "$D/none"
  cp "$FB/hc" "$D/core-only/herdr-core"
  out=$(env -u FM_HC_BIN PATH="$D/core-only:/usr/bin:/bin" "$BASH" -c '
    . "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"
    fm_backend_required_tool_available hc hc && echo core-only-ok' 2>&1)
  assert_contains "$out" core-only-ok "a herdr-core-only install must satisfy the hc tool check"
  out=$(FM_HC_BIN="$FB/hc" PATH="$D/none:/usr/bin:/bin" "$BASH" -c '
    . "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"
    fm_backend_required_tool_available hc hc && echo pinned-ok' 2>&1)
  assert_contains "$out" pinned-ok "an FM_HC_BIN-only install must satisfy the hc tool check"
  out=$(FM_HC_BIN=/nonexistent/hc PATH="$FB:/usr/bin:/bin" "$BASH" -c '
    . "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"
    fm_backend_required_tool_available hc hc && echo found || echo missing' 2>&1)
  assert_contains "$out" missing "an unusable FM_HC_BIN must report hc missing even with hc on PATH"
  pass "hc: the bootstrap tool check resolves hc exactly as the adapter does"
}

fm_test_run \
  test_hc_is_spawn_capable_and_its_marker_alone_never_selects_it \
  test_required_tool_check_uses_the_adapter_resolver \
  test_create_task_is_independent_labeled_and_refuses_duplicates \
  test_create_task_keeps_terminal_on_opt_in \
  test_create_task_shell_follows_the_host_platform \
  test_create_task_refuses_an_unresolved_git_bash \
  test_worker_opens_as_a_named_tab_in_its_projects_space \
  test_workers_of_one_project_share_a_space_from_every_home_and_whatever_the_primary_answers \
  test_project_space_id_is_a_valid_label_value \
  test_a_reopened_project_space_is_named_again_on_every_spawn \
  test_secondmate_opens_in_the_primarys_space_and_its_crew_in_their_projects \
  test_place_moves_an_adopted_terminal_to_the_rule_and_then_leaves_it \
  test_place_names_a_relabeled_tab_and_says_the_app_moves_it_at_its_next_start \
  test_place_names_a_tab_that_is_already_in_place_in_its_space \
  test_place_puts_an_adopted_secondmate_in_the_bridge \
  test_place_never_touches_a_terminal_that_is_not_the_tasks_own \
  test_place_that_cannot_label_warns_and_does_not_fail \
  test_secondmate_spawn_lands_in_the_bridge_on_hc \
  test_relaunch_that_adopts_a_terminal_places_it_in_its_project_space \
  test_relaunch_that_finds_its_terminal_gone_starts_one_in_the_recorded_session \
  test_naming_is_best_effort_and_never_blocks_the_task \
  test_control_interrupt_delivers_the_harness_keys \
  test_foreign_or_unlabeled_terminal_gets_no_input_and_no_close \
  test_invalid_session_never_reaches_hc \
  test_inherited_socket_never_overrides_the_session \
  test_ambient_terminal_markers_never_reach_hc \
  test_agent_state_classifies_foreground_and_absence \
  test_agent_state_reads_a_shell_wrappers_group \
  test_kill_proves_the_terminal_is_gone \
  test_kill_refuses_another_tasks_terminal \
  test_forced_secondmate_teardown_closes_its_crew_as_their_home \
  test_capture_and_current_path_read_the_recorded_terminal \
  test_endpoint_validation_binds_hc_meta \
  test_detect_needs_the_terminal_shell_among_ancestors \
  test_herdr_launcher_ignores_a_pane_inherited_by_an_hc_terminal \
  test_supervisor_target_names_the_hc_terminal \
  test_kiro_composer_reads_unstyled_idle_as_empty \
  test_control_can_prove_an_hc_agent_stopped \
  test_container_ensure_gates_binary_version_and_generation \
  test_send_text_submit_confirms_through_send_wait \
  test_send_delimiters_and_binary_socket_pins
