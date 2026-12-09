#!/usr/bin/env bash
# Behavior tests for the worker guard: bin/fm-worker-guard-pretool-check.sh and
# the policy it runs, bin/fm-worker-guard-policy.mjs. Every case feeds the
# transport a PreToolUse payload on stdin, as bin/fm-kiro-turnend-hook.sh does,
# or its --command form, against a home tree with credential files, and
# asserts the exit status and the reason a worker would read.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

GUARD="$ROOT/bin/fm-worker-guard-pretool-check.sh"
TMP_ROOT=$(fm_test_tmproot fm-worker-guard)
command -v node >/dev/null 2>&1 || fail "test needs node"
command -v jq >/dev/null 2>&1 || fail "test needs jq"

H="$TMP_ROOT/home"
WT="$TMP_ROOT/worktree"
mkdir -p "$H/config/muse" "$H/config/secondmate-accounts/work" "$H/state" "$H/bin" "$H/data" "$WT/config" "$WT/bin"
printf 'DATABASE_URL=postgres://prod\n' > "$H/config/prod-db.env"
printf 'token\n' > "$H/config/discord-bot-token"
printf '123\n' > "$H/config/discord-channel"
printf '{"web":{}}\n' > "$H/config/tec-google-oauth-web.json"
printf 'AGE-SECRET-KEY\n' > "$H/config/backup-age.key"
printf '{}\n' > "$H/config/muse/auth.json"
printf '{}\n' > "$H/config/crew-dispatch.json"
printf 'off\n' > "$H/config/calm"
printf 'claude\n' > "$H/config/secondmate-accounts/work/claude-account"
printf 'KEY=1\n' > "$H/.env"
printf 'DATABASE_URL=postgres://local\n' > "$WT/config/prod-db.env"
ln -s "$H/config/prod-db.env" "$WT/innocent-link"

# Runs the guard on a payload; sets RC, OUT and ERR.
run_payload() {  # <payload-json> [guard args...]
  local payload=$1
  shift
  printf '%s' "$payload" | bash "$GUARD" --home "$H" "$@" >"$TMP_ROOT/out" 2>"$TMP_ROOT/err" && RC=0 || RC=$?
  OUT=$(cat "$TMP_ROOT/out")
  ERR=$(cat "$TMP_ROOT/err")
}

tool_payload() {  # <tool> <tool-input-json> [<cwd>]
  jq -cn --arg tool "$1" --argjson input "$2" --arg cwd "${3:-$WT}" \
    '{session_id:"sess_guard",hook_event_name:"PreToolUse",cwd:$cwd,tool_name:$tool,tool_input:$input}'
}

shell_payload() {  # <command> [<cwd>] [<tool-input-cwd>]
  jq -cn --arg cmd "$1" --arg cwd "${2:-$WT}" --arg tcwd "${3:-}" \
    '{session_id:"sess_guard",hook_event_name:"PreToolUse",cwd:$cwd,tool_name:"execute_bash",
      tool_input:{command:$cmd,description:null,cwd:(if $tcwd == "" then null else $tcwd end),start_in_background:null,timeout:null}}'
}

expect_refused() {  # <payload-json> <text the reason must hold> <why>
  run_payload "$1" --claude
  expect_code 2 "$RC" "$3 must be refused"
  [ -z "$OUT" ] || fail "--claude must keep stdout empty on a refusal ($3), got: $OUT"
  assert_contains "$ERR" '"permissionDecision":"deny"' "$3: the refusal must be a PreToolUse deny"
  assert_contains "$ERR" "$2" "$3: the reason must say what was refused"
}

expect_allowed() {  # <payload-json> <why>
  run_payload "$1" --claude
  expect_code 0 "$RC" "$2 must be allowed"
  [ -z "$OUT$ERR" ] || fail "$2 must be allowed silently, got: $OUT$ERR"
}

expect_file_refused() {  # <payload-json> <credential file> <why>
  expect_refused "$1" "names $2, a Firstmate credential file" "$3"
}

test_refuses_any_tool_that_names_a_credential_file() {
  local file
  for file in "$H/config/prod-db.env" "$H/.env" "$H/config/discord-bot-token" \
    "$H/config/tec-google-oauth-web.json" "$H/config/backup-age.key" "$H/config/muse/auth.json"; do
    expect_file_refused "$(tool_payload read_file "$(jq -cn --arg p "$file" '{path:$p,offset:null,limit:null}')")" \
      "$file" "read_file of $file"
  done
  expect_file_refused "$(tool_payload read_file '{"path":"config/prod-db.env"}' "$H")" \
    "$H/config/prod-db.env" "a path relative to a cwd inside the home"
  expect_file_refused "$(tool_payload read_file "$(jq -cn --arg p "$WT/innocent-link" '{path:$p}')")" \
    "$H/config/prod-db.env" "a symlink to a credential file"
  expect_file_refused "$(tool_payload web_fetch "$(jq -cn --arg u "file://$H/.env" '{url:$u}')")" \
    "$H/.env" "a file:// URL"
  expect_file_refused "$(tool_payload tool_call "$(jq -cn --arg p "$H/config/prod-db.env" '{tool_id:"tool::code",arguments:{path:$p}}')")" \
    "$H/config/prod-db.env" "a deferred tool's argument"
  expect_file_refused "$(tool_payload fs_write "$(jq -cn --arg p "$H/config/new-api-token" '{path:$p,content:"x"}')")" \
    "$H/config/new-api-token" "creating a new credential file"
  expect_file_refused "$(tool_payload str_replace "$(jq -cn --arg p "$H/config/prod-db.env" '{path:$p,oldStr:"a",newStr:"b"}')")" \
    "$H/config/prod-db.env" "editing a credential file"
  expect_file_refused "$(tool_payload delete_file "$(jq -cn --arg p "$H/.env" '{path:$p}')")" \
    "$H/.env" "deleting a credential file"
  HOME="$TMP_ROOT" expect_file_refused "$(tool_payload read_file '{"path":"~/home/config/prod-db.env"}')" \
    "$H/config/prod-db.env" "a ~ path"
  run_payload "$(tool_payload read_file "$(jq -cn --arg p "$H/config/prod-db.env" '{path:$p}')")" --claude
  # shellcheck disable=SC2016 # the backticks are literal text of the refusal.
  assert_contains "$ERR" 'append a `blocked:` line naming the file and the step to your status file' \
    "the refusal must say what to do instead"
  assert_contains "$ERR" "Do not look for another way to reach it" "the refusal must close the other ways"
  pass "refuses read, write, edit, delete, and fetch of a credential file by absolute, relative, ~, symlink, and file:// paths"
}

test_allows_names_and_ordinary_home_files() {
  expect_allowed "$(tool_payload list_directory "$(jq -cn --arg p "$H/config" '{path:$p}')")" "listing the config folder"
  expect_allowed "$(tool_payload file_search "$(jq -cn --arg p "$H/config" '{path:$p,pattern:"*.env"}')")" "a file-name search"
  expect_allowed "$(tool_payload read_file "$(jq -cn --arg p "$H/config/crew-dispatch.json" '{path:$p}')")" "a non-credential config file"
  expect_allowed "$(tool_payload read_file "$(jq -cn --arg p "$H/config/calm" '{path:$p}')")" "a Firstmate flag file"
  expect_allowed "$(tool_payload read_file "$(jq -cn --arg p "$WT/config/prod-db.env" '{path:$p}')")" "the worktree's own config file"
  expect_allowed "$(tool_payload fs_write "$(jq -cn --arg p "$H/data/report.md" --arg c "The file $H/config/prod-db.env holds the URL.
Second line." '{path:$p,content:$c}')")" "a report that mentions a credential path"
  expect_allowed "$(tool_payload invoke_sub_agent "$(jq -cn --arg q "Do not read $H/config/prod-db.env; review the diff." '{name:"pstack-sol",prompt:$q}')")" \
    "a sub-agent prompt that mentions a credential path in a sentence"
  pass "allows file-name listings, non-credential config files, and text that mentions a credential path"
}

test_refuses_shell_commands_that_reach_a_credential_file() {
  local file="$H/config/prod-db.env"
  expect_file_refused "$(shell_payload "cat $file")" "$file" "cat"
  expect_file_refused "$(shell_payload "source $file && bun run migrate")" "$file" "source"
  expect_file_refused "$(shell_payload "set -a; . '$file'; set +a; env")" "$file" "a quoted dot-source"
  expect_file_refused "$(shell_payload "grep DATABASE_URL $file")" "$file" "grep of the file"
  expect_file_refused "$(shell_payload "while read -r line; do echo \"\$line\"; done < $file")" "$file" "a redirection"
  expect_file_refused "$(shell_payload "url=\$(< $file); echo ok")" "$file" "a \$(< file) read"
  expect_file_refused "$(shell_payload "docker compose --env-file=$file up -d")" "$file" "an --opt=path argument"
  expect_file_refused "$(shell_payload "ENV_FILE=$file make deploy")" "$file" "a variable assignment"
  expect_file_refused "$(shell_payload "C=$H/config; cat \"\$C/discord-bot-token\"")" "$H/config/discord-bot-token" "a variable holding the config folder"
  expect_file_refused "$(shell_payload "( cd $H && cat config/prod-db.env )")" "$file" "a path relative to a cd target"
  expect_file_refused "$(shell_payload "cat config/prod-db.env" "$WT" "$H")" "$file" "a path relative to the tool's own cwd"
  expect_file_refused "$(shell_payload "cat $H/config/*.env")" "$file" "a glob"
  expect_file_refused "$(shell_payload "cat $H/config/{prod-db,missing}.env")" "$file" "a brace expansion"
  expect_file_refused "$(shell_payload "bash -c 'cat $H/.env'")" "$H/.env" "a bash -c payload"
  expect_file_refused "$(shell_payload "eval \"cat $file\"")" "$file" "an eval payload"
  expect_file_refused "$(shell_payload "printf '%s\n' \"\$(cat $file)\"")" "$file" "a command substitution"
  expect_file_refused "$(shell_payload $'bash <<EOF\ncat '"$file"$'\nEOF')" "$file" "a here-document fed to bash"
  expect_file_refused "$(shell_payload "cp $file /tmp/copy.env")" "$file" "a copy"
  expect_file_refused "$(shell_payload "HOME=$TMP_ROOT; cat \$HOME/home/.env")" "$H/.env" "a \$HOME path"
  expect_file_refused "$(shell_payload "touch $H/config/new.env")" "$H/config/new.env" "creating a credential file"
  pass "refuses cat, source, grep, redirection, substitution, globs, braces, variables, cd targets, bash -c, eval, and here-documents"
}

test_refuses_recursive_reads_of_a_folder_holding_credentials() {
  expect_refused "$(shell_payload "grep -rn DATABASE_URL $H/config")" "reads every file under $H/config" "grep -r of config"
  expect_refused "$(shell_payload "rg DATABASE_URL $H")" "reads every file under $H" "rg over the home"
  expect_refused "$(shell_payload "find $H/config -type f -exec cat {} +")" "reads every file under $H/config" "find -exec"
  expect_refused "$(shell_payload "find $H/config -type f | xargs cat")" "reads every file under $H/config" "find piped to xargs"
  expect_refused "$(shell_payload "cp -r $H/config /tmp/config-copy")" "reads every file under $H/config" "cp -r"
  expect_refused "$(shell_payload "rsync -a $H/ backup:/srv/home/")" "reads every file under $H" "rsync"
  expect_allowed "$(shell_payload "grep -rn DATABASE_URL $H/bin $H/data")" "grep -r of folders without credentials"
  expect_allowed "$(shell_payload "find $H/config -name '*.md'")" "find without -exec"
  expect_allowed "$(shell_payload "ls -la $H/config")" "listing the config folder"
  expect_allowed "$(shell_payload "rg DATABASE_URL .")" "rg in the worktree"
  expect_allowed "$(shell_payload "grep -rn DATABASE_URL $H/config/secondmate-accounts")" "grep -r of a config folder that holds no credential"
  pass "refuses grep -r, rg, find -exec or xargs, cp -r, and rsync over a folder holding credentials, and nothing narrower"
}

test_allows_commands_that_mention_the_home_without_reaching_a_credential() {
  expect_allowed "$(shell_payload "echo \"working [at=1]: setup done\" >> '$H/state/t.status' && { [ ! -e '$H/config/fleet-ledger' ] || '$H/bin/fm-fleet-ledger.sh' appended '$H/config' '$H/state/t.status' >/dev/null 2>&1 || true; }")" \
    "the worker status command"
  expect_allowed "$(shell_payload "echo \"blocked [at=1]: needs $H/config/prod-db.env for the migration\" >> '$H/state/t.status'")" \
    "the blocked line the refusal asks for"
  expect_allowed "$(shell_payload "git commit -m \"keep $H/config/prod-db.env and pkill out of workers\"")" "a commit message"
  expect_allowed "$(shell_payload "cat $H/config/crew-dispatch.json")" "a non-credential config file"
  expect_allowed "$(shell_payload "cat config/prod-db.env")" "the worktree's own config file"
  expect_allowed "$(shell_payload "grep -rn token $WT/bin")" "a search whose pattern is a credential word"
  expect_allowed "$(shell_payload "cat \"\$SOME_FILE\"")" "a path the policy cannot know"
  pass "allows the status command, a blocked line, commit messages, ordinary config files, and the worktree's own files"
}

test_refuses_broad_kills() {
  local cmd
  for cmd in 'pkill -f leitor-cego.sh' 'killall node' 'killall5 -9' 'sudo pkill -f x' 'timeout 5 pkill x' \
    '/usr/bin/pkill -f x' 'nice -n 10 pkill x' "bash -c 'pkill -f build'" 'fuser -k 3000/tcp' \
    'pgrep -f x | xargs pkill'; do
    expect_refused "$(shell_payload "$cmd")" "kills processes by name, pattern, or port" "$cmd"
  done
  for cmd in 'kill -9 -1' 'kill -- -1' 'kill -s KILL -1' 'kill 0' 'kill -TERM -4321' 'kill -TERM -- -4321'; do
    expect_refused "$(shell_payload "$cmd")" "signals" "$cmd"
  done
  # shellcheck disable=SC2016 # each command is literal tool input for the guard, never expanded here.
  for cmd in 'kill $(pgrep -f leitor-cego.sh)' 'kill -9 `pidof node`' 'pgrep -f x | xargs kill' \
    "ps aux | grep vite | awk '{print \$2}' | xargs kill -9" 'kill $(lsof -t -i:3000)' \
    'for p in $(pgrep -f x); do kill "$p"; done' 'pgrep -f x | while read -r p; do kill "$p"; done'; do
    expect_refused "$(shell_payload "$cmd")" "looks processes up by name, pattern, or port" "$cmd"
  done
  run_payload "$(shell_payload 'pkill -f x')" --claude
  assert_contains "$ERR" 'Stop only a process you started yourself, by the pid you saved when you started it' \
    "the kill refusal must say what to do instead"
  pass "refuses pkill, killall, fuser -k, kill of -1, 0, or a group, and kill fed by pgrep, pidof, lsof, or ps"
}

test_allows_kills_of_a_saved_pid() {
  local cmd
  # shellcheck disable=SC2016 # each command is literal tool input for the guard, never expanded here.
  for cmd in 'make serve & pid=$!; sleep 2; curl -s localhost:3000; kill "$pid"' 'kill "$pid"' 'kill -TERM 4321' \
    'kill -9 "$(cat /tmp/my-server.pid)"' 'ps -p "$pid" >/dev/null && kill "$pid"' 'pgrep -f my-server' \
    'echo "never pkill or killall"' 'grep -rn pkill bin' 'man killall' 'kill -l'; do
    expect_allowed "$(shell_payload "$cmd")" "$cmd"
  done
  pass "allows a kill of a saved or named pid, a pid lookup alone, and kill words that are not executed"
}

test_judges_an_unreadable_command_on_its_text() {
  expect_refused "$(shell_payload "cat $H/config/prod-db.env 'unclosed")" "could not be parsed" "an unparseable credential read"
  expect_refused "$(shell_payload "pkill -f x 'unclosed")" "kills processes by name" "an unparseable pkill"
  expect_allowed "$(shell_payload "echo 'unclosed")" "an unparseable command that touches neither"
  pass "judges a command the lexer cannot read on its raw text"
}

test_reads_the_payload_and_renders_both_deny_shapes() {
  run_payload "$(shell_payload 'pkill -f x')"
  expect_code 2 "$RC" "a refusal without --claude must still exit 2"
  assert_contains "$OUT" '{"decision":"deny","reason":"[worker-guard]' "stdout must carry the Grok-shaped deny without --claude"
  assert_contains "$ERR" '"permissionDecision":"deny"' "stderr must carry the Claude-shaped deny"
  for payload in '' 'not json' '{"tool_name":"execute_bash"}'; do
    run_payload "$payload" --claude
    expect_code 0 "$RC" "a payload that names nothing must be allowed: '$payload'"
  done
  bash "$GUARD" --home "$H" --command "cat $H/.env" --cwd "$WT" --claude >/dev/null 2>"$TMP_ROOT/err" && RC=0 || RC=$?
  expect_code 2 "$RC" "--command mode must judge the command"
  pass "reads the PreToolUse payload or --command and renders the Claude and Grok deny shapes"
}

test_protects_the_homes_related_to_the_worker_home() {
  local parent="$TMP_ROOT/parent" sibling="$TMP_ROOT/sibling"
  mkdir -p "$parent/config" "$parent/data" "$sibling/config"
  printf 'PROD=1\n' > "$parent/config/cieu-producao-banco-api.env"
  printf 'R2=1\n' > "$sibling/config/cieu-r2-backup.env"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent" > "$H/.fm-secondmate-parent"
  expect_file_refused "$(shell_payload "cat $parent/config/cieu-producao-banco-api.env")" \
    "$parent/config/cieu-producao-banco-api.env" "the parent home's credential file"
  expect_allowed "$(shell_payload "cat $sibling/config/cieu-r2-backup.env")" "a home no record relates to the worker's"
  printf -- '- sib - A sibling second mate. (home: %s; scope: tests; projects: none; added 2026-12-09)\n' "$sibling" > "$parent/data/secondmates.md"
  expect_file_refused "$(shell_payload "cat $sibling/config/cieu-r2-backup.env")" \
    "$sibling/config/cieu-r2-backup.env" "a second mate home the parent registers"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$H" > "$parent/.fm-secondmate-parent"
  expect_file_refused "$(shell_payload "cat $parent/config/cieu-producao-banco-api.env")" \
    "$parent/config/cieu-producao-banco-api.env" "a parent chain that loops back"
  rm -f "$parent/data/secondmates.md" "$parent/.fm-secondmate-parent"
  printf 'schema=fm-secondmate-parent.v1\nroute=remote\nparent_host=box\n' > "$H/.fm-secondmate-parent"
  expect_allowed "$(shell_payload "cat $parent/config/cieu-producao-banco-api.env")" "a home whose parent is remote"
  rm -f "$H/.fm-secondmate-parent"
  pass "protects a second mate's local parent home and a home's local second mates, once each, and skips a remote parent"
}

test_the_protected_files_list_only_adds_files() {
  expect_allowed "$(shell_payload "cat $H/config/discord-channel")" "a file the name patterns leave out"
  printf '# ids the captain wants kept out of workers\nconfig/discord-*\n%s/outside/notes-*\n' "$TMP_ROOT" > "$H/config/worker-protected-files"
  mkdir -p "$TMP_ROOT/outside"
  printf 'n\n' > "$TMP_ROOT/outside/notes-private"
  expect_file_refused "$(shell_payload "cat $H/config/discord-channel")" "$H/config/discord-channel" "a listed glob"
  expect_file_refused "$(tool_payload read_file "$(jq -cn --arg p "$TMP_ROOT/outside/notes-private" '{path:$p}')")" \
    "$TMP_ROOT/outside/notes-private" "a listed absolute glob"
  expect_file_refused "$(shell_payload "cat $TMP_ROOT/outside/notes-*")" \
    "$TMP_ROOT/outside/notes-private" "a shell glob over a listed folder outside config"
  expect_allowed "$(shell_payload "cat $H/config/crew-dispatch.json")" "a file the list does not name"
  rm -f "$H/config/worker-protected-files"
  pass "config/worker-protected-files adds globs relative to the home and absolute globs, also against shell globs"
}

test_reports_when_the_guard_cannot_run() {
  local bin="$TMP_ROOT/no-node-bin" bash_bin
  bash_bin=$(command -v bash)
  mkdir -p "$bin"
  ln -sf "$(command -v dirname)" "$bin/dirname"
  printf '%s' "$(shell_payload 'ls')" | PATH="$bin" "$bash_bin" "$GUARD" --home "$H" --claude >"$TMP_ROOT/out" 2>"$TMP_ROOT/err" && RC=0 || RC=$?
  expect_code 3 "$RC" "a guard without node must report that it cannot run"
  assert_contains "$(cat "$TMP_ROOT/err")" "[worker-guard] node is not installed" "the report must name what is missing"
  pass "exits 3 with the missing requirement when node is not installed"
}

test_refuses_any_tool_that_names_a_credential_file
test_allows_names_and_ordinary_home_files
test_refuses_shell_commands_that_reach_a_credential_file
test_refuses_recursive_reads_of_a_folder_holding_credentials
test_allows_commands_that_mention_the_home_without_reaching_a_credential
test_refuses_broad_kills
test_allows_kills_of_a_saved_pid
test_judges_an_unreadable_command_on_its_text
test_reads_the_payload_and_renders_both_deny_shapes
test_protects_the_homes_related_to_the_worker_home
test_the_protected_files_list_only_adds_files
test_reports_when_the_guard_cannot_run
