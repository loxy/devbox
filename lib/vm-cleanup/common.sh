# shellcheck shell=bash
# Helpers, process access and the step registry. Sourced by bin/vm-cleanup.

size() { local p=() x; for x in "$@"; do [[ -e $x ]] && p+=("$x"); done; (( ${#p[@]} )) || return 0; du -xsch "${p[@]}" 2>/dev/null | tail -1 | cut -f1; }
have() { command -v "$1" >/dev/null 2>&1; }
used() { df -h / | awk 'NR==2{print $3" used, "$4" free ("$5")"}'; }
has_terminal() { [[ -t 0 && -t 1 ]]; }

# Process access goes through these four functions only, so tests can replace
# them (see VMC_TEST_HOOKS in bin/vm-cleanup) and never see real processes.
# Executables of the user's running processes as "pid exe". These are resolved
# paths (what the kernel reports), so compare them with resolved paths only.
all_exes() {
  local p=(/proc/[0-9]*/exe)
  find "${p[@]}" -maxdepth 0 -printf '%h %l\n' 2>/dev/null | sed 's|^/proc/||; s| (deleted)$||'
}
proc_info() { ps -o ppid=,etime=,args= -p "$1" 2>/dev/null; }    # "ppid etime args"
proc_tree() { ps -eo pid=,ppid=,comm=; }                         # "pid ppid comm" per process
proc_cmdline() { tr '\0' ' ' <"/proc/$1/cmdline" 2>/dev/null; }
# Is the exe (2nd field) of some line in $2 exactly $1? Exact, so 2.1.1 ≠ 2.1.10.
exe_running() { cut -d' ' -f2- <<<"$2" | grep -qxF -- "$1"; }

# Step registry. A step is registered by its scan_* function with
#   add <id> <safe|deep> <description> <size hint> [path...]
# and done by the function run_<id>, which runs in a subshell (so it may cd or
# exit) and uses the arrays its scan filled in. Non-zero status = failed.
# The paths are what the step deletes; devbox-disk uses them to tell which
# growth no step covers. Docker steps have none (only Docker knows).
S_ID=() S_TIER=() S_DESC=() S_HINT=() NOTES=()
S_PATH=() S_PATH_ID=()   # one entry per path, and the step it belongs to
add() {
  local id=$1 p
  S_ID+=("$1"); S_TIER+=("$2"); S_DESC+=("$3"); S_HINT+=("$4"); shift 4
  for p in "$@"; do S_PATH+=("$p"); S_PATH_ID+=("$id"); done
}
note() { NOTES+=("$1"); }
