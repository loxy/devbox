# shellcheck shell=bash
# Disk use compared with a freshly provisioned devbox. Sourced by
# bin/devbox-disk (crawls), bin/devbox-doctor and bin/vm-cleanup (one line each,
# never a crawl). Sizes are KiB throughout.

DISK_LIB_DIR=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
DISK_ROOT=                                     # prefix of the crawled tree; only tests set it
DISK_BASELINE=$DISK_LIB_DIR/disk-baseline.tsv  # in git: the same reference for every VM
DISK_LAST=$HOME/.local/state/devbox/disk-last.tsv   # area sizes of the last devbox-disk run
DISK_HISTORY=$HOME/.local/state/devbox/disk-history.tsv   # one line per run: time, used, areas
DISK_AREAS=(docker repos jetbrains claude toolchains caches home os other)
DISK_COVERED=   # file with what vm-cleanup would delete, see disk_covered

# Tests only: same file and same rule as in bin/vm-cleanup.
disk_test_hooks() {
  [[ -n ${VMC_TEST_HOOKS:-} ]] || return 0
  if [[ $HOME != "$(dirname "$VMC_TEST_HOOKS")"/* ]]; then
    echo "VMC_TEST_HOOKS is set outside a test sandbox; unset it" >&2; exit 2
  fi
  # shellcheck source=/dev/null
  source "$VMC_TEST_HOOKS"
}

disk_used() { df -k --output=used / | tail -1 | tr -dc 0-9; }

# Which area a directory belongs to: "area<TAB>path<TAB>depth". The longest
# matching path wins, so every directory counts exactly once. Depth = how many
# levels below that path the report names. What no rule knows ends up in
# "other" with its path, never nowhere.
disk_rules() {
  local h=${HOME#"$DISK_ROOT"} t=${TMPDIR:-/tmp}
  local dev=${PROJECT_ROOT#"$DISK_ROOT"}
  t=${t#"$DISK_ROOT"} t=${t%/} dev=${dev%/}   # a trailing slash would match nothing
  # /var/lib/containerd: under the containerd image store (the default of
  # current Docker) images live there, not in /var/lib/docker.
  printf '%s\t%s\t%s\n' \
    docker /var/lib/docker 1          docker /var/lib/containerd 1 \
    docker "${DOCKER_DATA%/}" 1 \
    docker "$h/.docker" 0             docker "$h/.local/share/docker" 1 \
    repos "$h/dev" 1                  repos "$dev" 1 \
    jetbrains "$h/.cache/JetBrains" 1 jetbrains "$h/.local/share/JetBrains" 1 \
    jetbrains "$h/.config/JetBrains" 1 \
    claude "$h/.claude" 1             claude "$h/.local/share/claude" 1 \
    claude "$h/.cache/claude" 1       claude "$h/.cache/claude-cli-nodejs" 0 \
    claude "/tmp/claude-$EUID" 0      claude "$t/claude-$EUID" 0 \
    toolchains "$h/.volta" 1          toolchains "$h/.local/share/mise" 1 \
    toolchains "$h/.local/share/uv" 1 toolchains "$h/.local/bin" 0 \
    toolchains "$h/go" 1              toolchains "$h/.rustup" 1 \
    toolchains "$h/.cargo" 1 \
    caches "$h/.cache" 1              caches "$h/.npm" 1 \
    caches "$h/go/pkg/mod" 0          caches "$t/node-compile-cache" 0 \
    caches /tmp/node-compile-cache 0 \
    home "$h" 1 \
    os /usr 1    os /var 2    os /etc 0    os /boot 0    os /opt 1 \
    os /snap 0   os /root 1 \
    other /tmp 1 other /var/tmp 1 other / 2
}

# Why growth stays that no vm-cleanup step would free: "path<TAB>reason", the
# longest matching path wins. $1: not empty if a running IDE blocks its steps. No entry means "no cleanup step": a candidate for
# one. So an entry must be true for everything below its path.
disk_reasons() {
  local tmp=${TMPDIR:-/tmp}; tmp=${tmp%/}
  # shellcheck disable=SC2088
  printf '%s\t%s\n' \
    "~/.cache/JetBrains" "${1:+indexes: only while the IDE is stopped; }IDE data, no cleanup step" \
    "~/.cache/JetBrains/RemoteDev" "the IDE itself, kept on purpose" \
    "~/.local/share/JetBrains" "plugins of current IDE versions, kept on purpose" \
    "~/.config/JetBrains" "IDE settings, kept on purpose" \
    "~/.claude/projects" "Claude Code session history, kept on purpose" \
    "~/.local/share/claude/versions" "current or running version, kept on purpose" \
    "/tmp/claude-$EUID" "sessions of the last days, kept on purpose" \
    "${tmp#"$DISK_ROOT"}/claude-$EUID" "sessions of the last days, kept on purpose" \
    "~/.volta/tools" "Node versions in use, kept on purpose" \
    "~/.local/share/mise/installs" "tool versions in use, kept on purpose" \
    "~/.cache/uv" "also used by venvs, or locked by a running uv" \
    "~/.cache/go-build" "has a step that can't run now" \
    "~/go/pkg/mod" "has a step that can't run now" \
    "~/.npm/_cacache" "has a step that can't run now" \
    /usr "installed packages" /opt "installed software" /boot "kernels" \
    /var/cache/apt "no cleanup step; sudo apt clean" \
    /var/log/journal "no cleanup step; sudo journalctl --vacuum-size=200M"
}

# stdin: paths vm-cleanup would delete. stdout: lines for DISK_COVERED. The
# crawl knows folders only, so a file is subtracted from its folder by size.
disk_covered() {
  local p real
  while IFS= read -r p; do
    real=$(readlink -f -- "$p") && [[ $real != *$'\t'* ]] || continue
    if [[ -L $p || ! -e $p ]]; then continue
    elif [[ -d $p ]]; then printf '@dir\t%s\t0\n' "${real#"$DISK_ROOT"}"
    else real=${real#"$DISK_ROOT"}
      printf '@file\t%s\t%s\n' "${real%/*}" "$(( $(stat -c %b -- "$p") / 2 ))"
    fi
  done
}

# Awk functions shared by the crawl and the detail views. First input file:
# disk_rules. find_rule(dir) returns the longest rule path containing dir.
# shellcheck disable=SC2016
DISK_AWK='
  function find_rule(p) {
    while (p != "" && !(p in area)) sub(/\/[^\/]*$/, "", p)
    return p == "" ? "/" : p
  }
  function group(p, rule, d,   rest, n, part, i, out) {   # rule path + d levels
    rest = substr(p, rule == "/" ? 2 : length(rule) + 2)
    out = rule
    n = split(rest, part, "/")
    for (i = 1; i <= n && i <= d; i++) out = (out == "/" ? "" : out) "/" part[i]
    return out
  }
  function covered(p) {
    while (p != "") { if (p in cov) return 1; sub(/\/[^\/]*$/, "", p) }
    return 0
  }
  function tilde(p) {
    return (p == home || index(p, home "/") == 1) ? "~" substr(p, length(home) + 1) : p
  }
  BEGIN { FS = OFS = "\t"; home = ENVIRON["AWK_HOME"]; root = ENVIRON["AWK_ROOT"] }
  NR == FNR && $1 == "@dir"  { cov[$2] = 1; ncov++; next }
  NR == FNR && $1 == "@file" { covfile[$2] += $3; next }
  NR == FNR { area[$2] = $1; depth[$2] = $3; next }
  # A directory name with a newline continues on a line without a size: its
  # size was on the first one, so the total stays right.
  !/^[0-9]+\t\// { next }
  { dir = substr($0, length($1) + 2); dir = substr(dir, length(root) + 1); if (dir == "") dir = "/"
    rule = find_rule(dir) }
'

# Run awk code on a crawl (stdin) with the functions above.
disk_awk() {
  AWK_HOME=${HOME#"$DISK_ROOT"} AWK_ROOT=$DISK_ROOT LC_ALL=C awk "$DISK_AWK$1" \
    <(disk_rules; [[ -z $DISK_COVERED ]] || cat "$DISK_COVERED") -
}

# The crawl: one line per directory, "KiB<TAB>path". -S: without its
# subdirectories, so sizes can be added up; -x: this filesystem only (like df).
# As root where possible: Docker and parts of /var are closed to the user.
disk_crawl() { "${DISK_SUDO[@]}" du -xSk -- "${DISK_ROOT:-/}" 2>/dev/null; }
disk_can_root() { sudo -n true 2>/dev/null; }

# stdin: disk_crawl. stdout per reported path: area, path, KiB, KiB of it that
# vm-cleanup would delete, KiB of it in node_modules.
disk_group() {
  disk_awk '
    { k = area[rule] OFS tilde(group(dir, rule, depth[rule])); sum[k] += $1
      if (ncov && covered(dir)) del[k] += $1
      if (dir ~ /\/node_modules(\/|$)/) nm[k] += $1 }
    END {
      for (d in covfile) { rule = find_rule(d); del[area[rule] OFS tilde(group(d, rule, depth[rule]))] += covfile[d] }
      for (k in sum) print k, sum[k], del[k] + 0, nm[k] + 0 }' | LC_ALL=C sort
}

# Value of a "# name<TAB>value" header line.
disk_header() { sed -n "s/^# $2\t//p" "$1" | head -1; }

# Growth in KiB as "+38.0 GiB" or "+120 MiB".
disk_signed() {
  LC_ALL=C awk -v k="$1" 'BEGIN { a = k < 0 ? -k : k; s = k < 0 ? "-" : "+"
    if (a >= 1048576) printf "%s%.1f GiB\n", s, a / 1048576; else printf "%s%d MiB\n", s, a / 1024 }'
}

disk_area_name() {
  case $1 in
    docker) echo Docker ;; repos) echo Repos ;; jetbrains) echo JetBrains ;;
    claude) echo "Claude Code" ;; toolchains) echo Toolchains ;; caches) echo Caches ;;
    home) echo "Home (rest)" ;; os) echo OS ;; other) echo Other ;; *) echo "$1" ;;
  esac
}

disk_ago() {   # epoch -> "3 days ago"
  local h=$(( ($(date +%s) - $1) / 3600 ))
  if   (( h < 1 ));  then echo "less than an hour ago"
  elif (( h < 48 )); then echo "$h h ago"
  else echo "$(( h / 24 )) days ago"; fi
}

# History: a header line with the column names, then one line per run.
disk_history_add() {  # $1 used, $2 crawl result
  mkdir -p "$(dirname "$DISK_HISTORY")"
  [[ -s $DISK_HISTORY ]] || { printf '#time\tused'; printf '\t%s' "${DISK_AREAS[@]}"; echo; } >"$DISK_HISTORY"
  LC_ALL=C awk -F'\t' -v t="$(date +%s)" -v used="$1" -v areas="${DISK_AREAS[*]}" '
    { s[$1] += $3 }
    END { n = split(areas, a, " "); line = t "\t" used
      for (i = 1; i <= n; i++) line = line "\t" (s[a[i]] + 0)
      print line }' "$2" >>"$DISK_HISTORY"
}

# Growth from history line $1 to line $2 as "+5.0 GiB (Docker +4.0 GiB, ...)":
# the three areas that changed most, if by 100 MiB or more. $3 = total: no areas.
disk_change() {
  local -a a b; local i d parts=
  IFS=$'\t' read -ra a <<<"$1"; IFS=$'\t' read -ra b <<<"$2"
  [[ ${3:-} == total ]] || while read -r _ i d; do
    parts+="${parts:+, }$(disk_area_name "${DISK_AREAS[i]}") $(disk_signed "$d")"
  done < <(for i in "${!DISK_AREAS[@]}"; do
      d=$(( ${b[i+2]:-0} - ${a[i+2]:-0} ))
      (( ${d#-} >= 102400 )) && echo "${d#-} $i $d"
    done | sort -rn | head -3)
  echo "$(disk_signed $(( b[1] - a[1] )))${parts:+ ($parts)}"
}

# Newest run at least $1 seconds old. The VM clock can be wrong after the host
# slept, so runs "from the future" are skipped.
disk_history_find() {
  [[ -r $DISK_HISTORY ]] || return 0
  LC_ALL=C awk -F'\t' -v max=$(( $(date +%s) - $1 )) \
    '/^[0-9]+(\t[0-9]+)+$/ && $1 <= max && $1 >= best { best = $1; line = $0 } END { if (line) print line }' "$DISK_HISTORY"
}

# One line for doctor and vm-cleanup: the growth as of now (from df), and the
# areas behind it as of the last devbox-disk run, since only a crawl can tell.
# Returns 1 without a baseline.
disk_line() {
  local base age area kib used last parts=
  base=$(disk_header "$DISK_BASELINE" used_kib 2>/dev/null)
  [[ $base =~ ^[0-9]+$ ]] || { echo "no disk baseline ($DISK_BASELINE)"; return 1; }
  used=$(disk_used)
  printf '%s since baseline' "$(disk_signed $(( used - base )))"
  age=$(disk_header "$DISK_LAST" time 2>/dev/null)
  [[ $age =~ ^[0-9]+$ ]] || { echo " (devbox-disk shows where)"; return; }
  while IFS=$'\t' read -r area kib; do
    parts+="$(disk_area_name "$area") $(disk_signed "$kib"), "
  done < <(LC_ALL=C awk -F'\t' -v OFS='\t' '
      /^#/ { next }
      NR == FNR { d[$1] -= $3; next }
      { d[$1] += $3 }
      END { for (a in d) if (d[a] >= 102400) print a, d[a] }' "$DISK_BASELINE" "$DISK_LAST" \
    | sort -t $'\t' -k2,2nr | head -3)
  age=$(disk_ago "$age")
  # A lot changed since (a cleanup, a build): the areas no longer add up.
  last=$(disk_header "$DISK_LAST" used_kib)
  [[ $last =~ ^[0-9]+$ ]] && (( used - last >= 1048576 || last - used >= 1048576 )) \
    && age+=", $(disk_signed $(( used - last ))) since then"
  echo " (${parts}devbox-disk ran $age)"
}
