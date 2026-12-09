#!/usr/bin/env bash
# fm-kiro-credits.sh - keep what a kiro-cli task's Kiro sessions spent, and
# print it for the task, for each stage, and for each session.
#
# Usage:
#   fm-kiro-credits.sh record <task-id>
#   fm-kiro-credits.sh show <task-id>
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
# Exit status: 0 when recorded, when there was nothing to record, or when
# printed; 2 for bad usage, an unsafe task id included; 1 for any other
# failure, such as a session that cannot be read, a record that cannot be
# written, or nothing to show.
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

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  record|show) ;;
  *) usage >&2; exit 2 ;;
esac
[ "$#" -eq 2 ] || { usage >&2; exit 2; }
VERB=$1
ID=$2
fm_task_id_path_safe "$ID" || { echo "fm-kiro-credits: invalid task id: $ID" >&2; exit 2; }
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
JQ_MERGE=$JQ_DEFS'
def dedupe_by(f): reduce .[] as $x ([]; if any(.[]; (. | f) == ($x | f)) then . else . + [$x] end);
def merge_session($a; $b):
  ($a + ($b | with_entries(select(.value != null))))
  | .samples = ((($a.samples // []) + ($b.samples // [])) | unique_by(.[0]) | drop_repeated_totals)
  | .ended = ([$a.ended, $b.ended] | map(strings) | max);
($old[0] // {} | if type == "object" then . else {} end) as $o
| [$rows | split("\n")[] | select(length > 0)
    | index("\t") as $i
    | {at: (.[0:$i] | if length > 0 then tonumber else null end), line: .[$i + 1:]}] as $now
| ($models[0] // {}) as $model
| {
    task: $task,
    stages: ((($o.stages // []) + [$now[] | select(.at != null)])
      | dedupe_by([.at, .line]) | to_entries | sort_by([.value.at, .key]) | map(.value)),
    unstamped: ((($o.unstamped // []) + [$now[] | select(.at == null) | .line]) | dedupe_by(.)),
    sessions: (reduce ($sessions[]
        | if .parent != null then .model = ($model[.session] // null) else . end) as $s
      ((($o.sessions // []) | map({key: .session, value: .}) | from_entries);
        .[$s.session] = (if .[$s.session] then merge_session(.[$s.session]; $s) else $s end))
      | [.[]] | sort_by([(.started // "~"), .session]))
  }
'

merged_record() {  # <old-record-file>
  status_rows > "$WORK/rows.tsv" || return 1
  live_sessions "$WORK/sessions.jsonl" || fail "cannot read the Kiro sessions in $KIRO_HOME_DIR"
  { grep -h -F 'invoke_subagent.' "$KIRO_HOME_DIR"/logs/*/kiro.log 2>/dev/null || true; } \
    | jq -R -s -c "$JQ_SUBAGENT_MODELS" > "$WORK/models.json" || return 1
  jq -n -c --arg task "$ID" --rawfile rows "$WORK/rows.tsv" \
    --slurpfile old "$1" --slurpfile sessions "$WORK/sessions.jsonl" \
    --slurpfile models "$WORK/models.json" "$JQ_MERGE"
}

load_old() {  # <move-aside|keep> <file>
  local aside
  printf 'null\n' > "$2"
  [ -e "$RECORD" ] || [ -L "$RECORD" ] || return 0
  [ -f "$RECORD" ] || fail "$RECORD is not a regular file"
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

do_record() {
  local tmp
  live_sessions "$WORK/probe.jsonl" || fail "cannot read the Kiro sessions in $KIRO_HOME_DIR"
  if [ ! -s "$WORK/probe.jsonl" ]; then
    echo "nothing to record for $ID: no Kiro session in $KIRO_HOME_DIR"
    return 0
  fi
  load_old move-aside "$WORK/old.json"
  mkdir -p -- "${RECORD%/*}" || fail "cannot create ${RECORD%/*}"
  tmp=$(mktemp "${RECORD%/*}/.kiro-credits.XXXXXX") || fail "cannot write in ${RECORD%/*}"
  if ! merged_record "$WORK/old.json" > "$tmp" || ! jq -e 'type == "object"' "$tmp" >/dev/null 2>&1; then
    rm -f -- "$tmp"
    fail "could not build the credit record for $ID"
  fi
  if ! mv -f -- "$tmp" "$RECORD"; then
    rm -f -- "$tmp"
    fail "cannot write $RECORD"
  fi
  echo "recorded $(jq '.sessions | length' "$RECORD") Kiro sessions of $ID in $RECORD"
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
  load_old keep "$WORK/old.json"
  if [ "$(cat "$WORK/old.json")" = null ] && [ ! -d "$KIRO_HOME_DIR" ]; then
    fail "no Kiro credits recorded for $ID (no $RECORD and no $KIRO_HOME_DIR)"
  fi
  merged_record "$WORK/old.json" > "$WORK/merged.json" || fail "could not read the credit record for $ID"
  [ "$(jq '.sessions | length' "$WORK/merged.json")" -gt 0 ] \
    || fail "no Kiro session recorded for $ID"
  jq -r "$JQ_SHOW" "$WORK/merged.json"
}

case "$VERB" in
  record) do_record ;;
  show) do_show ;;
esac
