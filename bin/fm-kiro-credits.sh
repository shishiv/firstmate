#!/usr/bin/env bash
# fm-kiro-credits.sh - keep what a kiro-cli task's Kiro sessions spent, and
# print it for the task, for each stage, and for each session.
#
# Usage:
#   fm-kiro-credits.sh record <task-id> [--close]
#   fm-kiro-credits.sh show <task-id>
#   fm-kiro-credits.sh keep <source-data-dir> <archive-dir>
#   fm-kiro-credits.sh pack <source-data-dir>
#   fm-kiro-credits.sh unpack <empty-dir>
#
# record merges every Kiro session in state/<id>.kiro-home into
# data/<id>/kiro-credits.json. A session already in the record keeps every
# sample it had and gains the new ones, and a session recorded from an earlier
# home of the task stays, so the record covers every incarnation and running
# record again changes nothing. It succeeds without writing when the task has no
# Kiro home or the home holds no session, and fails when a session it finds
# cannot be read. Its caller is bin/fm-kiro-lib.sh's fm_kiro_retire_task_home.
# An existing record that is not a JSON object is moved aside to
# kiro-credits.json.unreadable-<epoch> with a warning, and a new one is written.
# show prints the record merged with the task's live Kiro home, if it still has
# one, and writes nothing.
#
# Runs. A task id can be used again after teardown, so one record holds one
# run. Teardown records with --close, which stamps the record closed even when
# the home is gone or holds no session; a relaunch records without it, so a run
# keeps merging across its homes. A closed record that shares no session with
# what is being added belongs to an earlier run of the id: record moves it to
# the first free kiro-credits.<N>.json (N from 1) before writing the new run's
# record, and show leaves it out and names it. Kiro never reuses a session id,
# so a teardown rerun, whose sessions are already in the closed record, still
# merges. kiro-credits.json is always the latest run, the reverse of the status
# archive's numbering, because it stays the merge target while its run lives. A
# record written before runs were marked has no closed stamp and takes in the
# next run of its id.
#
# keep moves the records of a firstmate home that is about to be removed into
# the surviving home: every kiro-credits.json, kiro-credits.<N>.json, and
# kiro-credits.json.unreadable-* under <source-data-dir>/<path>/ lands in
# <archive-dir>/<path>/, where <path> is one or more task ids joined by
# /children/ (a directory starting with a dot, such as .parent-route, is not a
# task). A current record joins the archive's current record by the run rule
# above, every other file takes the first free number unless an identical copy
# is already there, so running keep again changes nothing. <archive-dir> must
# exist; a path through a symlink or a file refuses. bin/fm-teardown.sh keeps a
# retiring secondmate home's records in data/<secondmate>/children/.
# pack prints the records keep would take from <source-data-dir>, as gzip of
# one JSON line {path, record} per readable record, in base64, and ends with a
# line "records <count>". unpack reads that from stdin into the empty directory
# <empty-dir> and refuses a stream whose count does not match, a path that is
# not a record path, or a record that is not a JSON object.
# bin/fm-remote-secondmate-control.sh's credits verb packs a remote secondmate's
# records, and bin/fm-teardown.sh unpacks and keeps them before the remote home
# is retired.
#
# Exit status: 0 when recorded, when there was nothing to record, or when
# printed; 2 for bad usage, an unsafe task id included; 1 for any other
# failure, such as a session that cannot be read, a record that cannot be
# written, nothing to show, or a pack that is cut short.
#
# Source: Kiro CLI V3's own records, as docs/verification/runtime-backends.md
# "Kiro credits per session" observed them for each kiro-cli version. Each
# session is <KIRO_HOME>/sessions/<workspace-hash>/<session>/. Its samples are
# the messages.jsonl records of payload type session_metadata and key
# creditSplit, each the session's running {main, delegated, auxiliary} at its
# timestamp, and its parent and agent come from session.json. A sub-agent's
# session.json names its parent's model, so its model is the one
# <KIRO_HOME>/logs/*/kiro.log names when Kiro starts it
# (invoke_subagent.session_opened and invoke_subagent.starting, joined by
# requestId and subagentId). On every version that record covers, the sum over
# sessions counts each credit once.
#
# Stages come from the task's status lines (state/<id>.status). Each line whose
# [at=<epoch>] stamp bin/fm-classify-lib.sh reads starts a stage that lasts
# until the next stamped line, and what was spent before the first one is a
# stage of its own. What a session spent since its previous sample counts in
# the stage that holds the sample's timestamp, so a sub-agent's spend lands in
# the stage it was spent in, and the model request that writes a status line
# can count on either side of that line. A line without a readable stamp is no
# boundary: the record keeps it and show counts it.
#
# Record schema (this header is its one owner). One JSON object:
#   task         the task id
#   stages[]     {at, line} for every stamped status line any record run saw,
#                by time and then by the order they were written
#   unstamped[]  status lines with no readable [at=] stamp
#   sessions[]   one object per Kiro session, oldest first:
#     session    Kiro's session id
#     parent     the session that started it, or null for a worker's own
#     agent      the agent a sub-agent session ran, or null
#     model      the model Kiro ran the session on, or null when Kiro did not
#                say
#     started    Kiro's createdAt for the session
#     ended      the timestamp of the session's last record, or session.json's
#                lastModifiedAt when none of its last five lines has one
#     samples[]  [<epoch seconds>, main, delegated, auxiliary]: the session's
#                running totals each time they changed, oldest first, rounded
#                to 4 decimals; empty when Kiro recorded no credits for it
#   closed       the epoch teardown closed the run at; absent while it lives
# A component Kiro did not report counts as 0. Credits are Kiro's own unit.
#
# Environment: FM_HOME, FM_STATE_OVERRIDE, FM_DATA_OVERRIDE.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-$FM_ROOT}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"

usage() {
  sed -n '2,/^set -u$/s/^# \{0,1\}//p' "$0"
}
fail() {
  printf 'fm-kiro-credits: %s\n' "$*" >&2
  exit 1
}

VERB=${1:-}
CLOSE=
ID=
case "$VERB:$#:${3:-}" in
  -h:*|--help:*) usage; exit 0 ;;
  record:2:|show:2:|record:3:--close)
    ID=$2
    [ "$#" -eq 2 ] || CLOSE=$(date +%s)
    fm_task_id_path_safe "$ID" || { echo "fm-kiro-credits: invalid task id: $ID" >&2; exit 2; }
    ;;
  keep:3:*|pack:2:|unpack:2:) ;;
  *) usage >&2; exit 2 ;;
esac
command -v jq >/dev/null 2>&1 || fail "jq is required to read Kiro's session records"

KIRO_HOME_DIR="$STATE/$ID.kiro-home"
RECORD="$DATA/$ID/kiro-credits.json"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-kiro-credits.XXXXXX") || fail "cannot create a temporary directory"
trap 'rm -rf -- "$WORK"' EXIT

# shellcheck disable=SC2016 # a jq program: its $names are jq variables.
JQ_DEFS='
def kiro_epoch:
  if type == "string" and length >= 19 then
    (try ((.[0:19] + "Z") | fromdateiso8601) catch null) as $s
    | if $s == null then null
      elif .[19:20] == "." then
        $s + ((("0." + (.[20:] | rtrimstr("Z"))) | tonumber?) // 0) | . * 1000 | round / 1000
      else $s end
  else null end;
def drop_repeated_totals: reduce .[] as $s ([]; if length > 0 and .[-1][1:] == $s[1:] then . else . + [$s] end);
'

status_rows() {
  local line at
  [ -f "$STATE/$ID.status" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    at=$(status_line_at_epoch "$line") || at=
    printf '%s\t%s\n' "$at" "$line"
  done < "$STATE/$ID.status"
}

# shellcheck disable=SC2016 # a jq program: its $names are jq variables.
JQ_SESSION=$JQ_DEFS'
def r4: . * 10000 | round / 10000;
($meta[0] | if type == "object" then . else {} end) as $m
| ($m.parentSessionId | if type == "string" and length > 0 then . else null end) as $parent
| {
    session: $session,
    parent: $parent,
    agent: (if $parent then ($m._meta.kiro.serverSession.agentId // null) else null end),
    model: (if $parent then null else ($m.modelId // null) end),
    started: ($m.createdAt // null),
    ended: (if $last != "" then $last else ($m.lastModifiedAt // null) end),
    samples: ([split("\n")[] | fromjson? | objects
      | select((.payload | type) == "object" and .payload.type == "session_metadata"
          and .payload.key == "creditSplit")
      | (.payload.value | if type == "object" then . else {} end) as $v
      | [(.timestamp | kiro_epoch),
         ((($v.main | numbers) // 0) | r4),
         ((($v.delegated | numbers) // 0) | r4),
         ((($v.auxiliary | numbers) // 0) | r4)]
      | select(.[0] != null)] | sort_by(.[0]) | drop_repeated_totals)
  }
'

live_sessions() {  # <file>
  local out=$1 dirs dir session last file
  : > "$out" || return 1
  [ -d "$KIRO_HOME_DIR/sessions" ] || return 0
  dirs=$(find "$KIRO_HOME_DIR/sessions" -mindepth 2 -maxdepth 2 -type d -name 'sess_*') || return 1
  while IFS= read -r dir; do
    [ -n "$dir" ] || continue
    session=${dir##*/}
    [ -r "$dir" ] && [ -x "$dir" ] || return 1
    for file in "$dir/session.json" "$dir/messages.jsonl"; do
      [ ! -e "$file" ] || [ -r "$file" ] || return 1
    done
    jq -c . "$dir/session.json" > "$WORK/meta.json" 2>/dev/null || printf '{}\n' > "$WORK/meta.json"
    last=$(tail -n 5 "$dir/messages.jsonl" 2>/dev/null \
      | jq -R -r 'fromjson? | objects | .timestamp | strings' 2>/dev/null | tail -n 1)
    { grep -F '"creditSplit"' "$dir/messages.jsonl" 2>/dev/null || true; } \
      | jq -R -s -c --arg session "$session" --arg last "$last" \
        --slurpfile meta "$WORK/meta.json" "$JQ_SESSION" >> "$out" || return 1
  done <<EOF
$dirs
EOF
}

# shellcheck disable=SC2016 # a jq program: its $names are jq variables.
JQ_SUBAGENT_MODELS='
[split("\n")[] | fromjson? | objects | select((.message | type) == "string")
  | .requestId as $req | .message as $msg
  | if ($msg | startswith("invoke_subagent.session_opened ")) then
      ($msg | ltrimstr("invoke_subagent.session_opened ") | fromjson? | objects
        | {event: "opened", key: "\($req) \(.subagentId)", session: .subagentSessionId})
    elif ($msg | startswith("invoke_subagent.starting ")) then
      ($msg | ltrimstr("invoke_subagent.starting ") | fromjson? | objects
        | {event: "starting", key: "\($req) \(.subagentId)", model: .modelId})
    else empty end]
| (map(select(.event == "starting" and (.model | type) == "string"))
    | map({key: .key, value: .model}) | from_entries) as $model
| map(select(.event == "opened" and (.session | type) == "string"))
| map({key: .session, value: ($model[.key] // null)}) | from_entries
'

# shellcheck disable=SC2016 # a jq program: its $names are jq variables.
JQ_NOW=$JQ_DEFS'
[$rows | split("\n")[] | select(length > 0)
  | index("\t") as $i
  | {at: (.[0:$i] | if length > 0 then tonumber else null end), line: .[$i + 1:]}] as $now
| ($models[0] // {}) as $model
| {
    task: $task,
    stages: [$now[] | select(.at != null)],
    unstamped: [$now[] | select(.at == null) | .line],
    sessions: [$sessions[] | if .parent != null then .model = ($model[.session] // null) else . end]
  }
'

# shellcheck disable=SC2016 # a jq program: its $names are jq variables.
JQ_SAME_RUN='
($a[0] // {} | if type == "object" then . else {} end) as $o
| ($b[0] // {} | if type == "object" then . else {} end) as $n
| ($o.closed == null) or (($n.sessions // []) | length) == 0
  or ([($o.sessions // [])[].session] as $ids | any(($n.sessions // [])[]; .session as $s | $ids | index([$s]) != null))
'

# shellcheck disable=SC2016 # a jq program: its $names are jq variables.
JQ_JOIN=$JQ_DEFS'
def dedupe_by(f): reduce .[] as $x ([]; if any(.[]; (. | f) == ($x | f)) then . else . + [$x] end);
def merge_session($a; $b):
  ($a + ($b | with_entries(select(.value != null))))
  | .samples = ((($a.samples // []) + ($b.samples // [])) | unique_by(.[0]) | drop_repeated_totals)
  | .ended = ([$a.ended, $b.ended] | map(strings) | max);
($a[0] // {} | if type == "object" then . else {} end) as $o
| ($b[0] // {} | if type == "object" then . else {} end) as $n
| ([$o.closed, $n.closed] | map(numbers)) as $closed
| {
    task: ($n.task // $o.task),
    stages: ((($o.stages // []) + ($n.stages // []))
      | dedupe_by([.at, .line]) | to_entries | sort_by([.value.at, .key]) | map(.value)),
    unstamped: ((($o.unstamped // []) + ($n.unstamped // [])) | dedupe_by(.)),
    sessions: (reduce ($n.sessions // [])[] as $s
      ((($o.sessions // []) | map({key: .session, value: .}) | from_entries);
        .[$s.session] = (if .[$s.session] then merge_session(.[$s.session]; $s) else $s end))
      | [.[]] | sort_by([(.started // "~"), .session]))
  }
| if ($closed | length) > 0 then .closed = ($closed | max)
  elif $close != "" then .closed = ($close | tonumber)
  else . end
'

now_record() {  # -> the task's live Kiro home and status lines as a record, on stdout
  status_rows > "$WORK/rows.tsv" || return 1
  live_sessions "$WORK/sessions.jsonl" || fail "cannot read the Kiro sessions in $KIRO_HOME_DIR"
  { grep -h -F 'invoke_subagent.' "$KIRO_HOME_DIR"/logs/*/kiro.log 2>/dev/null || true; } \
    | jq -R -s -c "$JQ_SUBAGENT_MODELS" > "$WORK/models.json" || return 1
  jq -n -c --arg task "$ID" --rawfile rows "$WORK/rows.tsv" \
    --slurpfile sessions "$WORK/sessions.jsonl" --slurpfile models "$WORK/models.json" "$JQ_NOW"
}

same_run() {  # <older-record-file> <newer-record-file>
  jq -n -e --slurpfile a "$1" --slurpfile b "$2" "$JQ_SAME_RUN" >/dev/null
}

load_old() {  # <move-aside|keep> <file>
  local aside
  printf 'null\n' > "$2"
  [ -e "$RECORD" ] || [ -L "$RECORD" ] || return 0
  [ -f "$RECORD" ] && [ ! -L "$RECORD" ] || fail "$RECORD is not a regular file"
  if jq -e 'type == "object"' "$RECORD" >/dev/null 2>&1; then
    cp -- "$RECORD" "$2" || fail "cannot read $RECORD"
    return 0
  fi
  if [ "$1" = move-aside ]; then
    aside="$RECORD.unreadable-$(date +%s)"
    mv -f -- "$RECORD" "$aside" || fail "cannot move the unreadable record $RECORD aside"
    echo "warning: $RECORD was not a readable credit record; it was moved to $aside and a new record was written" >&2
  else
    echo "warning: $RECORD is not a readable credit record; showing the live Kiro home only" >&2
  fi
}

first_free_run() {  # <dir> -> the first kiro-credits.<N>.json there that does not exist
  local n=1
  while [ -e "$1/kiro-credits.$n.json" ] || [ -L "$1/kiro-credits.$n.json" ]; do
    n=$((n + 1))
  done
  printf '%s\n' "$1/kiro-credits.$n.json"
}

add_run() {  # <old-record-file> <new-record-file> <close-epoch-or-empty>: write RECORD
  local tmp aside
  if [ "$(cat "$1")" != null ] && ! same_run "$1" "$2"; then
    aside=$(first_free_run "${RECORD%/*}")
    mv -- "$RECORD" "$aside" || fail "cannot move the earlier run's record $RECORD to $aside"
    echo "an earlier run's record was closed, so it was moved to $aside"
    printf 'null\n' > "$1"
  fi
  tmp=$(mktemp "${RECORD%/*}/.kiro-credits.XXXXXX") || fail "cannot write in ${RECORD%/*}"
  if ! jq -n -c --slurpfile a "$1" --slurpfile b "$2" --arg close "$3" "$JQ_JOIN" > "$tmp" \
      || ! jq -e 'type == "object"' "$tmp" >/dev/null 2>&1; then
    rm -f -- "$tmp"
    fail "could not build the credit record in $RECORD"
  fi
  if ! mv -f -- "$tmp" "$RECORD"; then
    rm -f -- "$tmp"
    fail "cannot write $RECORD"
  fi
}

do_record() {
  live_sessions "$WORK/probe.jsonl" || fail "cannot read the Kiro sessions in $KIRO_HOME_DIR"
  if [ ! -s "$WORK/probe.jsonl" ]; then
    if [ -n "$CLOSE" ] && { [ -e "$RECORD" ] || [ -L "$RECORD" ]; }; then
      load_old move-aside "$WORK/old.json"
      if [ "$(jq 'type == "object" and .closed == null' "$WORK/old.json")" = true ]; then
        printf '{}\n' > "$WORK/now.json"
        add_run "$WORK/old.json" "$WORK/now.json" "$CLOSE"
        echo "closed the run in $RECORD"
        return 0
      fi
    fi
    echo "nothing to record for $ID: no Kiro session in $KIRO_HOME_DIR"
    return 0
  fi
  load_old move-aside "$WORK/old.json"
  mkdir -p -- "${RECORD%/*}" || fail "cannot create ${RECORD%/*}"
  now_record > "$WORK/now.json" || fail "could not build the credit record for $ID"
  add_run "$WORK/old.json" "$WORK/now.json" "$CLOSE"
  echo "recorded $(jq '.sessions | length' "$RECORD") Kiro sessions of $ID in $RECORD"
}

record_path_valid() {  # <relative-directory>: one or more task ids joined by /children/
  local rest=$1 part want=id
  while :; do
    part=${rest%%/*}
    if [ "$want" = id ]; then
      fm_task_id_path_safe "$part" || return 1
      want=children
    else
      [ "$part" = children ] || return 1
      want=id
    fi
    case "$rest" in */*) rest=${rest#*/} ;; *) break ;; esac
  done
  [ "$want" = children ]
}

record_kind() {  # <file-name> -> current, run, or unreadable; fails for any other name
  case "$1" in
    kiro-credits.json) echo current ;;
    kiro-credits.json.unreadable-*) echo unreadable ;;
    kiro-credits.*.json)
      case "${1#kiro-credits.}" in
        .json|*[!0-9]*.json) return 1 ;;
      esac
      echo run
      ;;
    *) return 1 ;;
  esac
}

record_files() {  # <source-data-dir> -> "<kind>\t<relative-directory>\t<file>" for each record file, runs first
  local src=$1 file rel kind
  while IFS= read -r -d '' file; do
    rel=${file#"$src"/}
    kind=$(record_kind "${rel##*/}") || continue
    case "$rel" in */*) ;; *) continue ;; esac
    record_path_valid "${rel%/*}" || continue
    printf '%s\t%s\t%s\n' "$kind" "${rel%/*}" "$file"
  done < <(find "$src" -mindepth 2 -type f -name 'kiro-credits.*' -print0) | sort -t "$(printf '\t')" -k1,1r
}

archive_subdir() {  # <archive-dir> <relative-directory> -> its directory, made safely
  local dir=$1 rest=$2 part
  while [ -n "$rest" ]; do
    part=${rest%%/*}
    dir="$dir/$part"
    if [ -L "$dir" ] || { [ -e "$dir" ] && [ ! -d "$dir" ]; }; then
      fail "unsafe archive directory: $dir"
    fi
    mkdir -p -- "$dir" || fail "cannot create $dir"
    case "$rest" in */*) rest=${rest#*/} ;; *) rest= ;; esac
  done
  printf '%s\n' "$dir"
}

already_kept() {  # <file> <dir>: the dir already holds a credit file with these bytes
  local kept
  for kept in "$2"/kiro-credits.*; do
    [ -f "$kept" ] && [ ! -L "$kept" ] && cmp -s -- "$1" "$kept" && return 0
  done
  return 1
}

copy_new() {  # <file> <path that does not exist yet>
  local tmp
  tmp=$(mktemp "${2%/*}/.kiro-credits.XXXXXX") || fail "cannot write in ${2%/*}"
  if ! cp -- "$1" "$tmp" || ! mv -- "$tmp" "$2"; then
    rm -f -- "$tmp"
    fail "cannot write $2"
  fi
}

keep_file() {  # <kind> <file> <archive-subdir>
  local kind=$1 file=$2 dir=$3 dest n
  already_kept "$file" "$dir" && return 0
  if [ "$kind" = current ] && jq -e 'type == "object"' "$file" >/dev/null 2>&1; then
    RECORD="$dir/kiro-credits.json"
    load_old move-aside "$WORK/old.json"
    if [ "$(cat "$WORK/old.json")" = null ]; then
      copy_new "$file" "$RECORD"
    else
      add_run "$WORK/old.json" "$file" ""
    fi
    return 0
  fi
  if [ "$kind" = run ]; then
    dest=$(first_free_run "$dir")
  else
    dest="$dir/${file##*/}"
    [ "$kind" != current ] || dest="$dir/kiro-credits.json.unreadable-$(date +%s)"
    n=1
    while [ -e "$dest" ] || [ -L "$dest" ]; do
      dest="${dest%.kept-*}.kept-$n"
      n=$((n + 1))
    done
  fi
  copy_new "$file" "$dest"
}

do_keep() {  # <source-data-dir> <archive-dir>
  local src=${1%/} archive=${2%/} kind rel file dir
  [ -d "$archive" ] && [ ! -L "$archive" ] || fail "the archive directory $archive does not exist"
  [ -d "$src" ] || { echo "nothing to keep: no $src"; return 0; }
  record_files "$src" > "$WORK/files.tsv" || fail "cannot list the credit records in $src"
  while IFS="$(printf '\t')" read -r kind rel file; do
    dir=$(archive_subdir "$archive" "$rel") || exit 1
    keep_file "$kind" "$file" "$dir"
  done < "$WORK/files.tsv"
  echo "kept $(wc -l < "$WORK/files.tsv" | tr -d ' ') credit files from $src in $archive"
}

base64_decode() {
  base64 --decode 2>/dev/null || base64 -D
}

do_pack() {  # <source-data-dir>
  local src=${1%/} kind rel file n=0
  : > "$WORK/pack.jsonl"
  if [ -d "$src" ]; then
    record_files "$src" > "$WORK/files.tsv" || fail "cannot list the credit records in $src"
    while IFS="$(printf '\t')" read -r kind rel file; do
      [ "$kind" != unreadable ] || continue
      jq -e 'type == "object"' "$file" >/dev/null 2>&1 || continue
      jq -c --arg path "$rel/${file##*/}" '{path: $path, record: .}' "$file" >> "$WORK/pack.jsonl" \
        || fail "cannot read $file"
      n=$((n + 1))
    done < "$WORK/files.tsv"
  fi
  gzip -c "$WORK/pack.jsonl" | base64 || fail "cannot pack the credit records in $src"
  printf 'records %s\n' "$n"
}

do_unpack() {  # <empty-dir>
  local dir=${1%/} last count line path kind
  [ -d "$dir" ] && [ ! -L "$dir" ] && [ -z "$(ls -A -- "$dir")" ] || fail "$dir is not an empty directory"
  cat > "$WORK/pack.in" || fail "cannot read the pack"
  last=$(tail -n 1 "$WORK/pack.in")
  case "$last" in
    'records '[0-9]*) count=${last#records } ;;
    *) fail "the pack of credit records is cut short" ;;
  esac
  case "$count" in *[!0-9]*) fail "the pack of credit records is cut short" ;; esac
  sed '$d' "$WORK/pack.in" | base64_decode | gzip -dc > "$WORK/pack.jsonl" 2>/dev/null \
    || fail "the pack of credit records cannot be decoded"
  [ "$(wc -l < "$WORK/pack.jsonl" | tr -d ' ')" = "$count" ] \
    || fail "the pack of credit records holds $(wc -l < "$WORK/pack.jsonl" | tr -d ' ') records, not $count"
  while IFS= read -r line; do
    path=$(printf '%s\n' "$line" | jq -r '.path | strings') || fail "a packed record has no path"
    case "$path" in */*) ;; *) fail "a packed record has an unsafe path: $path" ;; esac
    if ! kind=$(record_kind "${path##*/}") || [ "$kind" = unreadable ] || ! record_path_valid "${path%/*}"; then
      fail "a packed record has an unsafe path: $path"
    fi
    [ ! -e "$dir/$path" ] || fail "the pack holds $path twice"
    archive_subdir "$dir" "${path%/*}" >/dev/null
    printf '%s\n' "$line" | jq -e -c '.record | if type == "object" then . else error end' > "$dir/$path" 2>/dev/null \
      || fail "the packed record $path is not a JSON object"
  done < "$WORK/pack.jsonl"
  echo "unpacked $count credit records into $dir"
}

# shellcheck disable=SC2016 # a jq program: its $names are jq variables.
JQ_SHOW=$JQ_DEFS'
def f2: ((. * 100) | round) as $c | ($c / 100 | floor) as $i | ($c - $i * 100) as $f
  | "\($i).\(if $f < 10 then "0" else "" end)\($f)";
def lpad($n): tostring | if length < $n then (" " * ($n - length)) + . else . end;
def rpad($n): tostring | if length < $n then . + (" " * ($n - length)) else . end;
def when: if . == null then "?" else floor | strflocaltime("%Y-%m-%d %H:%M") end;
def total: if length == 0 then null else .[-1][1:] end;
def plural($n; $word): "\($n) \($word)\(if $n == 1 then "" else "s" end)";
. as $r
| ($r.sessions // []) as $sessions
| ($r.stages // []) as $b
| ([$sessions[] | .samples as $s | range(0; $s | length) as $i
    | $s[$i] as $c | (if $i == 0 then [0, 0, 0, 0] else $s[$i - 1] end) as $p
    | [$c[0], $c[1] - $p[1], $c[2] - $p[2], $c[3] - $p[3]]] | sort_by(.[0])) as $inc
| (reduce $inc[] as $x ({i: -1, acc: {}};
    until((.i + 1) >= ($b | length) or $b[.i + 1].at > $x[0]; .i += 1)
    | .acc[.i | tostring] = ((.acc[.i | tostring] // [0, 0, 0]) as $o
        | [$o[0] + $x[1], $o[1] + $x[2], $o[2] + $x[3]])) | .acc) as $by
| ([$sessions[] | .samples | total | select(. != null)]
    | reduce .[] as $t ([0, 0, 0]; [.[0] + $t[0], .[1] + $t[1], .[2] + $t[2]])) as $sum
| ([$sessions[] | (.started | kiro_epoch), (.samples[0][0] // empty)] | map(numbers) | min) as $first
| ([$sessions[] | (.ended | kiro_epoch), (.samples[-1][0] // empty)] | map(numbers) | max) as $last
| ([$sessions[] | select(.parent != null)] | length) as $subs
| ([$sessions[] | select((.samples | length) == 0)] | length) as $unknown
| "\($r.task): \($sum | add | f2) Kiro credits (main \($sum[0] | f2), delegated \($sum[1] | f2), auxiliary \($sum[2] | f2)) in \(plural($sessions | length; "session"))\(if $subs > 0 then ", \($subs) of them sub-agents" else "" end)",
  (if $unknown > 0 then "\(plural($unknown; "session")) without a credit record from Kiro" else empty end),
  (if ($r.unstamped // [] | length) > 0 then "\(plural($r.unstamped | length; "status line")) without an [at=] time, not used as stage boundaries" else empty end),
  "",
  "\("start (\(now | strflocaltime("%Z")))" | rpad(18))\("minutes" | lpad(7))\("credits" | lpad(11))\("main" | lpad(11))\("delegated" | lpad(11))\("auxiliary" | lpad(11))  status line",
  ([range(-1; $b | length)] | map(
      . as $i
      | ($by[$i | tostring] // [0, 0, 0]) as $c
      | (if $i < 0 then $first else $b[$i].at end) as $start
      | (if $i + 1 < ($b | length) then $b[$i + 1].at else $last end) as $end
      | select($i >= 0 or ($c | add) != 0)
      | "\($start | when | rpad(18))\(if $start == null or $end == null then "?" else ([($end - $start) / 60, 0] | max | round) end | lpad(7))\($c | add | f2 | lpad(11))\($c[0] | f2 | lpad(11))\($c[1] | f2 | lpad(11))\($c[2] | f2 | lpad(11))  \(if $i < 0 then "(before the first status line)" else $b[$i].line end)")
    | .[]),
  "",
  "\("started" | rpad(18))\("ended" | rpad(18))\("credits" | lpad(11))  \("model" | rpad(20))\("session" | rpad(44))\("parent" | rpad(15))agent",
  ($sessions[] | (.samples | total) as $t
    | "\(.started | kiro_epoch | when | rpad(18))\(.ended | kiro_epoch | when | rpad(18))\(if $t == null then "unknown" else ($t | add | f2) end | lpad(11))  \((.model // "?") | rpad(20))\(.session | rpad(44))\((.parent // "-") | .[0:13] | rpad(15))\(.agent // "-")")
'

do_show() {
  local earlier file
  load_old keep "$WORK/old.json"
  if [ "$(cat "$WORK/old.json")" = null ] && [ ! -d "$KIRO_HOME_DIR" ]; then
    fail "no Kiro credits recorded for $ID (no $RECORD and no $KIRO_HOME_DIR)"
  fi
  now_record > "$WORK/now.json" || fail "could not read the credit record for $ID"
  earlier=
  if [ "$(cat "$WORK/old.json")" != null ] && ! same_run "$WORK/old.json" "$WORK/now.json"; then
    earlier=$RECORD
    printf 'null\n' > "$WORK/old.json"
  fi
  jq -n -c --slurpfile a "$WORK/old.json" --slurpfile b "$WORK/now.json" --arg close "" "$JQ_JOIN" \
    > "$WORK/merged.json" || fail "could not read the credit record for $ID"
  [ "$(jq '.sessions | length' "$WORK/merged.json")" -gt 0 ] \
    || fail "no Kiro session recorded for $ID"
  jq -r "$JQ_SHOW" "$WORK/merged.json"
  for file in "$earlier" "$DATA/$ID"/kiro-credits.*.json; do
    if [ -z "$file" ] || [ ! -f "$file" ] || ! record_kind "${file##*/}" >/dev/null; then
      continue
    fi
    printf 'an earlier run of %s, not counted here: %s\n' "$ID" "$file"
  done
}

case "$VERB" in
  record) do_record ;;
  show) do_show ;;
  keep) do_keep "$2" "$3" ;;
  pack) do_pack "$2" ;;
  unpack) do_unpack "$2" ;;
esac
