---
name: verify-firstmate
description: Prove a change to Firstmate's bin/ scripts, backends, or skills the way an operator runs it - the task lifecycle in a disposable lab home, then the changed tests through bin/fm-test-run.sh. Load before calling such a change done.
---

# verify-firstmate

Firstmate is a set of bash scripts and skills that supervise terminals; there is no server to launch.
The surface a change touches is the task lifecycle, so the proof drives that lifecycle for real in a lab home and reads the records it leaves.
It then runs the tests the change maps to through `bin/fm-test-run.sh`, which owns test selection; this skill never picks or repeats tests itself.
Run this from the worktree that holds the change, never from the captain's home.

## Launch

```sh
bash .agents/skills/verify-firstmate/scripts/verify.sh --out <evidence-dir>
bash .agents/skills/verify-firstmate/scripts/verify.sh --out <evidence-dir> -- --family hc
```

It exits 0 only when every step printed `PASS`.
Arguments after `--` replace the default test selection `--changed`; they go to `bin/fm-test-run.sh` unchanged.
The run builds, under a fresh `/tmp/fmvf.*` root, a marked lab home (`bin/fm-lab-home.sh`), a private herdr-core (unique `HC_SESSION`, `XDG_STATE_HOME`, `XDG_RUNTIME_DIR`), a local demo project with a bare origin, and a stand-in agent named `claude` that logs every line it is typed.
Ready means the private core answers `hc server status` and the scout's terminal exists under its label.
`--keep` leaves the scratch root for inspection.

## Doctor

Read-only checks before trusting a run:

```sh
command -v hc jq git treehouse
hc --version
herdr session list
git -C <worktree> rev-parse --short HEAD
bin/fm-test-run.sh --list --changed
```

The default Herdr session must be `running`; the run refuses to start otherwise because `bin/fm-herdr-lab.sh prepare` records it as a tripwire.
`--list --changed` prints the tests the run will select without running them; a `no changed-test mapping` refusal there fails the test step too (see Drive step 9).
The first lines of the output name the worktree sha, the hc version, the private hc session, the lab home, and the Herdr tripwire name, so a proof states what it ran against.

## Drive

`scripts/verify.sh` is the recipe; each step prints a `PASS:` or `FAIL:` line.

1. Spawn: `bin/fm-brief.sh vf1 demo --scout`, then `bin/fm-spawn.sh vf1 <demo> --scout --backend hc --harness "<stand-in> --fake"`. Asserts `backend=hc` in `state/vf1.meta`, a live terminal in the private core, and `herdr.space=fm-p-demo` on it.
2. Memory scope: the stand-in runs in `firstmate.slice/fm-worker-vf1-<spawn_gen>.scope` with `MemoryMax=2147483648`, its harness ancestry names `claude`, and `bin/fm-crew-state.sh` reads it as working.
3. Notification: the stand-in's status lines land in `state/vf1.status`; `FM_POLL=1 bin/fm-watch.sh` must print `signal: .../vf1.status`, and `bin/fm-wake-drain.sh` must present the `done` line.
4. Steer: `bin/fm-send.sh vf1 '<text>'` exits 0, writes an inbox `.msg` record, and the stand-in receives the doorbell line.
5. Cleanup: `bin/fm-captain-hold.sh complete vf1 --none`, then `bin/fm-teardown.sh vf1`; the private core must list no terminal afterwards, and systemd must have collected the worker's scope.
6. Placement on relaunch: scout `vf3` on the private core has its `herdr.space` and `herdr.tab` labels set to a stale space with `hc label`, its stand-in leaves, and `bin/fm-spawn.sh vf3 --relaunch` adopts the same terminal and puts the labels back to `fm-p-demo` and the task's own tab id. Teardown retires `vf3`.
7. Relaunch and off switch: scout `vf2` on a private tmux server gets its own scope; a relaunch records a new `spawn_gen` and a new scope, and systemd collects the old one; after `off` in `config/worker-memory-high`, the next relaunch runs in no worker scope. Teardown retires `vf2`.
8. Kill order: `scripts/kill-order.sh` runs an agent that holds 100 MB and a command that grows without bound in a worker-named scope capped at 200M, once as the launch was before (`choom -n 500`, a plain `bash -c`) and once through `bin/fm-worker-memory-scope.sh` and `bin/fm-worker-bash-env.sh`.
   Before, the kernel kills the agent; now it kills the command and the agent finishes.
9. Tests: `bin/fm-test-run.sh --changed` (or the selection after `--`), run with the caller's own XDG directories and no hc session, must exit 0.
   The step prints the runner's summary line and every failed script.
   When the runner refuses with `no changed-test mapping for source path: <path>`, the map in `bin/fm-test-run.sh` has no owner for that path.
   Name the selection yourself after `--` and report the missing mapping; the refusal is never a pass.
   A whole family can run for more than 30 minutes (`pure-contract-unit` did on 2026-11-01), so give the command a timeout that long or select scripts by path.

Mapped features (what each one proves and what this run leaves unproved) are in [`features/README.md`](features/README.md).

## Evidence

Written to `--out`: `spawn.txt`, `terminal.json`, `watch.out`, `drain.txt`, `received.txt` (what the stand-in was typed), `peek.txt`, `teardown.txt`, `scope.txt` (each worker's scope, cgroup, ancestry and crew state), `spawn-vf2.txt`, `relaunch.txt` (which relaunch path ran), `teardown-vf2.txt`, `spawn-vf3.txt`, `relaunch-vf3.txt` (the labels before and after the hc relaunch), `teardown-vf3.txt`, `kill-order.log` and `kill-order.txt` (which process the kernel killed in the full scope), `suite.txt` (full runner output).
Put the full run output in the PR.
Proof standards: every step goes through the real `bin/` entrypoint, the hc core is real, and only the agent is a stand-in.
The private core does not appear in Herdr.app, so what the app does with a changed label is not proved here.
Anything that depends on what a real harness renders or emits (composer state, native status, liveness of a named harness) is not proved here; use the live guards in `docs/verification/runtime-backends.md`.

## Cleanup

The script's EXIT trap stops only the private core (after checking `HC_SESSION` and `XDG_STATE_HOME` are still its own), tears down the lab home's helper state, runs `bin/fm-herdr-lab.sh teardown` for its tripwire, and removes the scratch root.
A teardown that finds the default Herdr session changed fails the run.
Evidence in `--out` survives.
Never touch the captain's home, `firstmate-portfolio`, terminal `t1`, or the `default` hc core.

## Isolation

Two runs side by side are safe: each has its own scratch root, hc session, and Herdr tripwire.
The run starts, stops, and deletes no Herdr session: `bin/fm-herdr-lab.sh prepare` and `teardown` only read the session list, so a task brief made without `--herdr-lab` may run this proof.
That helper (name `fm-lab-*`, never `default`) is the only Herdr call path this skill uses.
