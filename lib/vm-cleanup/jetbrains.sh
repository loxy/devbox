# shellcheck shell=bash
# JetBrains: IDE detection, indexes, old backends and IDE versions.
# Sourced by bin/vm-cleanup.

# JetBrains IDE processes as "pid exe". Found by executable, never by a plain
# command-line match: `pgrep -f` also matches any shell whose command merely
# mentions the pattern (e.g. an agent running `grep RemoteDev`). Counted:
#  - launchers named remote-dev-server or idea, wherever installed (Gateway
#    dist, Toolbox, /opt, custom paths);
#  - anything else run from a backend dist (fsnotifier, ijent, ...);
#  - a JVM only if it runs the IDE (com.intellij.idea.Main, older backends).
#    Gradle/Kotlin daemons on the bundled JBR outlive the IDE by hours and
#    must not count as a running IDE.
ide_procs() {
  local dist pid exe base
  dist=$(readlink -f -- "$JB_DIST" 2>/dev/null) || dist=$JB_DIST
  while read -r pid exe; do
    base=${exe##*/}
    case $base in
      remote-dev-server|idea) echo "$pid $exe" ;;
      java) proc_cmdline "$pid" | grep -q 'com\.intellij\.idea\.Main' && echo "$pid $exe" ;;
      *) [[ $exe == "$dist"/* ]] && echo "$pid $exe" ;;
    esac
  done < <(all_exes)
}
ide_running() { [[ -n $(ide_procs) ]]; }
# IDE main processes (parent isn't an IDE process) as "pid<TAB>project<TAB>age".
ide_backends() {
  local procs pid ppid etime args proj
  procs=$(ide_procs)
  while read -r pid _; do
    read -r ppid etime args < <(proc_info "$pid") || continue
    grep -q "^$ppid " <<<"$procs" && continue
    proj=; [[ $args =~ \ run\ ([^ ]+) ]] && { proj=${BASH_REMATCH[1]%/}; proj=${proj##*/}; }
    case $etime in
      *-*)     etime="${etime%%-*}d" ;;
      *:*:*)   etime="$((10#${etime%%:*}))h" ;;
      *)       etime="$((10#${etime%%:*}))m" ;;
    esac
    printf '%s\t%s\t%s\n' "$pid" "${proj:-?}" "$etime"
  done <<<"$procs"
}
# What stopping the IDE also ends: everything started from its built-in terminal.
# Prints e.g. "2 Claude sessions, 3 terminal shells", or nothing. Counted: shells
# whose parent is an IDE process (terminal tabs), and Claude processes whose
# parent is no Claude process (sessions, not their subagents).
ide_dependents() {
  local pid ppid comm a under n_claude=0 n_sh=0 out=()
  declare -A parent=() name=() is_ide=()
  while read -r pid _; do [[ -n $pid ]] && is_ide[$pid]=1; done <<<"$(ide_procs)"
  while read -r pid ppid comm; do parent[$pid]=$ppid; name[$pid]=$comm; done < <(proc_tree)
  for pid in "${!parent[@]}"; do
    [[ -n ${is_ide[$pid]:-} ]] && continue
    case ${name[$pid]} in claude|bash|zsh|fish|sh|dash) ;; *) continue ;; esac
    a=${parent[$pid]} under=0
    while [[ -n $a && $a -gt 1 ]]; do
      [[ -n ${is_ide[$a]:-} ]] && { under=1; break; }
      a=${parent[$a]:-}
    done
    (( under )) || continue
    if [[ ${name[$pid]} == claude ]]; then
      [[ ${name[${parent[$pid]}]:-} == claude ]] || n_claude=$(( n_claude + 1 ))
    elif [[ -n ${is_ide[${parent[$pid]}]:-} ]]; then
      n_sh=$(( n_sh + 1 ))
    fi
  done
  (( n_claude )) && out+=("$n_claude Claude session$( (( n_claude > 1 )) && echo s)")
  (( n_sh )) && out+=("$n_sh terminal shell$( (( n_sh > 1 )) && echo s)")
  (( ${#out[@]} == 2 )) && out=("${out[0]}, ${out[1]}")
  (( ${#out[@]} )) && echo "${out[0]}"
  return 0
}

# All but the newest version dir per JetBrains product under the given parents,
# minus any dir an installed backend uses. Never applied to ~/.config (settings).
old_jetbrains_versions() {
  local parent d
  for parent in "$@"; do
    for d in "$parent"/*[0-9][0-9][0-9][0-9].[0-9]*; do
      [[ $d == *-backup ]] || echo "$d"
    done \
      | sed -E 's/^(.*[^0-9])([0-9]{4}\.[0-9]+)$/\1 \2/' \
      | sort -k1,1 -k2,2V \
      | awk '{ if ($1 == prev) print last; prev = $1; last = $1 $2 }'
  done | while IFS= read -r d; do
    [[ -n ${JB_ACTIVE[${d##*/}]:-} ]] || echo "$d"
  done
}

# Backend dists (~4 GB each) to drop: keep the newest per product and any that
# is running. A dist without product-info.json (aborted download) counts as its
# own product, so it never displaces a working backend.
old_jetbrains_dists() {
  local d code real
  declare -A seen=()
  while IFS= read -r d; do
    d=${d%/}
    code=$(jq -r '.productCode // empty' "$d/product-info.json" 2>/dev/null)
    code=${code:-unknown:${d##*/}}
    if [[ -z ${seen[$code]:-} ]]; then seen[$code]=1; continue; fi
    # Anything still executing from it (IDE, or a daemon on its bundled JBR).
    real=$(readlink -f -- "$d")
    grep -qF -- " $real/" <<<"$ALL_EXES" && continue
    echo "$d"
  done < <(ls -dt "$JB_DIST"/*/ 2>/dev/null)
}

# Data dirs of IDEs running from outside the Gateway dist (Toolbox, /opt), one
# per line. Their launcher (or bundled JBR) sits under the IDE home, next to
# product-info.json. Prints "?" for a running IDE whose data dir can't be told,
# e.g. a JVM started some other way.
other_ide_data_dirs() {
  local dist pid exe home name
  dist=$(readlink -f -- "$JB_DIST" 2>/dev/null) || dist=$JB_DIST
  while read -r pid exe; do
    [[ -n $pid && $exe != "$dist"/* ]] || continue
    name=
    for home in "${exe%/jbr/bin/*}" "${exe%/bin/*}"; do
      [[ $home != "$exe" && -f $home/product-info.json ]] || continue
      name=$(jq -r '.dataDirectoryName // empty' "$home/product-info.json" 2>/dev/null) && break
    done
    echo "${name:-?}"
  done <<<"$IDE_PROCS"
}

scan_jetbrains() {
  local infos=() name pid proj age backend_info=() backend_pids=() deps unknown_ide=0
  # Data dirs (e.g. IntelliJIdea2026.1) the installed remote backends run on,
  # and those of IDEs running from elsewhere.
  declare -gA JB_ACTIVE=()
  infos=("$JB_DIST"/*/product-info.json)
  if (( ${#infos[@]} )) && have jq; then
    while IFS= read -r name; do [[ -n $name ]] && JB_ACTIVE[$name]=1; done \
      < <(jq -r '.dataDirectoryName // empty' "${infos[@]}" 2>/dev/null)
  fi
  while IFS= read -r name; do
    if [[ $name == "?" ]] || ! have jq; then unknown_ide=1; else JB_ACTIVE[$name]=1; fi
  done < <(other_ide_data_dirs)

  # A Gateway backend keeps running after the client (or Gateway) is closed, and
  # blocks the index steps. Say which one and how to stop it. The script doesn't
  # stop it itself: that also ends everything in the IDE terminal, Claude Code
  # sessions included, so the note says what would end. Only when the (deep)
  # index steps could run at all: a safe-tier run has no reason to suggest it.
  (( DEEP || INTERACTIVE )) && while IFS=$'\t' read -r pid proj age; do
    [[ -n $pid ]] && { backend_pids+=("$pid"); backend_info+=("$proj, up $age"); }
  done < <(ide_backends)
  if (( ${#backend_pids[@]} )); then
    deps=$(ide_dependents)
    note "JetBrains indexes skipped: backend still running (${backend_info[*]}), closing Gateway doesn't stop it. Stop it via Gateway ⋮ > Stop IDE Backend or kill ${backend_pids[*]}${deps:+, which also ends what runs in its terminal: $deps}"
  fi

  if [[ -z $IDE_PROCS ]]; then
    # Indexes/caches only. RemoteDev/dist is the downloaded IDE backend itself
    # (deleting it forces a full re-download); LocalHistory is user data.
    JB_TARGETS=(~/.cache/JetBrains/*/{index,caches,vcs-log,log})
    (( ${#JB_TARGETS[@]} )) && add jetbrains deep "JetBrains indexes + caches (backend kept)" \
      "$(size "${JB_TARGETS[@]}")" "${JB_TARGETS[@]}"
    # Backend versions superseded by an IDE update: keep the newest per product.
    if have jq; then
      mapfile -t JB_OLD_DISTS < <(old_jetbrains_dists)
      (( ${#JB_OLD_DISTS[@]} )) && add jbdist deep "old JetBrains backend versions" \
        "$(size "${JB_OLD_DISTS[@]}")" "${JB_OLD_DISTS[@]}"
    fi
  fi

  # Caches/plugins of previous IDE versions. The data dirs of installed backends
  # and running IDEs are excluded, so this is safe while connected. Not with an
  # IDE running whose data dir is unknown: it might be one of the "previous".
  if (( unknown_ide )); then
    note "previous JetBrains IDE versions skipped: a JetBrains IDE is running whose version can't be told"
    return 0
  fi
  mapfile -t JB_OLD_VERSIONS < <(old_jetbrains_versions ~/.cache/JetBrains ~/.local/share/JetBrains)
  (( ${#JB_OLD_VERSIONS[@]} )) && add jbold deep "previous JetBrains IDE versions (caches + plugins)" \
    "$(size "${JB_OLD_VERSIONS[@]}")" "${JB_OLD_VERSIONS[@]}"
  return 0
}
run_jetbrains() { rm -rf "${JB_TARGETS[@]}"; }
run_jbdist() { rm -rf "${JB_OLD_DISTS[@]}"; }
run_jbold() { rm -rf "${JB_OLD_VERSIONS[@]}"; }
# Steps that must not run while the IDE is up (re-checked right before running).
NEEDS_IDE_OFF=" jetbrains jbdist "
