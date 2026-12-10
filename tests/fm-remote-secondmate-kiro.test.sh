#!/usr/bin/env bash
# tests/fm-remote-secondmate-kiro.test.sh - a kiro-cli remote secondmate passes
# every gate that decides remote placement, launches on the Kiro account its
# remote home pins, and retires cleanly:
#
#   A) bin/fm-remote-secondmate-control.sh launch refuses a remote home whose
#      config/kiro-account names a logged-out data root before any endpoint
#      exists, naming that file and the login command.
#   B) With a logged-in pin, launch accepts kiro-cli and drives the ordinary
#      host-local secondmate spawn onto the Herdr fm-remote session: the typed
#      launch carries the pinned XDG_DATA_HOME, and the per-task KIRO_HOME
#      lives in the route state inside the home.
#   C) The relaunch verb accepts kiro-cli and reaches the ordinary control
#      plane's own pre-stop checkpoint.
#   D) bin/fm-spawn.sh's parent-side remote secondmate gate accepts kiro-cli and
#      proceeds to the remote transport hop.
#   E) Host-local retirement removes the mate's home, Kiro files included.
#   F) A host-local relaunch that completes prints no watcher alarm for the
#      parent-route state, which only the parent supervises.
#   G) The worker tool check's report for the mate's own Kiro session lands on
#      the home's parent channel and names the parent's remote relaunch tool.
#   H) The credits verb's pack reaches a live nested secondmate whose home is
#      elsewhere on the host: the records of the workers it already cleaned up
#      and of its live worker's Kiro home.
#
# The Herdr endpoint is the stateful fixture in tests/remote-herdr-fixture.sh,
# shown Kiro's idle composer so the launch gate sees a live TUI, and kiro-cli
# is a fake whose whoami answers like the real one: logged in only when
# $XDG_DATA_HOME/kiro-cli/data.sqlite3 exists. tests/fm-kiro-harness.test.sh
# owns the Kiro launch contract itself.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tests/remote-herdr-fixture.sh
. "$(dirname "${BASH_SOURCE[0]}")/remote-herdr-fixture.sh"

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-remote-secondmate-kiro)
mkdir -p "$TMP_ROOT"
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)
BASE_PATH=/usr/bin:/bin:/usr/sbin:/sbin

FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
install_remote_herdr_fixture "$FAKEBIN-root" "$TMP_ROOT/herdr.state" "$TMP_ROOT/herdr.log" \
  "$TMP_ROOT/herdr-send-fail" "$TMP_ROOT/herdr.sock"
mv "$FAKEBIN-root/bin/herdr" "$FAKEBIN/herdr"
rmdir "$FAKEBIN-root/bin" "$FAKEBIN-root"
printf '%s\n' '›' '  ask a question or describe a task' > "$TMP_ROOT/herdr.state.screen"
ln -sf "$(command -v git)" "$FAKEBIN/git"
ln -sf "$(command -v jq)" "$FAKEBIN/jq"
cat > "$FAKEBIN/kiro-cli" <<'SH'
#!/usr/bin/env bash
share=${XDG_DATA_HOME:-$HOME/.local/share}
case "${1:-}" in
  whoami)
    if [ -f "$share/kiro-cli/data.sqlite3" ]; then
      echo 'Logged in'
      exit 0
    fi
    echo 'Not logged in'
    exit 1
    ;;
  --version) echo 'kiro-cli 3.8.2' ;;
esac
exit 0
SH
chmod +x "$FAKEBIN/kiro-cli"

SSH_LOG="$TMP_ROOT/ssh-hops.log"
cat > "$FAKEBIN/fake-ssh" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$SSH_LOG"
exit 255
SH
chmod +x "$FAKEBIN/fake-ssh"

ID=sm-kiro
HOME_DIR="$TMP_ROOT/home-$ID"
mkdir -p "$HOME_DIR/bin" "$HOME_DIR/data" "$HOME_DIR/config"
printf '# Firstmate\n' > "$HOME_DIR/AGENTS.md"
printf '%s\n' "$ID" > "$HOME_DIR/.fm-secondmate-home"
printf '# Charter\n\nStand by until steering arrives.\n' > "$HOME_DIR/data/charter.md"
git -C "$HOME_DIR" init -q

ACCOUNT_HOME="$TMP_ROOT/account-home"
mkdir -p "$ACCOUNT_HOME"
# Two Kiro data roots on the remote account, as docs/configuration.md "Kiro data
# roots" builds them: one never logged in, one holding a login.
LOGGED_OUT_ROOT="$ACCOUNT_HOME/.local/share-kiro-dev10"
PINNED_ROOT="$ACCOUNT_HOME/.local/share-kiro-dev39"
mkdir -p "$LOGGED_OUT_ROOT" "$PINNED_ROOT/kiro-cli"
: > "$PINNED_ROOT/kiro-cli/data.sqlite3"
ctl() {
  PATH="$FAKEBIN:$BASE_PATH" TMUX='' FM_GATE_REFUSE_BYPASS=1 FM_SPAWN_NO_GUARD=1 \
    HOME="$ACCOUNT_HOME" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$HOME_DIR" \
    FM_KIRO_READY_POLLS=6 FM_KIRO_POLL_INTERVAL=0 \
    "$ROOT/bin/fm-remote-secondmate-control.sh" "$@"
}
META="$HOME_DIR/state/parent-route/$ID.meta"

# --- A) a logged-out pin in the remote home refuses the launch ---------------

printf '%s\n' "$LOGGED_OUT_ROOT" > "$HOME_DIR/config/kiro-account"
ctl launch "$ID" kiro-cli - - herdr > "$TMP_ROOT/refused.out" 2>&1 \
  && fail "a remote home pinned to a logged-out Kiro root launched anyway"
assert_grep "config/kiro-account pins Kiro workers to $LOGGED_OUT_ROOT, which is not logged in" \
  "$TMP_ROOT/refused.out" "the refusal did not name the remote home's pin"$'\n'"$(cat "$TMP_ROOT/refused.out")"
assert_grep "XDG_DATA_HOME=$LOGGED_OUT_ROOT kiro-cli login" "$TMP_ROOT/refused.out" \
  "the refusal did not name the login command for the pinned root"
assert_absent "$META" "a refused Kiro launch left endpoint metadata behind"
[ "$(jq -r '.workspaces | length' "$TMP_ROOT/herdr.state")" = 0 ] \
  || fail "a refused Kiro launch created a Herdr workspace"
pass "A a logged-out config/kiro-account in the remote home refuses before any endpoint exists"

# --- B) host-local launch on the pinned account -------------------------------

printf '%s\n' "$PINNED_ROOT" > "$HOME_DIR/config/kiro-account"
: > "$TMP_ROOT/herdr.log"
ctl launch "$ID" kiro-cli - - herdr > "$TMP_ROOT/launch.out" 2> "$TMP_ROOT/launch.err"
expect_code 0 "$?" "host-local remote secondmate launch on kiro-cli failed"$'\n'"$(cat "$TMP_ROOT/launch.err")"
assert_grep 'harness=kiro-cli' "$TMP_ROOT/launch.out" "the printed route lost the kiro-cli harness"
assert_grep 'target=fm-remote:' "$TMP_ROOT/launch.out" "the kiro-cli endpoint target is outside fm-remote"
assert_grep 'harness=kiro-cli' "$META" "endpoint metadata did not record the kiro-cli harness"
assert_grep "account=$PINNED_ROOT" "$META" "endpoint metadata did not record the pinned Kiro account"
assert_grep 'herdr_session=fm-remote' "$META" "endpoint metadata did not record the fm-remote session"
# The pane sources a staged launch file, so the launch's own bytes live there.
LAUNCH_FILE=$(sed -n "s/^pane send-text [^ ]* \. '\(.*\)' --session fm-remote\$/\1/p" "$TMP_ROOT/herdr.log" | tail -1)
[ -f "$LAUNCH_FILE" ] || fail "the Kiro launch typed no staged launch file into the pane"$'\n'"$(cat "$TMP_ROOT/herdr.log")"
assert_grep "XDG_DATA_HOME='$PINNED_ROOT' " "$LAUNCH_FILE" \
  "the Kiro launch did not carry the remote home's pinned data root"
assert_grep "kiro-cli' chat --v3 -a" "$LAUNCH_FILE" \
  "the launch was not the trusted interactive V3 TUI"
[ -d "$HOME_DIR/state/parent-route/$ID.kiro-home" ] \
  || fail "the per-task KIRO_HOME is not in the route state inside the home"
[ "$(ctl state "$ID")" = alive ] || fail "the kiro-cli endpoint did not read alive from its host-local route"
pass "B a host-local launch accepts kiro-cli on the remote home's pinned Kiro account"

# --- C) host-local relaunch ---------------------------------------------------

cp "$META" "$TMP_ROOT/meta-before-relaunch"
mkdir -p "$TMP_ROOT/not-a-checkout"
sed "s|^worktree=.*|worktree=$TMP_ROOT/not-a-checkout|" "$TMP_ROOT/meta-before-relaunch" > "$META"
if ctl relaunch "$ID" kiro-cli - - > "$TMP_ROOT/relaunch.out" 2>&1; then
  fail "relaunch with an unaccountable checkout should refuse in the control plane"
fi
assert_grep 'refusing to relaunch without a checkout whose unlanded work can be accounted for' \
  "$TMP_ROOT/relaunch.out" "a kiro-cli relaunch did not reach the control plane's own pre-stop checkpoint"$'\n'"$(cat "$TMP_ROOT/relaunch.out")"
cp "$TMP_ROOT/meta-before-relaunch" "$META"
pass "C host-local relaunch accepts kiro-cli and reaches the control plane"

# --- F) the parent-route state raises no watcher alarm ------------------------

# No watcher ever supervises the parent-route state, so a relaunch that
# completes there must not report supervision as down. ctl_guarded keeps the
# spawn's watcher guard enabled.
ctl_guarded() {
  PATH="$FAKEBIN:$BASE_PATH" TMUX='' FM_GATE_REFUSE_BYPASS=1 \
    HOME="$ACCOUNT_HOME" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$HOME_DIR" \
    FM_KIRO_READY_POLLS=6 FM_KIRO_POLL_INTERVAL=0 \
    "$ROOT/bin/fm-remote-secondmate-control.sh" "$@"
}
# The fake agent cannot be stopped, so it has already exited here: the pane
# reports no agent and relaunch starts a fresh one in its place.
jq '.typed = {} | .working = {}' "$TMP_ROOT/herdr.state" > "$TMP_ROOT/herdr.state.tmp" \
  && mv "$TMP_ROOT/herdr.state.tmp" "$TMP_ROOT/herdr.state"
ctl_guarded relaunch "$ID" kiro-cli - - > "$TMP_ROOT/relaunch-ok.out" 2>&1
expect_code 0 "$?" "a host-local kiro-cli relaunch failed"$'\n'"$(cat "$TMP_ROOT/relaunch-ok.out")"
assert_grep 'harness=kiro-cli' "$TMP_ROOT/relaunch-ok.out" "the relaunch did not print the confirmed route"
assert_no_grep 'WATCHER DOWN' "$TMP_ROOT/relaunch-ok.out" \
  "a remote relaunch reported the unsupervised parent-route state as a watcher outage"$'\n'"$(cat "$TMP_ROOT/relaunch-ok.out")"
pass "F a host-local relaunch prints no watcher alarm for the parent-route state"

# --- G) a stopped Kiro session reaches the parent channel ---------------------

# The worker tool check stops a session Firstmate's launch did not start and
# reports it once. For the mate's own agent that report must land on the
# home's parent channel, which the parent mirrors, and name the parent's
# remote relaunch tool.
printf 'schema=fm-secondmate-parent.v1\nroute=remote\nparent_host=parent-host\n' > "$HOME_DIR/.fm-secondmate-parent"
KIRO_HOME_DIR="$HOME_DIR/state/parent-route/$ID.kiro-home"
assert_present "$KIRO_HOME_DIR/.fm-kiro-required-tools" "the mate's KIRO_HOME lists no required tools"
printf '{"session_id":"sess_remote","hook_event_name":"PreToolUse","cwd":"%s","tool_name":"execute_bash","tool_input":{"command":"true"}}\n' "$HOME_DIR" \
  | (cd "$HOME_DIR" && env PATH="$FAKEBIN:$BASE_PATH" HOME="$ACCOUNT_HOME" FM_HOME="$HOME_DIR" \
      FM_STATE_OVERRIDE="$HOME_DIR/state/parent-route" KIRO_HOME="$KIRO_HOME_DIR" KIRO_WORKSPACE_ROOT="$HOME_DIR" \
      FM_KIRO_TASK_ID="$ID" FM_KIRO_STATE="$HOME_DIR/state/parent-route" \
      bash "$ROOT/bin/fm-kiro-turnend-hook.sh") > "$TMP_ROOT/hook.out" 2>&1
expect_code 2 "$?" "the tool check did not stop an unchecked mate session"$'\n'"$(cat "$TMP_ROOT/hook.out")"
grep -Eq '^blocked \[at=[0-9]+\]: kiro worker session sess_remote stopped: ' "$HOME_DIR/state/parent-replies.status" \
  || fail "the stopped mate session was not reported on the parent channel"$'\n'"$(cat "$HOME_DIR/state/parent-replies.status" 2>&1)"
assert_grep "relaunch it with bin/fm-remote-secondmate-relaunch.sh $ID kiro-cli " "$HOME_DIR/state/parent-replies.status" \
  "the report did not name the parent's remote relaunch tool"
[ ! -e "$HOME_DIR/state/parent-route/$ID.status" ] \
  || assert_no_grep 'kiro worker session' "$HOME_DIR/state/parent-route/$ID.status" \
    "the report went to the parent-route state, which nobody reads"
rm -f "$HOME_DIR/.fm-secondmate-parent" "$HOME_DIR/state/parent-replies.status"
pass "G a stopped remote Kiro mate session is reported on the parent channel"

# --- D) parent-side remote spawn ----------------------------------------------

PARENT="$TMP_ROOT/parent"
mkdir -p "$PARENT/data" "$PARENT/state" "$PARENT/config" "$PARENT/projects"
cat > "$PARENT/data/secondmates.md" <<EOF
- $ID - Remote Kiro mate (host: remote-host; root: $ROOT; home: $HOME_DIR; scope: remote Kiro verification; projects: none; added 2026-12-08)
EOF
PATH="$FAKEBIN:$BASE_PATH" TMUX='' FM_GATE_REFUSE_BYPASS=1 FM_SPAWN_NO_GUARD=1 \
  FM_HOME="$PARENT" FM_ROOT_OVERRIDE="$ROOT" \
  FM_STATE_OVERRIDE="$PARENT/state" FM_DATA_OVERRIDE="$PARENT/data" \
  FM_PROJECTS_OVERRIDE="$PARENT/projects" FM_CONFIG_OVERRIDE="$PARENT/config" \
  FM_SSH_BIN="$FAKEBIN/fake-ssh" HOME="$TMP_ROOT/parent-user-home" \
  "$ROOT/bin/fm-spawn.sh" "$ID" --secondmate --harness kiro-cli > "$TMP_ROOT/spawn.out" 2> "$TMP_ROOT/spawn.err" \
  && fail "the parent-side spawn should surface the unreachable remote transport"
assert_grep 'readiness could not be confirmed; preserved route' "$TMP_ROOT/spawn.err" \
  "the kiro-cli remote spawn did not pass the harness gate to the transport hop"$'\n'"$(cat "$TMP_ROOT/spawn.err")"
[ -s "$SSH_LOG" ] || fail "the kiro-cli remote spawn never reached the remote transport hop"
pass "D the parent-side remote spawn gate accepts kiro-cli"

# --- H) credits reaches a nested secondmate's home ----------------------------

NESTED_HOME="$TMP_ROOT/nested-home"
mkdir -p "$NESTED_HOME/state/live-w.kiro-home/sessions/ws/sess_live_w" "$NESTED_HOME/data/old-w"
printf 'nested\n' > "$NESTED_HOME/.fm-secondmate-home"
fm_write_meta "$HOME_DIR/state/nested.meta" "kind=secondmate" "home=$NESTED_HOME"
printf '{"timestamp":"2026-12-09T10:00:00.000Z","payload":{"type":"session_metadata","key":"creditSplit","value":{"main":2.5,"delegated":0,"auxiliary":0}}}\n' \
  > "$NESTED_HOME/state/live-w.kiro-home/sessions/ws/sess_live_w/messages.jsonl"
printf '{"task":"old-w","stages":[],"unstamped":[],"sessions":[{"session":"sess_old_w","samples":[[1796810000,1,0,0]]}],"closed":1796810100}\n' \
  > "$NESTED_HOME/data/old-w/kiro-credits.json"
ctl credits "$ID" > "$TMP_ROOT/credits.pack" 2> "$TMP_ROOT/credits.err"
expect_code 0 "$?" "the credits verb failed"$'\n'"$(cat "$TMP_ROOT/credits.err")"
mkdir -p "$TMP_ROOT/credits-unpacked"
PATH="$FAKEBIN:$BASE_PATH" "$ROOT/bin/fm-kiro-credits.sh" unpack "$TMP_ROOT/credits-unpacked" < "$TMP_ROOT/credits.pack" \
  > "$TMP_ROOT/unpack.out" 2>&1 || fail "the credits pack did not unpack"$'\n'"$(cat "$TMP_ROOT/unpack.out")"
NESTED_PACK="$TMP_ROOT/credits-unpacked/$ID/children/nested/children"
cmp -s "$NESTED_HOME/data/old-w/kiro-credits.json" "$NESTED_PACK/old-w/kiro-credits.json" \
  || fail "the pack lost the record of a worker the nested secondmate already cleaned up"
assert_equals sess_live_w "$(jq -r '.sessions[0].session' "$NESTED_PACK/live-w/kiro-credits.json" 2>/dev/null)" \
  "the pack lost the nested secondmate's live worker's Kiro sessions"
printf 'other\n' > "$NESTED_HOME/.fm-secondmate-home"
ctl credits "$ID" > /dev/null 2> "$TMP_ROOT/credits-mismatch.err" \
  && fail "the credits verb packed a nested home marked for another secondmate"
assert_grep "nested secondmate nested's home $NESTED_HOME is not marked as its home" "$TMP_ROOT/credits-mismatch.err" \
  "the refusal did not name the mismarked nested home"
rm -rf -- "$HOME_DIR/state/nested.meta" "$NESTED_HOME" "$HOME_DIR/data/nested"
pass "H the credits pack reaches a live nested secondmate's home elsewhere on the host"

# --- E) host-local retirement -------------------------------------------------

ctl retire "$ID" > "$TMP_ROOT/retire.out" 2>&1
expect_code 0 "$?" "host-local retirement of a kiro-cli mate failed"$'\n'"$(cat "$TMP_ROOT/retire.out")"
assert_absent "$HOME_DIR" "retirement left the kiro-cli mate's home behind"
[ "$(jq -r '.tabs | length' "$TMP_ROOT/herdr.state")" = 0 ] \
  || fail "retirement left the kiro-cli mate's Herdr pane open"
pass "E host-local retirement removes a kiro-cli mate's home and closes its pane"

echo "ALL TESTS PASSED"
