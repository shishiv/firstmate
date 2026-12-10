#!/usr/bin/env bash
# The harness adapters a remote second mate may run on.
#
# Source this file; it defines a list and functions only. It is the single
# owner of that set: bin/fm-spawn.sh's parent remote gate and
# bin/fm-remote-secondmate-control.sh's host-local launch and relaunch verbs
# accept exactly these adapters, and bin/fm-remote-doctor.sh's
# at-least-one-harness check probes their executables, so adding a harness to
# remote second mates is one edit here.
#
#   FM_REMOTE_SECONDMATE_HARNESSES
#     The adapters, in the order the doctor probes and reports them.
#   fm_remote_secondmate_harness_verified <harness>
#     Succeeds for a listed adapter.
#   fm_remote_secondmate_harness_executables
#     Prints, one per line, the executable names the doctor finds by a plain
#     PATH lookup. cursor is listed above but not here: its CLI is not named
#     `cursor`, and only bin/fm-cursor-lib.sh's verified resolver may decide
#     which `cursor-agent` or `agent` executable is Cursor's, so readiness does
#     not count it.

FM_REMOTE_SECONDMATE_HARNESSES=(claude codex opencode pi pi-signed grok kimi cursor omp kiro-cli)

fm_remote_secondmate_harness_verified() { # <harness>
  local harness
  for harness in "${FM_REMOTE_SECONDMATE_HARNESSES[@]}"; do
    [ "$harness" != "${1-}" ] || return 0
  done
  return 1
}

fm_remote_secondmate_harness_executables() {
  local harness
  for harness in "${FM_REMOTE_SECONDMATE_HARNESSES[@]}"; do
    [ "$harness" = cursor ] || printf '%s\n' "$harness"
  done
}
