#!/usr/bin/env bash
# fm-primary-doorbell.sh - the watcher arm owner for a doorbell primary.
#
# A Kiro V3 primary has no hook that can hold or continue a turn, so nothing
# inside the harness can own watcher continuity the way the Claude Stop hook,
# the Cursor stop park, or the Pi, omp, and OpenCode extensions do
# (docs/watcher-continuity.md "Ownership"). This script is that owner for the
# primary published in state/.primary-endpoint: one detached process per home
# that keeps exactly one bin/fm-watch-arm.sh cycle running, starts the handling
# successor BEFORE it announces a close, and is the only component that types
# the primary doorbell. The model never arms a watcher on this path.
#
# Per actionable close, in order (the Option B ordering of watcher-continuity):
#   1. start the successor arm with FM_WATCH_PREDECESSOR_ARM_PID=<closed arm>,
#      so the next cycle is a handling successor and never re-announces the
#      downtime the close would otherwise leave behind;
#   2. wait for its status line, and confirm the handling handoff with
#      `bin/fm-watch-arm.sh --handling-delivered <generation> --watcher-pid <pid>`
#      when it names a recovery generation, retrying once; a handoff that
#      still fails while the successor's watcher is gone counts as a failed
#      start (below), and one refused against a live successor still rings;
#   3. ring the doorbell once. Every poll also wants one ring for a newest
#      queued row that no ring covered yet, because a row can be queued without
#      a close of its own. A ring refused because the pane is busy or its
#      composer holds text is retried on every poll for as long as main has
#      something left to present - a queued main row or an unacknowledged
#      recovery episode - and dropped as soon as it has none (the primary
#      handled it inside its own turn). Every ring reloads the endpoint
#      record, so a republished pane is followed.
# A ring the pane keeps refusing while main is idle is a delivery outage, not
# a wait: the first such refusal opens state/.primary-doorbell-refused (epoch,
# cause, a short capture of the pane), `ensure` names it instead of a bare
# "running", and once it has lasted FM_PRIMARY_DOORBELL_REFUSED_NOTIFY seconds
# the owner raises one desktop notification (notify-send, when present) per
# episode, because the person may have left text in the composer that no ring
# may type over. Refusals between main's own `ensure --turn start` and
# `--turn end` do not count, and a turn end restarts the clock. A delivered or
# dropped ring removes the record.
# A cycle that fails to start never withholds a pending ring, and is retried
# with bounded exponential backoff; when the first failure has been followed by
# FM_PRIMARY_DOORBELL_RETRY_LIMIT failed retries, the owner records
# state/.primary-doorbell-failed, rings one continuity-failure line, and exits.
# `ensure` refuses to restart within FM_PRIMARY_DOORBELL_FAILURE_COOLDOWN
# seconds of that record, so a persistent failure rings at most once per
# cooldown instead of looping; the next verified cycle removes the record.
#
# The owner serves exactly the session the endpoint record names and exits when
# the fleet lock moves to another pid, that pid dies or changes identity, the
# away flag state/.afk appears (the away daemon owns supervision then), or the
# home no longer needs supervision after a close. On every exit it stops its own
# arm child (TERM, then KILL after five seconds), so the next owner or the away
# daemon starts from a published downtime rather than a second live owner.
#
# Usage:
#   fm-primary-doorbell.sh ensure [--turn start|end [--session <id>]]
#                                   idempotently start the owner; prints one line
#                                   (--turn records main's turn boundary and
#                                   session first; the Kiro hooks pass both, and
#                                   a turn end's --session queues a turn-limit
#                                   check):
#     doorbell-owner: started pid=<N>        exit 0
#     doorbell-owner: running pid=<N>        exit 0
#     doorbell-owner: running pid=<N> - ring refused for <S>s since <HH:MM> (<cause>)
#                                            exit 0 (an open ring-refusal episode)
#     doorbell-owner: not needed             exit 0 (no supervision need)
#     doorbell-owner: away mode              exit 0 (state/.afk exists)
#     doorbell-owner: unavailable - <why>    exit 3 (no loadable endpoint)
#     doorbell-owner: cooling down - <why>   exit 4 (recent continuity failure)
#     doorbell-owner: FAILED - <why>         exit 1
#   fm-primary-doorbell.sh run      the owner loop (started by ensure, detached)
#
# SUPERVISION HOST. When the home runs the host (fm_supervision_host_enabled:
# config/supervision-host and no config/supervision-host-off, read at every
# cycle), each cycle runs `bin/fm-supervision-host.sh park` in the arm's
# place, with FM_SUPERVISION_HOST_PRIMARY=kiro-cli and the served pid as
# FM_SUPERVISION_HOST_SERVED_PID, because this owner runs outside the primary's
# process tree and the host proves ownership through the endpoint record
# instead (docs/supervision-host.md). The host prints the arm's status line at
# once and exits only when main is needed. A host close that carries a
# "supervision-host:" line always rings, and every line of that close except
# the status line is appended to state/.primary-doorbell-note, which the
# primary's UserPromptSubmit hook attaches to the doorbell turn and then
# clears; "supervision-host stood down: ..." or a close with nothing actionable
# counts as a failed start. A running host owns delivery, so the row-only ring
# (step 3) is off while it runs; a host that dies (a status above 128, or no
# output) is a failed start whose queued main rows are rung, the failure
# direction the host design gives every wake it cannot finish.
#
# KIRO TURN LIMIT. Kiro ends a turn after a fixed number of model requests and
# records that end as stopReason max_turn_requests a few milliseconds after its
# Stop hooks finish, so the Stop hook cannot see it; only a new prompt resumes
# the session (docs/verification/runtime-backends.md "Kiro turn limit"). The
# Stop hook's `ensure --turn end --session <id>` queues one check of that
# session in state/.primary-turn-limit-pending, unless this is a secondmate
# home (its parent's watcher resumes it, bin/fm-watch.sh) or the session is a
# sub-agent's. `ensure` starts the owner for a queued check even when the home
# needs no supervision, and the owner, which never starts a watcher cycle for
# it, stays until the check resolves. Each poll in which no ring went out reads
# the newest turn boundary of the session's record under
# state/.kiro-primary-home: a turn started after the stop means someone already
# resumed it, and an end not yet recorded is waited for up to 120s. A limit
# stop rings one constant turn-limit line through the same composer check as
# the doorbell while main sits idle, retried on later polls while refused.
# A turn that ends on a network error (fm_kiro_turn_network_error) runs no
# Stop hook, so nothing queues a check for it, and .primary-turn still says
# `start`. While the owner runs, each poll in which no ring went out reads the
# session that .primary-turn names once its record has been quiet for 10s: an
# error end at or after that start rewrites .primary-turn to `end` at the time
# of the error end, so ring refusals count again, and a network error end is
# queued as a check that rings one constant network-error line the same way.
# With no supervision need the owner is not running, and such a stop waits for
# the person at the pane. When FM_KIRO_TURN_LIMIT_MAX_STOPS (default 3) such
# stops of either kind come in a row with no other turn end between them, that
# stop is not rung: the owner raises one desktop notification instead.
# state/.primary-turn-limit records each handled stop as
# `<epoch>\t<session>\t<turn>\t<resumed|escalated>`, and the first normal end
# after one as `normal`. In away
# mode the owner is gone, so a limit stop waits for the next injected prompt,
# which supersedes the check.
#
# Called by bin/fm-kiro-turnend-hook.sh on SessionStart and on every primary
# UserPromptSubmit and Stop, and by the model only as the one repair command
# the protocol names.
#
# Records (state/): .primary-doorbell.lock (singleton, pid + pid-identity),
# .primary-doorbell-failed (continuity-failure episode: epoch and reason),
# .primary-doorbell-refused (ring-refusal episode: epoch, cause, notified,
# owner pid and identity, then the pane's last 8 rows as the owner read them),
# .primary-turn (main's last turn boundary from `ensure --turn`: start or end,
# epoch, session),
# .primary-doorbell-note (supervision-host lines for the next doorbell turn;
# the hook that attaches it prints only its newest 8 KB),
# .primary-turn-limit-pending (the queued turn-limit check: epoch, session) and
# .primary-turn-limit (its ledger; KIRO TURN LIMIT above).
#
# Tunables: FM_PRIMARY_DOORBELL_POLL (seconds between polls, default 1; a
# fraction such as 0.2 is accepted),
# FM_PRIMARY_DOORBELL_READY_TIMEOUT (seconds to wait for an arm's status line,
# default 20), FM_PRIMARY_DOORBELL_RETRY_LIMIT (default 5),
# FM_PRIMARY_DOORBELL_FAILURE_COOLDOWN (default 300),
# FM_PRIMARY_DOORBELL_REFUSED_NOTIFY (default 300), FM_GUARD_GRACE (300).
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
GRACE=${FM_GUARD_GRACE:-300}
ARM="$SCRIPT_DIR/fm-watch-arm.sh"
HOST="$SCRIPT_DIR/fm-supervision-host.sh"
NOTE="$STATE/.primary-doorbell-note"
HOST_LINE_RE='^supervision-host:'
OWNER_LOCK="$STATE/.primary-doorbell.lock"
FAILURE_RECORD="$STATE/.primary-doorbell-failed"
REFUSED_RECORD="$STATE/.primary-doorbell-refused"
TURN_RECORD="$STATE/.primary-turn"
TURN_LIMIT_PENDING="$STATE/.primary-turn-limit-pending"
TURN_LIMIT_LEDGER="$STATE/.primary-turn-limit"
TURN_LIMIT_END_MISSING_SECS=120
TURN_ERROR_QUIET_SECS=10
WAKE_RE='^(signal:|stale:|check:|heartbeat($|:))'

positive_int() {  # <value> <default>
  case "$1" in ''|*[!0-9]*|0) printf '%s' "$2" ;; *) printf '%s' "$1" ;; esac
}
case "${FM_PRIMARY_DOORBELL_POLL:-}" in
  [1-9]|[1-9][0-9]|0.[0-9]|0.[0-9][0-9]|[1-9].[0-9]) POLL=$FM_PRIMARY_DOORBELL_POLL ;;
  *) POLL=1 ;;
esac
READY_TIMEOUT=$(positive_int "${FM_PRIMARY_DOORBELL_READY_TIMEOUT:-}" 20)
RETRY_LIMIT=$(positive_int "${FM_PRIMARY_DOORBELL_RETRY_LIMIT:-}" 5)
FAILURE_COOLDOWN=$(positive_int "${FM_PRIMARY_DOORBELL_FAILURE_COOLDOWN:-}" 300)
REFUSED_NOTIFY=$(positive_int "${FM_PRIMARY_DOORBELL_REFUSED_NOTIFY:-}" 300)
TURN_LIMIT_MAX_STOPS=$(positive_int "${FM_KIRO_TURN_LIMIT_MAX_STOPS:-}" 3)

[ -d "$STATE" ] || { echo "doorbell-owner: FAILED - state directory $STATE is absent"; exit 1; }

# shellcheck source=bin/fm-primary-endpoint-lib.sh
. "$SCRIPT_DIR/fm-primary-endpoint-lib.sh"
# shellcheck source=bin/fm-supervision-lib.sh
. "$SCRIPT_DIR/fm-supervision-lib.sh"
# shellcheck source=bin/fm-supervision-engine-lib.sh
. "$SCRIPT_DIR/fm-supervision-engine-lib.sh"
# shellcheck source=bin/fm-kiro-lib.sh
. "$SCRIPT_DIR/fm-kiro-lib.sh"
KIRO_PRIMARY_HOME=$(fm_kiro_primary_home "$STATE")

# The live owner's pid, or fail. A lock whose recorded pid is dead or whose
# recorded identity no longer matches is not a live owner.
live_owner_pid() {
  local pid recorded current
  pid=$(cat "$OWNER_LOCK/pid" 2>/dev/null || true)
  fm_pid_alive "$pid" || return 1
  recorded=$(cat "$OWNER_LOCK/pid-identity" 2>/dev/null || true)
  current=$(fm_pid_identity "$pid" 2>/dev/null || true)
  [ -n "$recorded" ] && [ "$recorded" = "$current" ] || return 1
  printf '%s' "$pid"
}

# fm_lock_try_acquire reclaims a lock whose pid is dead, but treats any live pid
# as the holder. A live pid whose identity no longer matches the recorded one is
# a reused pid, so the lock is removed under the same steal mutex acquire uses,
# after re-checking inside it.
lock_names_reused_pid() {
  local pid recorded current
  pid=$(cat "$OWNER_LOCK/pid" 2>/dev/null || true)
  fm_pid_alive "$pid" || return 1
  recorded=$(cat "$OWNER_LOCK/pid-identity" 2>/dev/null || true)
  [ -n "$recorded" ] || return 1
  current=$(fm_pid_identity "$pid" 2>/dev/null || true)
  [ -n "$current" ] && [ "$current" != "$recorded" ]
}

reclaim_reused_owner_lock() {
  lock_names_reused_pid || return 0
  fm_lock_try_acquire_steal_mutex "$OWNER_LOCK.steal" || return 0
  if lock_names_reused_pid; then
    fm_lock_remove_path "$OWNER_LOCK" || true
  fi
  fm_lock_release "$OWNER_LOCK.steal"
}

# The live owner's open ring-refusal episode as "for <N>s since <HH:MM>
# (<cause>)", or fail. A record stamped by another or a dead owner is stale.
refusal_summary() {  # <live-owner-pid>
  local since cause pid identity rest
  [ -f "$REFUSED_RECORD" ] || return 1
  IFS=$'\t' read -r since cause _ pid identity rest < "$REFUSED_RECORD" 2>/dev/null || return 1
  case "$since" in ''|*[!0-9]*) return 1 ;; esac
  [ "$pid" = "$1" ] && [ "$identity" = "$(fm_pid_identity "$1" 2>/dev/null || true)" ] || return 1
  printf 'for %ss since %s (%s)' "$(( $(date +%s) - since ))" \
    "$(date -d "@$since" +%H:%M 2>/dev/null || printf '%s' "$since")" "${cause:-unknown}"
}

# The Kiro hooks report turn boundaries through `ensure --turn start|end`, so
# the owner can tell a ring refused because main is mid-turn from one refused
# while main sits idle.
record_turn() {  # <start|end> [<session> [<epoch>]]
  local tmp
  tmp=$(mktemp "$TURN_RECORD.XXXXXX") || return 0
  if ! { printf '%s\t%s\t%s\n' "$1" "${3:-$(date +%s)}" "${2:-}" > "$tmp" && mv -f "$tmp" "$TURN_RECORD"; }; then
    rm -f "$tmp"
  fi
}

# ---- Kiro turn limit (header "KIRO TURN LIMIT") ---------------------------

turn_limit_record() {  # <session>  -> the session's messages.jsonl, or fail
  local f
  for f in "$KIRO_PRIMARY_HOME"/sessions/*/"$1"/messages.jsonl; do
    [ -f "$f" ] && { printf '%s' "$f"; return 0; }
  done
  return 1
}

turn_limit_queue() {  # <session> [<stop-epoch>]
  local session=$1 meta tmp
  case "$session" in ''|*[!A-Za-z0-9._-]*) return 0 ;; esac
  [ ! -e "$FM_HOME/.fm-secondmate-home" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  for meta in "$KIRO_PRIMARY_HOME"/sessions/*/"$session"/session.json; do
    [ -f "$meta" ] || continue
    [ -z "$(jq -r '.parentSessionId // empty' "$meta" 2>/dev/null)" ] || return 0
  done
  tmp=$(mktemp "$TURN_LIMIT_PENDING.XXXXXX") || return 0
  if ! { printf '%s\t%s\n' "${2:-$(date +%s)}" "$session" > "$tmp" && mv -f "$tmp" "$TURN_LIMIT_PENDING"; }; then
    rm -f "$tmp"
  fi
}

turn_limit_pending() { [ -f "$TURN_LIMIT_PENDING" ]; }

turn_limit_settle() {  # <session> <turn> [<outcome>]
  [ -z "${3:-}" ] || printf '%s\t%s\t%s\t%s\n' "$(date +%s)" "$1" "$2" "$3" >> "$TURN_LIMIT_LEDGER" 2>/dev/null || true
  rm -f "$TURN_LIMIT_PENDING" 2>/dev/null || true
}

turn_limit_alarm() {  # <what the stop was, as in "stopped <what>">
  command -v notify-send >/dev/null 2>&1 || return 0
  ( timeout 10 notify-send --urgency=critical --app-name=Firstmate \
      "Firstmate: the main session stopped $1" \
      "It stopped $1 $TURN_LIMIT_MAX_STOPS times in a row without finishing a turn, so it was not resumed again. Check what it is doing and continue it by hand." ) \
    </dev/null >/dev/null 2>&1 &
}

# One step of the queued check; a refused ring leaves it queued.
turn_limit_poll() {
  local stop_at session record btype turn_id stop at streak what ring
  turn_limit_pending || return 0
  IFS=$'\t' read -r stop_at session < "$TURN_LIMIT_PENDING" 2>/dev/null || stop_at=
  case "$stop_at:$session" in
    *[!0-9]*:*|:*|*:|*:*[!A-Za-z0-9._-]*) turn_limit_settle - -; return 0 ;;
  esac
  btype='' turn_id='' stop='' at=0
  if record=$(turn_limit_record "$session"); then
    IFS=$'\t' read -r btype turn_id stop at <<EOF
$(fm_kiro_last_turn_boundary "$record")
EOF
  fi
  case "$at" in ''|*[!0-9]*) at=0 ;; esac
  if [ "$btype" = turn_start ] && [ "$at" -ge "$stop_at" ]; then
    turn_limit_settle "$session" -
    return 0
  fi
  if [ "$btype" != turn_end ] || [ "$at" -lt "$stop_at" ]; then
    [ $(( $(date +%s) - stop_at )) -lt "$TURN_LIMIT_END_MISSING_SECS" ] || turn_limit_settle "$session" -
    return 0
  fi
  case "$turn_id" in ''|-|*[!A-Za-z0-9._-]*) turn_limit_settle "$session" -; return 0 ;; esac
  if awk -F '\t' -v t="$turn_id" '$3 == t { f = 1 } END { exit !f }' "$TURN_LIMIT_LEDGER" 2>/dev/null; then
    turn_limit_settle "$session" -
    return 0
  fi
  what='' ring=''
  case "$stop" in
    max_turn_requests) what="at Kiro's turn limit" ring=turn-limit ;;
    error) ! fm_kiro_turn_network_error "$record" "$turn_id" || what="on a Kiro network error" ring=network-error ;;
  esac
  # A normal end is recorded only after a resumable stop, which keeps the
  # ledger one row per such stop plus one per streak it breaks.
  if [ -z "$what" ]; then
    if [ "$(tail -n 1 "$TURN_LIMIT_LEDGER" 2>/dev/null | cut -f4)" = normal ] || [ ! -s "$TURN_LIMIT_LEDGER" ]; then
      turn_limit_settle "$session" -
    else
      turn_limit_settle "$session" "$turn_id" normal
    fi
    return 0
  fi
  streak=$(awk -F '\t' '{ n = ($4 == "resumed") ? n + 1 : 0 } END { print n + 1 }' "$TURN_LIMIT_LEDGER" 2>/dev/null) || streak=1
  if [ "$streak" -ge "$TURN_LIMIT_MAX_STOPS" ]; then
    turn_limit_alarm "$what"
    turn_limit_settle "$session" "$turn_id" escalated
    return 0
  fi
  turn_idle_since >/dev/null || return 0
  fm_primary_endpoint_ring_kiro "$STATE" "$FM_ROOT" "$FM_HOME" "$ring" || return 0
  turn_limit_settle "$session" "$turn_id" resumed
}

# A turn that ends on an error runs no Stop hook, so .primary-turn still says
# `start`. Once main's session record has been quiet for TURN_ERROR_QUIET_SECS
# and its last boundary is an error end at or after that start, the record wins:
# .primary-turn becomes `end` at that time, and a network error is queued as a
# turn-limit check, which rings it.
TURN_ERROR_READ=
turn_error_poll() {
  local state start session record mtime btype turn_id stop at now_state
  [ ! -e "$FM_HOME/.fm-secondmate-home" ] || return 0
  ! turn_limit_pending || return 0
  IFS=$'\t' read -r state start session < "$TURN_RECORD" 2>/dev/null || return 0
  [ "$state" = start ] || return 0
  case "$start:$session" in *[!0-9]*:*|:*|*:|*:*[!A-Za-z0-9._-]*) return 0 ;; esac
  record=$(turn_limit_record "$session") || return 0
  mtime=$(fm_path_mtime "$record" 2>/dev/null) || return 0
  [ "$mtime" != "$TURN_ERROR_READ" ] || return 0
  [ "$(fm_path_age "$record" 2>/dev/null || echo 0)" -ge "$TURN_ERROR_QUIET_SECS" ] || return 0
  TURN_ERROR_READ=$mtime
  IFS=$'\t' read -r btype turn_id stop at <<EOF
$(fm_kiro_last_turn_boundary "$record")
EOF
  case "$at" in ''|*[!0-9]*) return 0 ;; esac
  [ "$btype" = turn_end ] && [ "$stop" = error ] && [ "$at" -ge "$start" ] || return 0
  # A prompt submitted since the read owns the turn record.
  IFS= read -r now_state < "$TURN_RECORD" 2>/dev/null || return 0
  [ "$now_state" = "$state"$'\t'"$start"$'\t'"$session" ] || return 0
  record_turn end "$session" "$at"
  ! fm_kiro_turn_network_error "$record" "$turn_id" || turn_limit_queue "$session" "$start"
}

failure_cooling_down() {
  local at now
  [ -f "$FAILURE_RECORD" ] || return 1
  IFS= read -r at < "$FAILURE_RECORD" 2>/dev/null || return 1
  at=${at%%[!0-9]*}
  [ -n "$at" ] || return 1
  now=$(date +%s)
  [ $((now - at)) -lt "$FAILURE_COOLDOWN" ]
}

cmd_ensure() {
  local pid i refused session
  case "${1:-}" in
    --turn)
      session=
      if [ "${3:-}" = --session ]; then
        case "${4:-}" in ''|*[!A-Za-z0-9._-]*) ;; *) session=$4 ;; esac
      fi
      case "${2:-}" in start|end) record_turn "$2" "$session" ;; esac
      [ "${2:-}" != end ] || [ -z "$session" ] || turn_limit_queue "$session"
      ;;
  esac
  if [ -e "$STATE/.afk" ]; then echo "doorbell-owner: away mode"; return 0; fi
  if ! fm_supervision_needed "$STATE" "$GRACE" && ! turn_limit_pending; then
    echo "doorbell-owner: not needed"
    return 0
  fi
  if ! fm_primary_endpoint_load "$STATE" "$FM_ROOT" "$FM_HOME"; then
    echo "doorbell-owner: unavailable - state/.primary-endpoint does not name this home's live lock-owning primary"
    return 3
  fi
  if pid=$(live_owner_pid); then
    if refused=$(refusal_summary "$pid"); then
      echo "doorbell-owner: running pid=$pid - ring refused $refused"
    else
      echo "doorbell-owner: running pid=$pid"
    fi
    return 0
  fi
  if failure_cooling_down; then
    echo "doorbell-owner: cooling down - a continuity failure is recorded in $FAILURE_RECORD"
    return 4
  fi
  command -v setsid >/dev/null 2>&1 || { echo "doorbell-owner: FAILED - setsid is unavailable"; return 1; }
  setsid --fork "$SCRIPT_DIR/fm-primary-doorbell.sh" run </dev/null >/dev/null 2>&1 \
    || { echo "doorbell-owner: FAILED - the owner could not be detached"; return 1; }
  i=0
  while [ "$i" -lt 50 ]; do
    if pid=$(live_owner_pid); then echo "doorbell-owner: started pid=$pid"; return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  echo "doorbell-owner: FAILED - the owner did not take its lock within 5s"
  return 1
}

# ---- owner loop --------------------------------------------------------------

SERVED_PID=
SERVED_IDENTITY=
CHILD=
CHILD_OUT=
PREDECESSOR=
HANDOFF_PENDING=0
RING_WANTED=0
RING_FORCED=0
CHILD_MODE=arm
RUNG_SEQ=0
RING_KIND=wake
STOP_AFTER_RING=0
FAILURES=0

# Stop the current arm child: TERM, a five-second bound, then KILL, so the lock
# is never released while this owner's arm still runs. A watcher the arm
# started keeps its own singleton lock and is attached to by the next arm.
stop_child() {
  local i=0
  if [ -n "$CHILD" ] && fm_pid_alive "$CHILD"; then
    kill -TERM "$CHILD" 2>/dev/null || true
    while [ "$i" -lt 50 ] && fm_pid_alive "$CHILD"; do sleep 0.1; i=$((i + 1)); done
    fm_pid_alive "$CHILD" && kill -KILL "$CHILD" 2>/dev/null
  fi
  [ -z "$CHILD" ] || wait "$CHILD" 2>/dev/null || true
  [ -z "$CHILD_OUT" ] || rm -f "$CHILD_OUT" 2>/dev/null || true
  CHILD=
  CHILD_OUT=
}

owner_cleanup() {
  trap - EXIT HUP INT TERM
  stop_child
  rm -f "$REFUSED_RECORD" 2>/dev/null || true
  fm_lock_release "$OWNER_LOCK" 2>/dev/null || true
}

# Cheap every-poll check that the served session still owns the home.
still_serving() {
  [ "$(cat "$STATE/.lock" 2>/dev/null || true)" = "$SERVED_PID" ] || return 1
  [ "$(fm_pid_identity "$SERVED_PID" 2>/dev/null || true)" = "$SERVED_IDENTITY" ] || return 1
  [ ! -e "$STATE/.afk" ]
}

# Main still has something to present: a queued row main can claim, or a
# recovery episode nobody acknowledged. An unreadable marker counts as pending.
main_pending() {
  local count
  count=$(fm_wake_actor_pending_count main)
  [ "$count" -gt 0 ] && return 0
  fm_recovery_marker_snapshot "$STATE/.watcher-down" || return 0
  case "$FM_RECOVERY_MARKER_TOKEN" in pending:*|announced:*) return 0 ;; esac
  return 1
}

# The newest queued sequence, or nothing for an empty or unreadable queue.
newest_queue_seq() {
  local seq
  [ -s "$STATE/.wake-queue" ] || return 1
  seq=$(tail -n 1 -- "$STATE/.wake-queue" 2>/dev/null | cut -f2)
  case "$seq" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' "$seq"
}

# A row can reach the queue without its own close, for example a result a
# running watcher republishes after surfacing it once, so every poll also wants
# one ring for a newest row no ring or drop has covered yet. A row younger than
# two seconds, or one whose watcher already printed its close, is left to that
# close, so the successor still starts before the ring.
want_ring_for_new_rows() {
  local line at seq
  [ -s "$STATE/.wake-queue" ] || return 0
  line=$(tail -n 1 -- "$STATE/.wake-queue" 2>/dev/null) || return 0
  at=$(printf '%s' "$line" | cut -f1)
  seq=$(printf '%s' "$line" | cut -f2)
  case "$at:$seq" in *[!0-9:]*|:*|*:) return 0 ;; esac
  [ "$seq" -gt "$RUNG_SEQ" ] || return 0
  [ $(( $(date +%s) - at )) -ge 2 ] || return 0
  # A running host owns delivery: it may still be offering this row to its
  # engine, and it exits with the close whenever main is needed.
  if [ "$CHILD_MODE" = host ] && [ -n "$CHILD" ]; then return 0; fi
  if [ -n "$CHILD" ] && grep -qE "$WAKE_RE" "$CHILD_OUT" 2>/dev/null; then return 0; fi
  RING_WANTED=1
}

ring_if_pending() {
  local seq
  seq=$(newest_queue_seq) || seq=$RUNG_SEQ
  if [ "$STOP_AFTER_RING" -eq 0 ] && [ "$RING_FORCED" -eq 0 ] && ! main_pending; then
    RING_WANTED=0
    RUNG_SEQ=$seq
    refusal_clear
    return 0
  fi
  if ! fm_primary_endpoint_ring_kiro "$STATE" "$FM_ROOT" "$FM_HOME" "$RING_KIND"; then
    refusal_track "${FM_PRIMARY_ENDPOINT_RING_REFUSAL:-unknown}"
    return 1
  fi
  refusal_clear
  RING_WANTED=0
  RING_FORCED=0
  RUNG_SEQ=$seq
}

# ---- ring-refusal episode ---------------------------------------------------
# One episode per run of refused rings while main is not mid-turn. The start is
# kept in memory and the record is rewritten only when the episode opens, its
# cause changes, or it is announced, never on every poll.
REFUSED_SINCE=
REFUSED_CAUSE=
REFUSED_NOTIFIED=0

# Epoch of main's last turn end (0 when no hook has reported one), or fail
# while a turn is running.
turn_idle_since() {
  local state at
  IFS=$'\t' read -r state at _ < "$TURN_RECORD" 2>/dev/null || { printf '0'; return 0; }
  case "$state:$at" in
    start:*) return 1 ;;
    end:*[!0-9]*|end:) printf '0' ;;
    end:*) printf '%s' "$at" ;;
    *) printf '0' ;;
  esac
}

refusal_write() {
  local tmp
  tmp=$(mktemp "$REFUSED_RECORD.XXXXXX") || return 0
  if ! {
    # Stamped with this owner's lock identity, so ensure never reports a dead
    # owner's episode.
    printf '%s\t%s\t%s\t%s\t%s\n' "$REFUSED_SINCE" "$REFUSED_CAUSE" "$REFUSED_NOTIFIED" \
      "$(cat "$OWNER_LOCK/pid" 2>/dev/null)" "$(cat "$OWNER_LOCK/pid-identity" 2>/dev/null)"
    # The bottom of the pane as the owner saw it, so the trigger can be named.
    fm_backend_capture "$FM_PRIMARY_ENDPOINT_BACKEND" "$FM_PRIMARY_ENDPOINT_TARGET" 8 2>/dev/null \
      | fm_composer_strip_ansi 2>/dev/null | tail -n 8 | cut -c1-200
  } > "$tmp" 2>/dev/null || ! mv -f "$tmp" "$REFUSED_RECORD" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null
  fi
}

# Tell the person once per episode, outside the pane nothing can type into.
# Bounded and detached, so a missing session bus never stalls the poll loop.
refusal_alarm() {
  local summary
  summary="Since $(date -d "@$REFUSED_SINCE" +%H:%M 2>/dev/null), a Firstmate notification has been waiting and the main session's input box could not be rung ($REFUSED_CAUSE). Send or clear what is typed there."
  command -v notify-send >/dev/null 2>&1 || return 0
  ( timeout 10 notify-send --urgency=critical --app-name=Firstmate \
      "Firstmate: the main session is not being rung" "$summary" ) </dev/null >/dev/null 2>&1 &
}

refusal_track() {  # <cause>
  local now idle changed=0
  now=$(date +%s)
  if ! idle=$(turn_idle_since); then
    refusal_clear
    return 0
  fi
  if [ -z "$REFUSED_SINCE" ]; then
    REFUSED_SINCE=$now; REFUSED_NOTIFIED=0; changed=1
  elif [ "$idle" -gt "$REFUSED_SINCE" ]; then
    REFUSED_SINCE=$idle; REFUSED_NOTIFIED=0; changed=1
  fi
  [ "$1" = "$REFUSED_CAUSE" ] || { REFUSED_CAUSE=$1; changed=1; }
  if [ "$REFUSED_NOTIFIED" -eq 0 ] && [ $((now - REFUSED_SINCE)) -ge "$REFUSED_NOTIFY" ]; then
    REFUSED_NOTIFIED=1; changed=1
    refusal_alarm
  fi
  [ "$changed" -eq 0 ] && [ -f "$REFUSED_RECORD" ] || refusal_write
}

refusal_clear() {
  [ -z "$REFUSED_SINCE" ] && [ ! -e "$REFUSED_RECORD" ] && return 0
  REFUSED_SINCE=; REFUSED_CAUSE=; REFUSED_NOTIFIED=0
  rm -f "$REFUSED_RECORD" 2>/dev/null || true
}

start_arm() {  # <predecessor-arm-pid>
  CHILD_OUT=$(mktemp "$STATE/.primary-doorbell-arm.XXXXXX") || return 1
  CHILD_MODE=arm
  ! fm_supervision_host_enabled "$CONFIG" kiro-cli || CHILD_MODE=host
  (
    # shellcheck source=/dev/null # Operator-local Relay settings.
    [ ! -f "$CONFIG/x-mode.env" ] || . "$CONFIG/x-mode.env"
    export FM_WATCH_PREDECESSOR_ARM_PID=$1
    if [ "$CHILD_MODE" = host ]; then
      FM_SUPERVISION_HOST_PRIMARY=kiro-cli FM_SUPERVISION_HOST_SERVED_PID=$SERVED_PID exec "$HOST" park
    fi
    exec "$ARM"
  ) </dev/null >"$CHILD_OUT" 2>&1 &
  CHILD=$!
}

# Append a host close to the note the next doorbell turn attaches. The owner
# only ever appends, so a note the hook is taking by rename is never rewritten;
# the hook bounds what it prints.
append_host_note() {
  grep -vE '^watcher: (started|attached) pid=' "$CHILD_OUT" >> "$NOTE" 2>/dev/null || true
}

# Wait for the current arm's first status line. Prints started, attached,
# wake, or failed.
await_ready() {
  local deadline timeout=$READY_TIMEOUT
  # The host verifies its own first cycle before printing the arm's line.
  [ "$CHILD_MODE" != host ] || [ "$timeout" -ge 30 ] || timeout=30
  deadline=$(( $(date +%s) + timeout ))
  while :; do
    if grep -qE "$WAKE_RE|$HOST_LINE_RE" "$CHILD_OUT" 2>/dev/null; then printf 'wake'; return 0; fi
    if grep -q '^watcher: started pid=' "$CHILD_OUT" 2>/dev/null; then printf 'started'; return 0; fi
    if grep -q '^watcher: attached pid=' "$CHILD_OUT" 2>/dev/null; then printf 'attached'; return 0; fi
    if grep -q '^watcher: FAILED' "$CHILD_OUT" 2>/dev/null || ! fm_pid_alive "$CHILD"; then
      printf 'failed'
      return 0
    fi
    [ "$(date +%s)" -lt "$deadline" ] || { printf 'failed'; return 0; }
    sleep 0.1
  done
}

# Returns 1 only when the handoff was refused twice and the successor's watcher
# is gone, which is a failed start rather than a live cycle.
confirm_handoff() {
  local line generation watcher
  line=$(grep -m1 '^watcher: started pid=' "$CHILD_OUT" 2>/dev/null || true)
  case "$line" in *' recovery-generation='*) ;; *) return 0 ;; esac
  generation=${line##* recovery-generation=}
  watcher=${line#watcher: started pid=}
  watcher=${watcher%% *}
  "$ARM" --handling-delivered "$generation" --watcher-pid "$watcher" >/dev/null 2>&1 && return 0
  "$ARM" --handling-delivered "$generation" --watcher-pid "$watcher" >/dev/null 2>&1 && return 0
  fm_pid_alive "$watcher"
}

arm_failed() {  # <reason>
  local delay
  FAILURES=$((FAILURES + 1))
  # A successor that never verifies never withholds a close already seen.
  [ "$RING_WANTED" -eq 0 ] || ring_if_pending || true
  if [ "$FAILURES" -gt "$RETRY_LIMIT" ]; then
    printf '%s\t%s\n' "$(date +%s)" "$1" > "$FAILURE_RECORD" 2>/dev/null || true
    RING_KIND=failure
    RING_WANTED=1
    STOP_AFTER_RING=1
    return 0
  fi
  delay=$((1 << (FAILURES - 1)))
  [ "$delay" -le 4 ] || delay=4
  sleep "$delay"
}

owner_close() {
  local rc=0 reason failed seq
  wait "$CHILD" 2>/dev/null || rc=$?
  if [ "$CHILD_MODE" = host ] && [ "$rc" -le 128 ] \
    && grep -qE "$HOST_LINE_RE" "$CHILD_OUT" 2>/dev/null; then
    append_host_note
    PREDECESSOR=$CHILD
    HANDOFF_PENDING=1
    RING_WANTED=1
    RING_FORCED=1
    rm -f "$CHILD_OUT" 2>/dev/null || true
    CHILD=
    CHILD_OUT=
    return 0
  fi
  reason=$(grep -m1 -E "$WAKE_RE" "$CHILD_OUT" 2>/dev/null || true)
  if [ "$CHILD_MODE" = host ] && { [ "$rc" -gt 128 ] || [ ! -s "$CHILD_OUT" ]; }; then
    reason=
    RING_WANTED=1
  fi
  if [ -n "$reason" ]; then
    PREDECESSOR=$CHILD
    HANDOFF_PENDING=1
    # A close whose rows a ring already covered needs no second ring; a close
    # with no row at all (a recovery episode) is judged by main_pending.
    seq=$(newest_queue_seq) || seq=
    if [ -z "$seq" ] || [ "$seq" -gt "$RUNG_SEQ" ]; then
      RING_WANTED=1
    fi
    rm -f "$CHILD_OUT" 2>/dev/null || true
    CHILD=
    CHILD_OUT=
    return 0
  fi
  failed=$(grep -m1 -E '^(watcher: FAILED|supervision-host stood down:)' "$CHILD_OUT" 2>/dev/null || true)
  rm -f "$CHILD_OUT" 2>/dev/null || true
  CHILD=
  CHILD_OUT=
  arm_failed "${failed:-watcher arm exited $rc without an actionable reason}"
}

cmd_run() {
  local ready rang
  reclaim_reused_owner_lock
  fm_lock_try_acquire "$OWNER_LOCK" || exit 0
  trap owner_cleanup EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  fm_pid_identity "${BASHPID:-$$}" > "$OWNER_LOCK/pid-identity" 2>/dev/null || exit 1
  fm_primary_endpoint_load "$STATE" "$FM_ROOT" "$FM_HOME" || exit 0
  SERVED_PID=$FM_PRIMARY_ENDPOINT_PID
  SERVED_IDENTITY=$(fm_pid_identity "$SERVED_PID" 2>/dev/null || true)
  [ -n "$SERVED_IDENTITY" ] || exit 0

  while :; do
    still_serving || exit 0
    if [ -z "$CHILD" ] && [ "$STOP_AFTER_RING" -eq 0 ]; then
      if fm_supervision_needed "$STATE" "$GRACE"; then
        start_arm "$PREDECESSOR" || { arm_failed "could not create the arm output file"; continue; }
        PREDECESSOR=
        ready=$(await_ready)
        case "$ready" in
          started|attached|wake)
            if [ "$HANDOFF_PENDING" -eq 1 ] && ! confirm_handoff; then
              HANDOFF_PENDING=0
              stop_child
              arm_failed "the handling handoff to the successor was refused and its watcher is gone"
              continue
            fi
            HANDOFF_PENDING=0
            FAILURES=0
            rm -f "$FAILURE_RECORD" 2>/dev/null || true
            ;;
          *)
            HANDOFF_PENDING=0
            stop_child
            arm_failed "no watcher cycle confirmed within ${READY_TIMEOUT}s"
            continue
            ;;
        esac
      elif [ "$RING_WANTED" -eq 0 ] && ! turn_limit_pending; then
        exit 0
      fi
    fi
    if [ -n "$CHILD" ] && ! fm_pid_alive "$CHILD"; then
      owner_close
      continue
    fi
    [ "$STOP_AFTER_RING" -eq 1 ] || want_ring_for_new_rows
    rang=0
    if [ "$RING_WANTED" -eq 1 ] && ring_if_pending; then
      [ "$STOP_AFTER_RING" -eq 0 ] || exit 1
      rang=1
    fi
    [ "$rang" -eq 1 ] || [ "$STOP_AFTER_RING" -eq 1 ] || { turn_error_poll; turn_limit_poll; }
    sleep "$POLL"
  done
}

case "${1:-}" in
  ensure) shift; cmd_ensure "$@" ;;
  run) cmd_run ;;
  -h|--help) sed -n '2,/^set -u$/p' "$0" | sed 's/^# \{0,1\}//; $d' ;;
  *) echo "usage: fm-primary-doorbell.sh ensure|run" >&2; exit 2 ;;
esac
