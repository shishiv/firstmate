# hc runtime backend

hc is an experimental session-provider backend for herdr-core, the terminal core under Herdr.app.
It provides task terminals while Treehouse continues to provide git worktrees, the same split tmux uses.
herdr-core is not Herdr 1: the `herdr` backend ([`herdr-backend.md`](herdr-backend.md)) talks to the `herdr` multiplexer, and the two share no socket, id space, or CLI.
[`configuration.md`](configuration.md#runtime-backend-configbackend--fm_backend) owns shared selection and metadata semantics.
This page owns operator setup and supported limits; the adapter header in `bin/backends/hc.sh` explains implementation decisions.
[`verification/runtime-backends.md`](verification/runtime-backends.md#hc) records what was exercised against a real core.

## Setup

Prerequisites:

- Herdr Core at version 0.1.14 or later, self-identifying as `hc x.y.z`, and a core speaking protocol generation 1 (measured on `hc 0.1.13`, `hc 0.1.14`, and `hc 0.1.16`).
  Binary resolution uses an executable `FM_HC_BIN` override first, then `herdr-core` on `PATH`, then the `hc` alias.
  `hc` starts its own core on first use.
  [`bin/fm-install-hc.sh`](../bin/fm-install-hc.sh) owns installation usage and the checksum-verified release pin; updates remain operator-run.
- `jq` for JSON responses.
- The universal harness and toolchain requirements in [`configuration.md`](configuration.md#toolchain).

Select hc explicitly with local `config/backend` containing `hc`, `FM_BACKEND=hc` for one launch, or an explicit request to Firstmate.
An explicit setting always wins; with none of those set, a Firstmate running in an hc terminal also selects hc by runtime detection; see "Runtime auto-detection" below.

The core a task lands on is the one `HC_SESSION` names when the task is spawned, or hc's `default` session when it is unset.
The Herdr app shows the terminals of the session it bound at launch, `default` unless the app was started with a different `HC_SESSION`.

### Keep task terminals across a restart

This fork starts every hc task terminal with `--keep`, so a terminal lost with its core comes back as a shell at the same address and a relaunch adopts it.
Set `FM_HC_KEEP_TASKS=1` in the environment that runs `bin/fm-spawn.sh` to add upstream's lease-first retention for ship and scout tasks.
That setting is off by default and requires Herdr Core 0.1.15 or later.
If the installer pin is older, set `FM_HC_BIN` to a compatible executable.
With it, Firstmate leases the Treehouse worktree before creating the terminal, and the lease survives when the terminal processes exit.
When Herdr Core restarts, it restores a fresh shell in that worktree with the same terminal address and task labels.
The fresh shell does not resume the agent process or its conversation.
Without it, the restored shell opens in the project directory and the task record carries no `hc_keep=1`.

If a spawn fails after Firstmate sends the worker launch command, Firstmate keeps the lease even if it removes the task record.
A clean worktree can still contain unpublished commits that returning the lease would discard.
After a pre-launch failure with no task record, Firstmate tries to return the lease only if it can confirm the terminal is gone and the worktree is clean.
If a failed spawn reports a retained lease, inspect the worktree for uncommitted changes and unpublished commits.
Save any work you need and close any kept terminal for the task before returning the lease.
The [failed-dispatch regression](../tests/fm-backlog-atomicity.test.sh) covers both cases.

During teardown of a task recorded with `hc_keep=1`, Firstmate confirms the kept terminal is gone before stopping other worktree processes, recording a pending backlog close, or returning the lease.
If it cannot confirm that, teardown stops and leaves the task record and lease in place for that run, even with `--force`.
If a backlog close was already pending, reconcile the terminal before session start can replay the close and remove the task record.

## Runtime auto-detection

hc is auto-detected only on proof, never on bare `HC_TERMINAL_*` markers: hc stamps them into every process an hc terminal starts, including a tmux or Herdr 1 server started inside one, and an app-created terminal's env is deliberately identical to any other hc terminal's - the app sends `TERM_PROGRAM=herdr` in its `terminal.run` call, but the core's `child_env` normalizes that to `ghostty` for every child, app-created or not.
What marks a terminal as the app's is its core-side record: the app stamps `herdr.space`/`herdr.tab` labels on every terminal it creates, and a non-empty `herdr.space` is the exact condition under which the app projects a terminal into its window.
[Backend selection order](configuration.md#backend-selection-order) owns precedence; this section owns the two hc signals.

Two signals select hc:

- `HC_TERMINAL_ID` (the launcher probe), checked first: hc, asked over `HC_TERMINAL_SOCKET`, must report the named terminal live, and that terminal's own shell must be an ancestor of the deciding process.
  The socket must also sit at hc's own path for its session under `XDG_RUNTIME_DIR`, and the session is the socket's name without `.sock`.
  The probe resolves hc through the same binary gate as the adapter, and the selection also needs the toolchain the spawn's container check applies.
  A tmux or Herdr 1 server started from an hc terminal detaches to the user's service manager, so its panes keep their own backend.
  This selection prints no notice, like tmux and herdr.
- `app-terminal`, checked last, after every other surface marker has had its say: this process's own `HC_TERMINAL_ID` terminal carries a non-empty `herdr.space` label in its core's record.
  The check is read-only and gated: a unix connect must first prove `HC_TERMINAL_SOCKET` live, because `hc` starts a core on contact with a missing socket and a bare `hc get` could create state; then one `hc get` reads the label through the resolved binary.
  Missing markers, a dead socket, a missing or unusable `hc`/`jq` toolchain, a `get` failure, or an empty label are all a miss, never a detection.

A live `herdr-app.sock` or an open window is deliberately not a signal: every process on the host can see it, so it cannot tell a Firstmate inside an app terminal from one on a bare shell while the window happens to be open elsewhere.
Live testing against the real app confirmed the ambiguity - marker-less processes selected hc solely because a window existed - so only the terminal-level claims above can auto-select hc.
A captain who wants a shell outside the app to spawn hc workers sets `config/backend`, `FM_BACKEND`, or `--backend` explicitly.

The signal binds the core a spawn would actually reach, the `HC_SESSION` (else `default`) session, and requires it to be running already, because the adapter's container ensure starts a missing core and detection must never start one.
`bin/fm-backend.sh` resolves that core's socket without calling `hc`: an `FM_HC_SOCKET` pin, else `$XDG_RUNTIME_DIR/herdr-core/<session>.sock` when `XDG_RUNTIME_DIR` is set, else `${XDG_STATE_HOME:-~/.local/state}/herdr-core/<session>/<session>.sock`, the layout measured on hc 0.1.14.
`app-terminal` additionally requires `HC_TERMINAL_SOCKET` to be that same socket, so a labeled terminal on some other core never steers a spawn.
The app shows the session it bound at launch, so a captain whose app runs a session other than `default` sets the same `HC_SESSION` for Firstmate or selects hc explicitly.

An explicit `--backend`, `FM_BACKEND`, or `config/backend` always wins over detection.
Inside the classic Herdr TUI, `HERDR_ENV=1` wins before the app signal is consulted, so the `herdr` backend keeps its behavior; inside tmux, `$TMUX` wins the same way, so a marker-less or contradictory process on either surface never sees the app check at all.
The reverse nesting is the case the launcher probe exists for.
A herdr-core started from a Herdr 1 or tmux pane passes that pane's `HERDR_ENV`, `HERDR_PANE_ID`, `HERDR_SOCKET_PATH`, and `TMUX` variables to every terminal it runs, and they outlive the pane.
Inside a proven hc terminal those variables are ignored: detection checks the launcher probe first, the supervisor-pane lookup in `bin/fm-supervisor-target-lib.sh` names the hc terminal, and the Herdr 1 adapter treats the inherited pane as no launcher at all, so an explicit `herdr` spawn uses this home's own labeled workspace instead of refusing on a pane that is gone.
A contradictory marker set (for example another surface's marker alongside the app's) keeps the earlier surface's verdict rather than switching - ambiguous input means no automatic switch.
When a live hc terminal is present but no usable hc toolchain resolves (an executable `FM_HC_BIN`, or `herdr-core`/`hc` on `PATH` reporting `hc x.y.z` at or above the base version in [Setup](#setup), plus `jq`), detection does not switch and a notice names the missing piece instead; a bare terminal marker set is still never a detection.
Spawn checks the higher version requirement when [terminal retention](#keep-task-terminals-across-a-restart) is enabled.
An hc auto-detected on the app signal prints a stderr notice naming the winning signal and how to opt out; [Task shape and metadata](#task-shape-and-metadata) owns its task record.

Auto-detected hc spawns carry the same `herdr.space`/`herdr.tab` labels an explicit hc spawn does, so workers appear in the captain's window without the app ever being started by Firstmate.
The app is local GUI presentation only; detection reads the terminal's core-side label without requiring a live app window, so a surviving labeled terminal can still select hc after the GUI closes.
Nothing here changes the remote `herdr` path.

Away-mode supervisor discovery and hc refusal are owned by [Away-mode supervisor backend](configuration.md#away-mode-supervisor-backend-fm_supervisor_backend--fm_supervisor_target).

## Task shape and metadata

Each task is one hc terminal running the user's login shell, started with `--keep --no-parent --outlive-parent --no-notify`: it is independent of whichever hc terminal Firstmate itself runs in, and a terminal lost with its core comes back as a shell at the same address.
The shell starts in the project directory by default.
See [terminal retention](#keep-task-terminals-across-a-restart) for the opted-in case.
On a native-Windows bash host, where `uname -s` matches `MINGW*`, `MSYS*`, or `CYGWIN*`, that shell is the host's bash started as a login shell (`cygpath -w /usr/bin/bash` with `-l`), because `bin/fm-spawn.sh` types bash commands into the terminal and hc's own default shell there is not bash.
Under Git for Windows that shell is Git Bash.
See the Windows row in [`verification/runtime-backends.md`](verification/runtime-backends.md#hc) and the MSYS2 and Cygwin limit below.
If `cygpath` cannot resolve that path, task creation refuses before calling hc.
The terminal carries these labels:

| Label | Value | Purpose |
| --- | --- | --- |
| `firstmate.task` | `fm-<id>` | Task identity checked before input or close. |
| `firstmate.home` | `<hometag>` from `bin/fm-backend-hometag-lib.sh` | Keeps two homes with the same task id apart. |
| `firstmate.home-path` | The absolute home directory | Lets the Herdr.app mod below read the task's `state/` records. |
| `herdr.space` | `FM_HC_SPACE`, else for a crewmate or scout `fm-p-<project>`, else for a secondmate the primary's own space, else `fm-<hometag>` | Groups a project's workers in one Herdr.app space, and the supervisors in another. |
| `herdr.tab` | `<hometag>-fm-<id>` | One Herdr.app tab per task. |

A crewmate or scout opens the space of its project, whichever home launched it.
`<project>` is the folder name of the project directory the task starts in, so every worker of a project sits together, and a space with no worker left closes.
A secondmate is a supervisor, so its terminal opens the primary's own space, where the supervisors sit.
The primary's own space is the `herdr.space` label of the live hc terminal that `state/.primary-endpoint` names on the same session, so a Kiro primary running in Herdr.app gets its secondmates as tabs beside its own.
A primary with no such terminal or label, or one in another core or app, gets one space per home, `fm-<hometag>`, for its secondmates.
`FM_HC_SPACE` overrides all of this and puts every task of the environment that sets it in one space.
A secondmate's identity labels stay those of the home that launched it, which owns its record.
Its own crew are workers like any other, so they open their project spaces.

A terminal keeps the labels it was born with, so a relaunch that adopts a terminal applies the same rule to it again.
It sets `herdr.space` and `herdr.tab` with `hc label` only when they differ, and never touches the identity labels, so a relaunch of a task that is already in place changes nothing.
A terminal that is not the task's live one is left where it is.
Herdr.app places a tab when it first shows a terminal and does not move it when the labels change ([verification](verification/runtime-backends.md#a-label-change-on-a-shown-tab)), so a relabeled tab stays in its old space until the app starts again and reads the labels.
The relaunch renames that tab at once and prints a note saying so.
A spawn is placed from its first moment, and a secondmate whose agent died is respawned in a new terminal, so only a relaunch that adopts a terminal waits for the app.
Terminals that are open when this rule changes are not moved.

On the `default` session, the one Herdr.app shows, the spawn or relaunch then waits up to three seconds for the app to show the tab and names the tab after the task (`<id>`) and the space with `herdr-app do tab.rename` and `space.rename`: a project space after its project, any other space after this home's folder name.
A renamed space keeps its name while it exists; a space closes with its last task, and the next spawn names it again.
Only the task's tab and its space are renamed: no other tab, terminal, or space is moved, renamed, or closed, and closing a task never closes the primary's tab.
Naming is best effort: with no app, or no tab in time, the task starts with the app's own names and the spawn prints a warning ([verification](verification/runtime-backends.md#hc)).

```text
backend=hc
backend_detect=app-terminal
window=<session>:<address>
hc_session=<session>
hc_terminal=<address>
```

`backend_detect=` is `app-terminal` only when that signal automatically selected hc; an explicitly selected hc writes no `backend_detect=` line.
`hc_keep=1` marks tasks created with [terminal retention](#keep-task-terminals-across-a-restart), so teardown can identify them from the record.

`<address>` is hc's terminal address such as `t7`.
Every adapter call sets exactly the recorded `HC_SESSION` and drops any inherited `HC_SOCKET`, which hc would otherwise prefer, so a task keeps reaching its own core even when the caller's environment names another one.
`FM_HC_SOCKET` is the deliberate socket pin tests and labs use instead of an inherited `HC_SOCKET`.
An input, capture, or close that carries the task label refuses a terminal whose `firstmate.task` or `firstmate.home` label does not match, and a close without a label still refuses a terminal that lacks this home's labels.

## Primary session and doorbell

A Kiro primary in an hc terminal publishes `state/.primary-endpoint` with `backend=hc` and `target=<session>:<address>` for its own terminal.
The doorbell reads that terminal's screen with the `kiro-cli` harness identity, because hc's screen read carries no styling and only the harness identity proves Kiro's idle placeholder empty; a typed draft is never read as empty.
It then pastes and submits the doorbell line with `hc send`.
The away-mode daemon still supports only tmux and Herdr 1 supervisor panes and refuses an hc one at startup.

## Operations

| Operation | hc command |
| --- | --- |
| Container ensure | `hc server status` plus the `hello` generation handshake over `hc connect` |
| Create task | `hc run --bg --keep --no-parent --outlive-parent --no-notify --cwd <directory> --label ...`, plus `<host-bash> -l` on Windows; `<directory>` is the leased worktree for [opted-in tasks](#keep-task-terminals-across-a-restart), else the project |
| Capture | `hc read --lines <n>` |
| Visible capture | `hc read --lines 0` |
| Send a line and submit | `hc send` |
| Submit with confirmation | `hc send --wait`; see submit safety under Limits |
| Named key | `hc keys` |
| Current path | `hc get`, the foreground process's `cwd` |
| Busy state | `hc get`, native `status.state` (`working` is busy) |
| Agent state | `hc get`, the foreground process and its process group, through the shared classifier |
| Close | `hc kill`, then `hc rm`, then `hc get` must answer not found |

## Limits

- `hc send` always presses Enter, so hc cannot type without submitting.
  `bin/fm-spawn.sh` pastes and submits the spawn launch line with `hc send` and consumes the Enter that follows it.
- Submitting a message uses one bounded `hc send --wait`.
  A started turn or a still-working wait confirms it natively; otherwise the adapter falls back to the composer screen, with Enter retries only for a proven pending composer.
  A blocked terminal (exit 9) returns `unknown` without typing or retrying and is never forced.
- hc reports one foreground process per terminal.
  When that process is a launcher, the adapter also reads the rest of its process group from `ps`, which works only for terminals on the local machine.
- Right after a terminal starts, `hc get` can report no foreground process yet, and agent state reads `unreadable` until the shell is up.
- `bin/fm-control.sh` accepts the hc agent state as proof for `exit` and `relaunch`; a relaunch adopts a terminal whose agent ended and applies the placement rule to it, and starts one fresh terminal in the recorded session, in the task's worktree and placed by its project, when the recorded one reads missing (hc's own not-found, or a program that ended) and rebinds the record to it.
- On a native-Windows host, only Git for Windows is measured starting the worker shell in the project directory.
  A standalone MSYS2 or Cygwin bash is unmeasured: their stock login profile changes to the home directory unless `CHERE_INVOKING` is set, and Firstmate does not set it.
- A worker inherits `HC_SESSION`, `HC_TERMINAL_ID`, `HC_TERMINAL_SOCKET`, and `HC_SCOPE` from its terminal, and the `config/launch-env-allowlist` floor keeps them; a Kiro scout launched by `bin/fm-spawn.sh` reported its native status to herdr-core, and other harnesses are not verified.
- hc has no event stream this adapter consumes; supervision polls like tmux.

## Running the holder outside app.slice

The `default` session's holder (`herdr-core hold`) keeps the program of every terminal of every home.
`herdr-core serve` starts it with `systemd-run --user` and no `--slice`, so it lands in `app.slice`.
Where systemd-oomd watches `app.slice` (Omarchy does), one memory-pressure kill of that cgroup ends every terminal's program in every home at once.
Outside `app.slice` systemd-oomd picks another target, but the kernel's own OOM killer still applies.

Session start warns on an hc home when the running `default` holder sits under `app.slice` (`HC_HOLDER_CGROUP`).
A drop-in for the transient unit name prefix moves the next holder, and the holder already running stays where it is until it restarts.
`~/.config/systemd/user/hc-hold-.service.d/slice.conf`:

```ini
[Service]
Slice=herdr.slice
```

The slice is the one [`herdr-backend.md`](herdr-backend.md#running-the-server-under-systemd) defines.
Restarting the holder ends every terminal's program, so the switch needs a time when every fleet can stop.

## Herdr.app mod

`share/herdr-app/mods/firstmate/` is a Herdr.app mod that lists every Firstmate worker terminal grouped by home.
A secondmate is listed in the group of the home that launched it, and its own workers in a group of their own.
Each row shows the task, its project, the agent's status, an open decision or a ready PR, and the PR number, which opens the PR; clicking the row focuses the worker.
It reads `<home>/state/<id>.meta` and `<id>.status` through the `firstmate.home-path` label and re-reads them when the app reports a change in that folder, so a worker spawned before that label existed shows only its task and status.

Install it by copying the folder into the app's home, after checking it:

```sh
herdr-app check share/herdr-app/mods/firstmate
mkdir -p ~/.config/herdr-app/mods/firstmate
cp share/herdr-app/mods/firstmate/main.js share/herdr-app/mods/firstmate/mod.json ~/.config/herdr-app/mods/firstmate/
ls ~/.config/herdr-app/*.error 2>/dev/null
```

Herdr.app docks a new mod on the left of the shown layout the next time it starts; until then, `herdr-app do mod.open --name firstmate` opens it as a window, and the same command closes it.

## Tests

`tests/fm-backend-hc.test.sh` pins the adapter against a fake `hc`.
`tests/fm-backend-hc-liveness-live-e2e.test.sh` is the default-on live guard: it launches every installed harness bare in a private core and requires `alive`.
`tests/fm-backend-hc-smoke.test.sh` drives the real binary in an isolated lab; [`bin/fm-hc-lab.sh`](../bin/fm-hc-lab.sh) owns the isolation and metadata-tripwire contract, and [`tests/hc-test-safety.sh`](../tests/hc-test-safety.sh) owns guarded test teardown.
`tests/fm-backend-hc-appdetect-smoke.test.sh` runs a real `bin/fm-spawn.sh` spawn in the same kind of lab for the app-terminal and explicit cases, and checks that a live app window never selects hc for a marker-less process and starts nothing for a session with no running core.
For the restart smoke case and the version exercised, see [Adapter lifecycle](verification/runtime-backends.md#adapter-lifecycle).
The smokes skip when no resolved Core binary or `jq` is available.
The restart case also skips if the binary falls below the [retention version requirement](#keep-task-terminals-across-a-restart), including when the CI pin is too old.
Provisioning and teardown failures fail the test.
[`bin/fm-hc-ci-cleanup.sh`](../bin/fm-hc-ci-cleanup.sh) owns job-end cleanup mechanics for a runner that provisions hc.
