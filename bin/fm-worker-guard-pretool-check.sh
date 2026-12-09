#!/usr/bin/env bash
# PreToolUse transport for the worker guard.
#
# bin/fm-worker-guard-policy.mjs owns the decision: a ship or scout worker may
# not name a Firstmate home's credential files or kill processes broadly. This
# wrapper adds the homes related to each --home (collect_related_homes below:
# a second mate's local parent and a home's local second mates), passes the
# payload to that policy, and renders its deny. It never executes, sources, or
# expands the tool call.
# bin/fm-kiro-turnend-hook.sh is the caller: it runs this for a Kiro ship or
# scout session and its sub-agent sessions, never for a supervisor session.
#
# Usage:
#   <PreToolUse JSON on stdin> | bin/fm-worker-guard-pretool-check.sh --home <dir> [--home <dir>...] [--claude]
#   bin/fm-worker-guard-pretool-check.sh --home <dir> --command '<cmd>' [--cwd <dir>] [--claude]
#
# Exit/output contract (the deny shape of bin/fm-pretool-deny-lib.sh):
#   ALLOW - exit 0 and no output; an empty or malformed payload names nothing
#           and is allowed.
#   DENY - exit 2, a Claude-shaped deny object on stderr, and a Grok-shaped
#          deny object on stdout unless --claude was supplied.
#   UNAVAILABLE - exit 3 and one `[worker-guard]` line on stderr: Node or the
#          policy is missing, or the policy gave no decision. The guard enforces
#          a boundary, so the caller refuses the tool call rather than letting
#          it through unjudged.
set -u

HOMES=()
POLICY_ARGS=()
CMD_SET=0
CLAUDE_MODE=0

usage() {
  cat <<'EOF'
Usage: fm-worker-guard-pretool-check.sh --home <dir> [--home <dir>...] [--command <cmd> [--cwd <dir>]] [--claude]

With no --command, reads a PreToolUse-style JSON payload on stdin.
Denies (exit 2) a worker tool call that names one of the homes' credential
files, or a command that kills processes broadly; exits 3 when the guard
cannot run, and 0 to allow. Each --home also protects its local parent home
and its local second mates' homes.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --home|--command|--cwd)
      [ "$#" -gt 1 ] || { echo "error: $1 requires a value" >&2; exit 2; }
      case "$1" in
        --home) HOMES+=("$2") ;;
        --command) POLICY_ARGS+=(--command "$2"); CMD_SET=1 ;;
        --cwd) POLICY_ARGS+=(--cwd "$2") ;;
      esac
      shift 2
      ;;
    --claude)
      CLAUDE_MODE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done
[ "${#HOMES[@]}" -gt 0 ] || { echo "error: --home is required" >&2; usage >&2; exit 2; }

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
POLICY="$SCRIPT_DIR/fm-worker-guard-policy.mjs"

unavailable() {  # <reason>
  printf '[worker-guard] %s\n' "$1" >&2
  exit 3
}

# shellcheck source=bin/fm-secondmate-parent-lib.sh
. "$SCRIPT_DIR/fm-secondmate-parent-lib.sh" || unavailable "bin/fm-secondmate-parent-lib.sh could not be loaded"
# shellcheck source=bin/fm-secondmate-registry-lib.sh
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh" || unavailable "bin/fm-secondmate-registry-lib.sh could not be loaded"

PROTECTED=()
protected_has() {  # <dir>
  local seen
  for seen in "${PROTECTED[@]+"${PROTECTED[@]}"}"; do
    [ "$seen" != "$1" ] || return 0
  done
  return 1
}

# Each --home and the homes related to it, each once and at most 16: a second
# mate's local parent (.fm-secondmate-parent) and a home's local second mates
# (data/secondmates.md), so a worker of any of them reaches none of their
# credential files.
collect_related_homes() {
  local queue=("${HOMES[@]}") home line
  while [ "${#queue[@]}" -gt 0 ] && [ "${#PROTECTED[@]}" -lt 16 ]; do
    home=${queue[0]}
    queue=("${queue[@]:1}")
    home=$(CDPATH='' cd -- "$home" 2>/dev/null && pwd -P) || continue
    ! protected_has "$home" || continue
    PROTECTED+=("$home")
    if fm_secondmate_parent_record_parse "$home/.fm-secondmate-parent" 2>/dev/null \
      && [ "$FM_SECONDMATE_PARENT_ROUTE" = local ]; then
      queue+=("$FM_SECONDMATE_PARENT_HOME")
    fi
    [ -f "$home/data/secondmates.md" ] || continue
    while IFS= read -r line || [ -n "$line" ]; do
      secondmate_registry_parse_line "$line" || continue
      [ "$SECONDMATE_REGISTRY_REMOTE" -eq 0 ] || continue
      queue+=("$SECONDMATE_REGISTRY_HOME")
    done < "$home/data/secondmates.md"
  done
}
collect_related_homes
[ "${#PROTECTED[@]}" -gt 0 ] || exit 0
for home in "${PROTECTED[@]}"; do
  POLICY_ARGS+=(--home "$home")
done

NODE=$(command -v node 2>/dev/null) || unavailable "node is not installed, so the worker guard cannot judge this tool call"
[ -f "$POLICY" ] || unavailable "the worker guard policy $POLICY is missing"

if [ "$CMD_SET" -eq 1 ]; then
  DECISION=$("$NODE" "$POLICY" "${POLICY_ARGS[@]}" </dev/null 2>/dev/null)
else
  DECISION=$("$NODE" "$POLICY" "${POLICY_ARGS[@]}" 2>/dev/null)
fi
RC=$?
[ "$RC" -eq 0 ] || unavailable "the worker guard policy failed with exit $RC"

case "$DECISION" in
  allow) exit 0 ;;
  deny$'\t'*$'\t'*) ;;
  *) unavailable "the worker guard policy printed no decision" ;;
esac

REASON=${DECISION#deny$'\t'}
REASON=${REASON#*$'\t'}
# shellcheck source=bin/fm-pretool-deny-lib.sh
. "$SCRIPT_DIR/fm-pretool-deny-lib.sh" || unavailable "bin/fm-pretool-deny-lib.sh could not be loaded"
fm_pretool_deny_exit "$REASON" "$(fm_pretool_render "$CLAUDE_MODE" 0 0)"
