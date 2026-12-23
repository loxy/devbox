# shellcheck shell=bash
# Claude Code: idle session temp dirs and old installed versions.
# Sourced by bin/vm-cleanup.

# Claude Code temp (scratchpads, task output): per session under the project dir,
# plus loose files at the top. An entry goes when nothing in it changed for
# CLAUDE_TMP_KEEP_DAYS, so sessions still writing there keep theirs.
#
# A Docker container running as root that wrote into a bind-mounted scratchpad
# (helm, terraform, ruff, ...) leaves root-owned dirs. Non-empty ones can't be
# removed as the user (root-owned files in the user's own dirs can). The step
# removes the rest and reports those; -i offers to remove them with sudo, cron
# runs never use sudo.
ROOT_LEFT=(-type d ! -user "$EUID" ! -empty -prune)
scan_claude_tmp() {
  local e
  CLAUDE_TMP=$TMP/claude-$EUID
  CLAUDE_STALE=() CLAUDE_ROOT=()
  for e in "$CLAUDE_TMP"/-*/* "$CLAUDE_TMP"/[!-]* "$CLAUDE_TMP"/-*/; do
    # Project dirs themselves only when empty (left over from earlier cleanups).
    [[ $e == */ ]] && { e=${e%/}; [[ -z $(ls -A -- "$e" 2>/dev/null) ]] || continue; }
    [[ -z $(find "$e" -mmin -$((CLAUDE_TMP_KEEP_DAYS * 1440)) -print -quit 2>/dev/null) ]] \
      && CLAUDE_STALE+=("$e")
  done
  if (( ${#CLAUDE_STALE[@]} )); then
    mapfile -t CLAUDE_ROOT < <(find "${CLAUDE_STALE[@]}" "${ROOT_LEFT[@]}" -print 2>/dev/null)
    add claudetmp safe \
      "Claude Code temp idle ${CLAUDE_TMP_KEEP_DAYS}d+ (${#CLAUDE_STALE[@]} entries)" \
      "$(size "${CLAUDE_STALE[@]}")" "${CLAUDE_STALE[@]}"
  fi
  if (( ${#CLAUDE_ROOT[@]} )); then
    if (( INTERACTIVE )); then
      add claudetmproot deep "root-owned Claude temp leftovers (sudo)" "$(size "${CLAUDE_ROOT[@]}")" "${CLAUDE_ROOT[@]}"
    else
      note "${#CLAUDE_ROOT[@]} root-owned dirs in idle Claude temp (written by Docker containers, $(size "${CLAUDE_ROOT[@]}")): vm-cleanup -i removes them with sudo"
    fi
  fi
}
run_claudetmp() {
  local e n
  # Make read-only dirs removable. Not through a symlink entry: chmod -R follows
  # a link given as an argument into its target (a project, say); rm then only
  # removes the link. Links inside the tree are not followed.
  for e in "${CLAUDE_STALE[@]}"; do [[ -L $e ]] || chmod -R u+w "$e" 2>/dev/null; done
  rm -rf "${CLAUDE_STALE[@]}" 2>/dev/null
  rmdir "$CLAUDE_TMP"/-*/ 2>/dev/null   # project dirs this emptied
  if [[ -n $(find "${CLAUDE_STALE[@]}" \( "${ROOT_LEFT[@]}" \) -o ! -type d -print -quit 2>/dev/null) ]]; then
    echo '    some of your own files could not be removed' >&2; return 1
  fi
  n=$(find "${CLAUDE_STALE[@]}" "${ROOT_LEFT[@]}" -print 2>/dev/null | wc -l)
  (( n )) && echo "    left: $n root-owned dirs (written by Docker containers); vm-cleanup -i removes them with sudo"
  return 0
}
run_claudetmproot() { sudo rm -rf "${CLAUDE_ROOT[@]}"; }

# Claude Code's native installer keeps every version it ever updated to (~350 MB
# each). Kept: the one the launcher points at, anything newer (an update may be
# landing), and any version a running session still executes.
# Resolved paths throughout: running executables are reported resolved.
scan_claude_versions() {
  local vdir cur v n
  vdir=$(readlink -f ~/.local/share/claude/versions 2>/dev/null)
  cur=$(readlink -f ~/.local/bin/claude 2>/dev/null)
  [[ -n $vdir && $cur == "$vdir"/* ]] || return 0
  CLAUDE_OLD=()
  for v in "$vdir"/*; do
    n=${v##*/}
    [[ -f $v && $n =~ ^[0-9]+(\.[0-9]+)+$ && $v != "$cur" ]] || continue
    [[ $(printf '%s\n' "$n" "${cur##*/}" | sort -V | tail -1) == "$n" ]] && continue
    exe_running "$v" "$ALL_EXES" && continue
    CLAUDE_OLD+=("$v")
  done
  (( ${#CLAUDE_OLD[@]} )) || return 0
  add claudever safe "old Claude Code versions (${#CLAUDE_OLD[@]}; ${cur##*/} kept)" "$(size "${CLAUDE_OLD[@]}")" "${CLAUDE_OLD[@]}"
}
run_claudever() { rm -f "${CLAUDE_OLD[@]}"; }
