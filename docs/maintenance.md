# Maintenance: disk space

A dev VM fills up with caches that every tool keeps on its own: package managers,
Docker build caches, IDE indexes, old toolchain versions. `vm-cleanup` removes them
without touching anything that would cost you more than a re-download, and knows
which look-alike folders it must never delete.

## Usage

```bash
vm-cleanup                  # dry run: what would go, with sizes
vm-cleanup -i               # checklist; safe steps pre-ticked, Docker images on request
vm-cleanup --apply          # safe tier
vm-cleanup --apply --deep   # + deep tier
```

Every real run ends with a **health check**: `node`, `npm`, `go`, `claude` and `uv` still start,
and the images listed in `KEEP_IMAGES` still exist. The script exits 1 if a step or
the health check failed, and appends a line to `~/.local/state/vm-cleanup.log`. That
log shows how fast the disk fills up again.

To find what else is big: `ncdu ~` or `sudo ncdu -x /`. Use the arrow keys to move,
`d` to delete (it asks first) and `q` to quit.

## What it cleans

| Tier | Step | Cost of the deletion |
|---|---|---|
| safe | npm/npx caches (including the legacy `~/.npm/content-v2` that `npm cache clean` ignores) | re-download on next install |
| safe | BuildKit cache older than 7 days (default builder, even when another builder is selected) | slower first rebuild |
| safe | extra buildx builder capped at 2 GB (if `CROSSBUILDER` is set) | slower first rebuild |
| safe | dangling Docker images (no name at all) | none |
| safe | Go build/test cache | slower first build |
| safe | Node compile cache in `/tmp` (one folder per Node version ever run) | slightly slower first start |
| safe | Claude Code temp folders in `/tmp/claude-<uid>` (scratchpads, task output) with nothing changed for 3 days, and empty project folders | idle sessions lose their scratch files: copy anything worth keeping out of a scratchpad |
| `-i` only | root-owned folders (with content) in those idle temp folders, removed with `sudo`. A Docker container running as root wrote them into a mounted scratchpad (helm, terraform, ruff). Without `-i` the run removes everything else and only reports them | none |
| safe | JVM crash dumps in `~` (`java_error_in_*.hprof`: IDE out-of-memory heap dumps, several GB each) | none |
| safe | old Claude Code versions in `~/.local/share/claude/versions` (~350 MB each). Kept: the one `claude` points at, anything newer, and any version a running session uses | no rollback to old versions |
| safe | uv cache (the hint counts only files no venv hard-links to; shared ones stay on disk). Skipped below 1 MB, and while a `uv run`/`uvx` process (an MCP server, say) holds the cache lock | re-download on next install |
| safe | node-gyp headers in `~/.cache/node-gyp` | re-download on next native build |
| deep | JetBrains indexes, caches, logs | re-index on next open |
| deep | old JetBrains backends (keeps the newest per product, and any running one) | none |
| deep | caches and plugins of previous IDE versions (never a version an installed backend or a running IDE uses; skipped while an IDE runs whose version can't be told) | none |
| deep | Go module cache | modules re-download |
| deep | mise tool versions no tracked config uses | re-install on demand |
| deep | Volta Node versions nothing pins | re-download on demand |
| `-i` only | Docker images you tick in a second checklist (see below) | re-pull on next use; locally built images are gone |
| deep | unused anonymous Docker volumes | data in volumes no container references |

### JetBrains backend still running

The JetBrains index step and the old-backend step are skipped while an IDE backend
is running, including when it connects while the `-i` checklist is still open.

Closing the JetBrains Client, or Gateway itself, does **not** stop the backend: it
keeps running on the VM (with the project open and indexed, plus 2–4 GB of RAM) so
that reconnecting is fast. It runs until you stop it. To stop it, use the ⋮ menu
next to the project in Gateway > **Stop IDE Backend**, or `kill <pid>` in the VM.
The script's note names the project, how long it has been up and the PID. It
appears with `--deep` and `-i` only: a safe-tier run (`--apply`, from cron say)
never touches the indexes, so it has no reason to suggest stopping anything.

**Stopping the backend also ends everything started from the IDE's built-in
terminal**: shells, dev servers, and Claude Code sessions running there. The note
says what would end (for example "2 Claude sessions, 3 terminal shells"). A killed
Claude session can be continued with `claude --resume` in its project, but
whatever it was doing at that moment is cut off. That's why the script never
stops the backend itself.

What counts as a running IDE: a `remote-dev-server` or `idea` launcher wherever it is
installed (Gateway, Toolbox, `/opt`), anything else run from the Gateway backend
folder, and a JVM running `com.intellij.idea.Main`. Gradle and Kotlin daemons that
use the IDE's bundled Java don't count. They outlive the IDE by hours and would
block the index steps for nothing.

### Docker images

Old image versions are often the biggest item (`docker system df` shows them as
reclaimable), but no rule can tell from local data which ones are safe to drop:
under the containerd image store, locally built images look just like pulled ones,
and an "older" tag may be a version a project still pins. So the script never
picks them. In `vm-cleanup -i`, ticking "Docker images" opens a second
checklist with nothing ticked. It lists every named image that no container uses
(not even a stopped one), minus `KEEP_IMAGES`, largest first, with:

- the space it frees (layers shared with other images not counted). Ticking an
  image deletes it under all its names: its tags and, under the containerd image
  store, the `repo@sha256:…` name a pull adds next to the tag. Deleting only the
  tag would leave the image on disk. `+N more tags` warns that other tags go with it.
- its build age (not when you pulled it)
- `untagged` for images that only have a `repo@sha256:…` name: pulled by digest, or
  left behind when a newer pull of the same tag replaced them. Under the containerd
  image store `docker image prune` never removes these, because the digest name
  still points at them. They show up as `<none>` in `docker system df` but not in
  `docker images -f dangling=true`, and can be large (a 2 GB base image, for
  example). Under the classic overlay2 store they count as dangling: the prune step
  removes them, so the list leaves them out.
- `used in ~/dev` if a file under `PROJECT_ROOT` mentions the exact `repo:tag` (or
  the digest, for untagged ones)

`Skip` leaves all images alone and runs the other ticked steps. Without `-i`, the
run only notes how many such images exist.

## What it never deletes, and why

These look like caches but aren't. Each was learned the hard way.

| Path / thing | Why it stays |
|---|---|
| `~/.cache/JetBrains/RemoteDev/dist/<current>` | It is the **IDE backend itself** (about 4 GB). A blanket `rm -rf ~/.cache/JetBrains/*` forces a full re-download on the next connect. |
| `~/.cache/JetBrains/*/LocalHistory` | your local edit history |
| `~/.config/JetBrains` | IDE settings |
| `~/.volta/tools/inventory/node/node-v*-npm` | small metadata files Volta needs to *start* Node. Deleting them gives `Volta error: Could not read default npm version`. |
| tagged Docker images | `docker image prune -a` / `system prune -a` delete every image without a running container. Throwaway-container toolboxes and locally built images (which can't be re-pulled) are always in that set. They are removed only when you tick them in `vm-cleanup -i`. |
| named Docker volumes | may hold service data |

## Safety rules built into the script

- **Dry run by default.** Nothing is deleted without `--apply` or the `-i` confirmation.
- Refuses to run as root: under `sudo`, `$HOME` can point at `/root`.
- **Node pins:** each `package.json` under `PROJECT_ROOT` is read separately. If any
  file can't be read, or Volta reports no default Node, the Volta step is skipped
  rather than guessing.
- **IDE versions:** "newest" isn't the same as "in use". The version folders named in
  the `product-info.json` of every installed backend and every running IDE (Toolbox,
  `/opt`) are always kept, even when a newer preview folder exists. If an IDE runs
  whose version can't be told, the step is skipped.
- **IDE detection** goes by each process's executable (see above), not its command
  line. Otherwise any shell whose command mentions the path (an agent running `grep
  RemoteDev`, for example) looks like a running IDE. Paths are compared resolved,
  so a symlinked `~/.cache` doesn't hide a running backend.
- **Never waits on a held lock:** the uv step checks the cache lock first instead of
  blocking until a long-running `uvx` exits.
- **Symlinks:** the Claude Code temp cleanup never follows a symlink out of
  `/tmp/claude-<uid>`. It removes the link and leaves the target alone.
- **Paths are never re-parsed by a shell:** steps get them as arrays, so names with
  spaces or quotes are safe.
- **Test hooks only in tests:** if `VMC_TEST_HOOKS` is set outside a test sandbox,
  the script refuses to run rather than trust faked process data.

## Per-machine config

`~/.config/devbox/vm-cleanup.conf` (optional; plain bash):

```bash
# images the health check must find after a cleanup
KEEP_IMAGES=(my-toolbox:latest some-mcp:local)
# a docker-container buildx builder (multi-arch builds) to cap
CROSSBUILDER=crossbuilder
CROSSBUILDER_MAX=2gb
BUILDKIT_KEEP_DAYS=7
CLAUDE_TMP_KEEP_DAYS=3
PROJECT_ROOT=$HOME/dev
```

## When cleaning isn't enough

A light VM settles around **30 GB**: OS and Docker images (~9 GB), repos with
`node_modules` (~7 GB), the IDE backend and data (~6 GB), and toolchains (~5 GB).
With several Docker-based projects and Claude Code agents working in parallel,
expect **about 50 GB** even right after a deep cleanup. One such VM: Docker
~19 GB, repos ~10 GB, caches and tools ~15 GB, OS ~4 GB. On a 60 GB disk that
leaves too little room, and builds fill it again within a day. Below these
figures you are deleting tools you'll re-download within a week.

**10–15 GB free is healthy.** If you keep dropping below that, grow the disk rather
than cleaning harder. `multipass list` shows the VM's name (`dev` by default):

```bash
multipass stop dev && multipass set local.dev.disk=100G && multipass start dev
```

The size can only grow. The guest filesystem expands automatically on boot.

## Changing vm-cleanup

`bin/vm-cleanup` handles the arguments, the config, the order of steps, the
checklist, the run loop, the health check and the report. The steps live in
`lib/vm-cleanup/`, one module per area:

| Module | Steps |
|---|---|
| `common.sh` | helpers, process access, the step registry |
| `caches.sh` | npm, Go, Node compile cache, JVM crash dumps, uv, node-gyp, mise, Volta |
| `docker.sh` | BuildKit, dangling images, the image picker, anonymous volumes |
| `claude.sh` | Claude Code temp folders and old versions |
| `jetbrains.sh` | IDE detection, indexes, old backends and IDE versions |

A step is two functions. `scan_<area>` decides whether it applies and registers
it with `add <id> <safe|deep> <description> <size hint>`, filling the arrays the
step will work on. `run_<id>` does the work. It runs in a subshell, so it may
`cd`, and a non-zero status counts as a failed step. To add a step, write both
functions and put the scan into the list in `bin/vm-cleanup`. That list sets the
order in the checklist and in a run.

All access to processes goes through four functions in `common.sh` (`all_exes`,
`proc_info`, `proc_tree`, `proc_cmdline`). Read running processes only through
them, so the tests can fake them.

### Tests

```bash
tests/run.sh            # all tests, then shellcheck (if installed, or via Docker)
tests/run.sh uv         # only tests whose name contains "uv"
```

Each test runs `vm-cleanup` in its own sandbox (`tests/lib/sandbox.sh`):

- **Files:** `HOME` and `TMPDIR` point into the sandbox, and the environment is
  cleared. Everything the script touches derives from those two. A step that
  used an absolute path would not be caught, so don't write one.
- **Tools:** `PATH` holds only stub commands (`docker`, `npm`, `uv`, `sudo`,
  `whiptail`, …) that log their calls, plus harmless system tools.
- **Processes:** they come from a table, through `VMC_TEST_HOOKS`, which the
  script honors only inside a sandbox. `kill` is replaced as well: any signal the
  script tries to send fails the test. The fake PIDs lie above the kernel's
  maximum, so even a signal that slipped past could not reach a real process.

A test that creates something the sandbox can't remove on its own adds the
command to `CLEANUP`; it runs even if the test fails. One test needs Docker, to
create root-owned files; without Docker it is skipped.

Never test against real processes: an earlier manual test of a step that stopped
the IDE backend killed a running Claude Code session in the IDE terminal.
