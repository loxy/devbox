# shellcheck shell=bash
# Hermetic sandbox for running the devbox commands in tests.
#
# What keeps a test away from real things:
#  - Files: HOME and TMPDIR point into the sandbox and the environment is
#    cleared (env -i). Everything the script touches derives from those two;
#    an absolute path in a buggy step would not be caught, except by `du`: a
#    stub refuses any path outside the sandbox and fails the test. The disk
#    crawl starts at $SB instead of / (DISK_ROOT in the hooks).
#  - Tools: PATH holds only stub commands (docker, npm, go, uv, sudo, whiptail,
#    ...) that log their calls, plus a curated set of harmless system tools.
#  - Processes: they come from a table ($SB/procs) through VMC_TEST_HOOKS,
#    which replaces the script's process-access functions. `kill` (a builtin)
#    is replaced too: any attempt fails the test. Fake PIDs lie above the
#    kernel's maximum (4194304), so even a signal that slipped through could
#    not reach a real process.
#
# Usage: sandbox_new; fixture_*; run_vmc [args...]; then inspect $SB/out,
# $SB/rc, $SB/calls (one line per stub call) and the sandbox files.

TESTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
REPO_DIR=$(cd "$TESTS_DIR/.." && pwd)
VMC=${VMC:-$REPO_DIR/bin/vm-cleanup}

# Harmless tools the script and the stubs need. Not here, on purpose: ps,
# pgrep, kill, sudo, docker and every toolchain command.
SANDBOX_TOOLS=(awk basename bash cat chmod cp cut date df dirname du env find
  flock grep head id jq ln ls mkdir mktemp mv numfmt printf readlink rm rmdir
  sed sh sleep sort stat tail timeout touch tput tr uniq wc xargs)

sandbox_new() {
  SB=$(mktemp -d "${TMPDIR:-/tmp}/vmc-test.XXXXXX")
  mkdir -p "$SB"/{home,tmp,stubs,sys,docker} "$SB/home/.config/devbox"
  : >"$SB/calls"; : >"$SB/procs"
  echo 10485760 >"$SB/df-used"               # what df reports: 10 GiB
  printf '# used_kib\t5242880\n' >"$SB/baseline.tsv"
  local t
  for t in "${SANDBOX_TOOLS[@]}"; do
    ln -s "$(type -P "$t")" "$SB/sys/$t"
  done
  _write_stubs
  _write_hooks
}

# Run the script (or $1=... via VMC) inside the sandbox. Output: $SB/out, $SB/rc.
run_vmc() { run_cmd "$VMC" "$@"; }
run_disk() { run_cmd "$REPO_DIR/bin/devbox-disk" "$@"; }
run_cmd() {
  env -i HOME="$SB/home" TMPDIR="$SB/tmp" USER=tester TERM=dumb LANG=C.UTF-8 \
    PATH="$SB/stubs:$SB/sys" SB="$SB" VMC_TEST_HOOKS="$SB/hooks.sh" \
    "$SB/sys/bash" "$@" >"$SB/out" 2>&1
  echo $? >"$SB/rc"
  no_signals_sent
  no_escapes
}
# Fails the test if the code under test tried to send a signal.
no_signals_sent() {
  [[ ! -s $SB/kills ]] || { echo "    the script tried to send signals:"; sed 's/^/      /' "$SB/kills"; exit 1; }
}

# Fails the test if something tried to measure the real disk.
no_escapes() {
  [[ ! -s $SB/escapes ]] || { echo "    du outside the sandbox:"; sed 's/^/      /' "$SB/escapes"; exit 1; }
}

# Fake process table, one per line: pid ppid exe comm etime args...
fake_procs() { cat >"$SB/procs"; }

_write_hooks() {
  cat >"$SB/hooks.sh" <<'EOF'
# Process access from $SB/procs instead of /proc and ps.
all_exes() { awk '{ print $1, $3 }' "$SB/procs"; }
proc_info() { awk -v p="$1" '$1 == p { s = $2 " " $5; for (i = 6; i <= NF; i++) s = s " " $i; print s }' "$SB/procs"; }
proc_tree() { awk '{ print $1, $2, $4 }' "$SB/procs"; }
proc_cmdline() { awk -v p="$1" '$1 == p { for (i = 6; i <= NF; i++) printf "%s ", $i }' "$SB/procs"; }
# No signals from a test, ever: kill is a builtin, so a function replaces it.
kill() { echo "kill $*" >>"$SB/kills"; return 1; }
# -i: a terminal unless the test says otherwise.
has_terminal() { [[ ! -f $SB/no-tty ]]; }
# Disk: the sandbox is the whole disk.
DISK_ROOT=$SB DISK_BASELINE=$SB/baseline.tsv
disk_used() { cat "$SB/df-used"; }
EOF
}

_stub() {  # _stub name <<'EOF' body EOF — body runs after the call is logged
  local f="$SB/stubs/$1"
  { printf '#!%s\n' "$SB/sys/bash"
    printf 'echo "%s $*" >>"$SB/calls"\n' "$1"
    cat
  } >"$f"
  chmod +x "$f"
}

_write_stubs() {
  # $SB/npm-hook, if present, runs on `npm cache clean` (the first step of a run).
  _stub npm <<'EOF'
case $1 in
  --version) echo 10.0.0 ;;
  cache) rm -rf "$HOME/.npm/_cacache"; [[ -f $SB/npm-hook ]] && source "$SB/npm-hook" ;;
esac
exit 0
EOF
  _stub node <<'EOF'
echo v20.0.0
EOF
  # $SB/go-fails: `go clean` fails.
  _stub go <<'EOF'
[[ $1 == clean && -f $SB/go-fails ]] && { echo "go: cannot clean" >&2; exit 1; }
case "$*" in
  version) echo "go version go1.24 linux/arm64" ;;
  "clean -modcache") rm -rf "$HOME/go/pkg/mod" ;;
  clean*) rm -rf "$HOME/.cache/go-build" ;;
esac
EOF
  _stub uv <<'EOF'
case "$*" in
  --version) echo "uv 0.13.7" ;;
  "cache dir") echo "$PWD" >"$SB/uv-cwd"; echo "$HOME/.cache/uv" ;;
  "cache clean") rm -rf "$HOME/.cache/uv"/* ;;
esac
EOF
  _stub mise <<'EOF'
d=$HOME/.local/share/mise/installs/go/1.20
case "$*" in
  "prune --dry-run") [[ -d $d ]] && echo "mise prune remove ~/.local/share/mise/installs/go/1.20" ;;
  "prune -y") rm -rf "$d" ;;
esac
EOF
  _stub volta <<'EOF'
[[ -f $SB/volta-list ]] && cat "$SB/volta-list"
EOF
  # $SB/no-sudo: sudo would ask for a password.
  _stub sudo <<'EOF'
[[ $1 == -n ]] && shift
[[ -f $SB/no-sudo ]] && { echo "sudo: a password is required" >&2; exit 1; }
"$@"
EOF
  # du: anything outside the sandbox is refused, see no_escapes. Not logged as a call.
  cat >"$SB/stubs/du" <<EOF
#!$SB/sys/bash
for a; do
  [[ \$a == -* || \$a == "$SB" || \$a == "$SB"/* ]] || { echo "du \$*" >>"$SB/escapes"; exit 1; }
done
exec "$SB/sys/du" "\$@"
EOF
  chmod +x "$SB/stubs/du"
  _stub journalctl <<'EOF'
echo "Archived and active journals take up 12.0M in the file system."
EOF
  _stub apt-get <<'EOF'
:
EOF
  # whiptail: answers from $SB/whiptail-<title word> (e.g. -main, -images), as
  # the real one does: quoted tags on stderr; exit 1 if the answer file is absent.
  _stub whiptail <<'EOF'
case "$2" in *"Docker images"*) f=$SB/whiptail-images ;; *) f=$SB/whiptail-main ;; esac   # $2: title
[[ -f $f ]] || exit 1
for t in $(cat "$f"); do printf '"%s" ' "$t"; done >&2
EOF
  _write_docker_stub
}

# docker: canned answers from $SB/docker/*, every call logged.
_write_docker_stub() {
  _stub docker <<'EOF'
D=$SB/docker
case "$*" in
  "system df --format {{.Type}} {{.Size}}") echo "Build Cache 2GB" ;;
  "buildx version") echo "github.com/docker/buildx v0.33.0" ;;
  "context show") echo default ;;
  "buildx inspect crossbuilder") : ;;
  "buildx inspect "*) exit 1 ;;
  "buildx du --builder "*) echo "Total:		3GB" ;;
  "images -qf dangling=true") cat "$D/dangling" 2>/dev/null | cut -c8-19 ;;
  "images -q --no-trunc -f dangling=true") cat "$D/dangling" 2>/dev/null ;;
  "system df -v --format {{json .Images}}") cat "$D/images.json" 2>/dev/null || echo '[]' ;;
  "system df -v --format {{json .}}")   # $D/df.json, or just the images
    if [[ -f $D/df.json ]]; then cat "$D/df.json"; else
      { cat "$D/images.json" 2>/dev/null || echo '[]'; } | jq '{Images: ., Containers: [], Volumes: [], BuildCache: []}'; fi ;;
  "image inspect -f {{.Id}} "*)
    shift 4; for n in "$@"; do awk -v n="$n" '{ for (i = 2; i <= NF; i++) if ($i == n) print $1 }' "$D/names"; done ;;
  "image inspect -f "*)
    shift 3; for id in "$@"; do grep "^$id " "$D/names"; done ;;
  "image inspect "*)   # existence check: exit 1 unless every name is known
    shift 2; for n in "$@"; do grep -qE "(^| )$n( |$)" "$D/names" || exit 1; done ;;
  "volume ls -qf dangling=true") cat "$D/volumes" 2>/dev/null ;;
  "system df") echo "TYPE   TOTAL  SIZE" ;;
  "rmi "*)
    r=$2
    if grep -qxF -- "$r" "$D/rmi-missing" 2>/dev/null; then
      echo "Error response from daemon: No such image: $r" >&2; exit 1
    elif grep -qxF -- "$r" "$D/rmi-error" 2>/dev/null; then
      echo "Error response from daemon: conflict: unable to remove $r" >&2; exit 1
    fi
    echo "Untagged: $r" ;;
esac
exit 0
EOF
}

# --- fixtures ----------------------------------------------------------------

old() { touch -h -d '10 days ago' "$@"; }      # older than every keep window
mkfile() { mkdir -p "$(dirname "$1")"; head -c "${2:-4096}" /dev/zero >"$1"; }

fixture_caches() {
  local h=$SB/home
  mkfile "$h/.npm/_cacache/content/x"; mkfile "$h/.npm/_npx/abc/x"; mkfile "$h/.npm/content-v2/x"
  mkfile "$h/.cache/go-build/x"; mkfile "$h/go/pkg/mod/x"
  mkfile "$SB/tmp/node-compile-cache/v20/x"
  mkfile "$h/java_error_in_idea_1.hprof"
  mkfile "$h/.cache/node-gyp/20.0.0/include/x"
  mkfile "$h/.cache/uv/archive/x" 2000000
  mkfile "$h/.local/share/mise/installs/go/1.20/x"
}

# Claude Code versions: launcher -> 2.1.12; 2.1.13 is newer; 2.1.10 runs (see
# fixture_claude_running); only 2.1.1 may go.
fixture_claude_versions() {
  local v d=$SB/home/.local/share/claude/versions
  mkdir -p "$d" "$SB/home/.local/bin"
  for v in 2.1.1 2.1.10 2.1.12 2.1.13; do
    printf '#!%s\necho "%s (Claude Code)"\n' "$SB/sys/bash" "$v" >"$d/$v"; chmod +x "$d/$v"
  done
  ln -s "$d/2.1.12" "$SB/home/.local/bin/claude"
}
fixture_claude_running() {
  echo "9000500 1 $SB/home/.local/share/claude/versions/2.1.10 claude 01:00 claude" >>"$SB/procs"
}

# Claude temp: an idle session (with a read-only dir), a fresh one, an empty
# idle project dir, an idle loose file.
fixture_claude_tmp() {
  local c=$SB/tmp/claude-$EUID
  mkfile "$c/-home-dev-proj/idle-sess/scratchpad/notes.md"
  mkfile "$c/-home-dev-proj/idle-sess/scratchpad/ro/locked.txt"
  mkfile "$c/-home-dev-proj/fresh-sess/scratchpad/wip.md"
  mkdir -p "$c/-home-dev-gone"
  mkfile "$c/stray.txt"
  chmod 555 "$c/-home-dev-proj/idle-sess/scratchpad/ro"
  find "$c/-home-dev-proj/idle-sess" "$c/-home-dev-gone" "$c/stray.txt" -exec touch -h -d '10 days ago' {} +
}

# JetBrains: two backend dists (a newest), caches of 2026.3 (active), 2026.2
# (data dir of the older dist) and 2025.3 (previous version).
fixture_jetbrains() {
  local c=$SB/home/.cache/JetBrains d
  d=$c/RemoteDev/dist
  mkdir -p "$d/b_idea-2026.2/bin" "$d/a_idea-2026.3/bin"
  echo '{"productCode":"IU","dataDirectoryName":"IntelliJIdea2026.2"}' >"$d/b_idea-2026.2/product-info.json"
  echo '{"productCode":"IU","dataDirectoryName":"IntelliJIdea2026.3"}' >"$d/a_idea-2026.3/product-info.json"
  touch -d '20 days ago' "$d/b_idea-2026.2"
  mkfile "$c/IntelliJIdea2026.3/index/x"; mkfile "$c/IntelliJIdea2026.3/caches/x"
  mkfile "$c/IntelliJIdea2026.3/log/x"; mkfile "$c/IntelliJIdea2026.3/LocalHistory/x"
  mkfile "$c/IntelliJIdea2025.3/index/x"
  mkfile "$SB/home/.local/share/JetBrains/IntelliJIdea2025.3/plugins/x"
  mkfile "$SB/home/.local/share/JetBrains/IntelliJIdea2026.3/plugins/x"
}
# A backend for project "shop" with two terminal tabs, one running Claude Code
# (which has a subagent), plus a Gradle daemon on the bundled JBR.
fixture_backend_running() {
  local d=$SB/home/.cache/JetBrains/RemoteDev/dist/a_idea-2026.3
  fake_procs <<EOF
9000100 1 /usr/bin/sh sh 2-03:00:00 /bin/sh $d/bin/remote-dev-server.sh run /home/dev/shop/
9000101 9000100 $d/bin/remote-dev-server remote-dev-serv 2-03:00:00 $d/bin/remote-dev-server run /home/dev/shop/
9000102 9000101 $d/bin/fsnotifier fsnotifier 2-03:00:00 fsnotifier
9000110 9000101 /usr/bin/bash bash 05:00 bash
9000111 9000110 /opt/claude claude 04:00 claude
9000112 9000111 /opt/claude claude 01:00 claude subagent
9000120 9000101 /usr/bin/bash bash 05:00 bash
9000130 1 $d/jbr/bin/java java 3:00:00 java -cp gradle.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon
EOF
}

fixture_volta() {
  local h=$SB/home v
  for v in 22.0.0 20.0.0 18.0.0 16.0.0; do mkfile "$h/.volta/tools/image/node/$v/bin/node"; done
  mkfile "$h/.volta/tools/inventory/node/node-v16.0.0-linux-arm64.tar.gz"
  mkfile "$h/.volta/tools/inventory/node/node-v22.0.0-npm"
  printf '%s\n' 'runtime node@22.0.0 (default)' 'runtime node@18.0.0' \
    'package typescript@5.0.0 / tsc / node@20.0.0 npm@built-in' >"$SB/volta-list"
  mkdir -p "$h/dev/app"; echo '{"volta":{"node":"18.0.0"}}' >"$h/dev/app/package.json"
}

# Docker images (no container uses them unless noted):
#  app:1 (+ digest name)    base@sha256 only (untagged)   tool:1 + tool:latest
#  dangling one (skipped)   keep-me:latest (KEEP_IMAGES)  used:1 (a container uses it)
fixture_docker() {
  local D=$SB/docker
  cat >"$D/names" <<'EOF'
sha256:aaaa00000000000000000000000000000000000000000000000000000000000a app:1 app@sha256:a1a1
sha256:bbbb00000000000000000000000000000000000000000000000000000000000b base@sha256:b2b2
sha256:cccc00000000000000000000000000000000000000000000000000000000000c
sha256:dddd00000000000000000000000000000000000000000000000000000000000d keep-me:latest
sha256:eeee00000000000000000000000000000000000000000000000000000000000e used:1
sha256:ffff00000000000000000000000000000000000000000000000000000000000f tool:1 tool:latest tool@sha256:f6f6
EOF
  echo sha256:cccc00000000000000000000000000000000000000000000000000000000000c >"$D/dangling"
  jq -n '[
    {ID:"sha256:aaaa00000000000000000000000000000000000000000000000000000000000a", Repository:"app", Tag:"1", Containers:"0", UniqueSize:"1.5GB", CreatedSince:"3 weeks ago"},
    {ID:"sha256:bbbb00000000000000000000000000000000000000000000000000000000000b", Repository:"<none>", Tag:"<none>", Containers:"0", UniqueSize:"2GB", CreatedSince:"2 months ago"},
    {ID:"sha256:cccc00000000000000000000000000000000000000000000000000000000000c", Repository:"<none>", Tag:"<none>", Containers:"0", UniqueSize:"10MB", CreatedSince:"1 day ago"},
    {ID:"sha256:dddd00000000000000000000000000000000000000000000000000000000000d", Repository:"keep-me", Tag:"latest", Containers:"0", UniqueSize:"900MB", CreatedSince:"1 year ago"},
    {ID:"sha256:eeee00000000000000000000000000000000000000000000000000000000000e", Repository:"used", Tag:"1", Containers:"1", UniqueSize:"300MB", CreatedSince:"1 week ago"},
    {ID:"sha256:ffff00000000000000000000000000000000000000000000000000000000000f", Repository:"tool", Tag:"1", Containers:"0", UniqueSize:"40MB", CreatedSince:"5 days ago"}
  ]' >"$D/images.json"
  printf '%064d\n' 7 >"$D/volumes"; echo named-volume >>"$D/volumes"
  cat >"$SB/home/.config/devbox/vm-cleanup.conf" <<'EOF'
KEEP_IMAGES=(keep-me:latest)
CROSSBUILDER=crossbuilder
EOF
}

fixture_all() {
  fixture_caches; fixture_claude_versions; fixture_claude_tmp; fixture_jetbrains
  fixture_volta; fixture_docker
}

# Sandbox state for comparisons: files (path, type, mode) and stub calls.
sandbox_state() {
  (cd "$SB" && find home tmp -printf '%p %y %m\n' | LC_ALL=C sort)
  echo "--- calls"; sed -E 's/Disk: [^(]*\([0-9]+%\)/Disk: N/' "$SB/calls"
}
# Output with run-specific values masked.
normalized_out() {
  sed -E -e "s|$SB|SB|g" -e 's/^(Disk (before|after): *).*/\1N/' \
    -e 's/[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}/DATE/' "$SB/out"
}
