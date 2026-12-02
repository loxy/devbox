# shellcheck shell=bash
# Assertions for tests. Each runs inside the test's subshell: on failure it
# prints why and exits, which fails that test only.

fail() { printf '    %s\n' "$@" >&2; exit 1; }

# Paths: relative ones are taken inside the sandbox home.
_p() { [[ $1 == /* ]] && echo "$1" || echo "$SB/home/$1"; }

assert_rc()        { [[ $(cat "$SB/rc") == "$1" ]] || fail "exit code $(cat "$SB/rc"), expected $1" "$(_out_tail)"; }
assert_out_has()   { grep -qF -- "$1" "$SB/out" || fail "output lacks: $1" "$(_out_tail)"; }
assert_out_lacks() { ! grep -qF -- "$1" "$SB/out" || fail "output has: $1" "$(grep -F -- "$1" "$SB/out")"; }
assert_called()    { grep -qxF -- "$1" "$SB/calls" || fail "not called: $1" "calls:" "$(cat "$SB/calls")"; }
assert_not_called() {  # $1 = prefix of a call line
  ! grep -q "^$(printf '%s' "$1" | sed 's/[][\.*^$/]/\\&/g')" "$SB/calls" \
    || fail "called: $(grep -F -- "$1" "$SB/calls" | head -3)"
}
assert_exists()    { local p; for p in "$@"; do [[ -e $(_p "$p") || -L $(_p "$p") ]] || fail "missing: $p"; done; }
assert_gone()      { local p; for p in "$@"; do [[ ! -e $(_p "$p") && ! -L $(_p "$p") ]] || fail "still there: $p"; done; }
assert_eq()        { [[ $1 == "$2" ]] || fail "expected: $2" "     got: $1"; }

_out_tail() { echo "--- output (last 15 lines):"; tail -15 "$SB/out"; }

# Run bash code with the vm-cleanup modules loaded inside the sandbox (same
# environment and process hooks as run_vmc), for testing functions directly.
# Prints the code's stdout.
in_sandbox() {
  env -i HOME="$SB/home" TMPDIR="$SB/tmp" LANG=C.UTF-8 PATH="$SB/stubs:$SB/sys" SB="$SB" \
    "$SB/sys/bash" -c '
      set -uo pipefail; shopt -s nullglob
      JB_DIST=$HOME/.cache/JetBrains/RemoteDev/dist TMP=$TMPDIR PROJECT_ROOT=$HOME/dev
      KEEP_IMAGES=() INTERACTIVE=0 DEEP=0 CLAUDE_TMP_KEEP_DAYS=3
      for f in common caches docker claude jetbrains; do source "$1/$f.sh"; done
      source "$SB/hooks.sh"
      ALL_EXES=$(all_exes) IDE_PROCS=$(ide_procs)
      eval "$2"' _ "$REPO_DIR/lib/vm-cleanup" "$1"
  local rc=$?
  no_signals_sent
  return $rc
}

# Skip the test (needs something this machine doesn't have).
skip() { echo "($*)"; exit 77; }
