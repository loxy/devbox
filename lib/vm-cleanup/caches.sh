# shellcheck shell=bash
# Package-manager, toolchain and build caches. Sourced by bin/vm-cleanup.

scan_npm() {
  have npm || return 0
  # content-v2 at top level is a legacy cache layout `npm cache clean` ignores.
  add npm safe "npm + npx caches" "$(size ~/.npm/_cacache ~/.npm/_npx ~/.npm/content-v2)" \
    ~/.npm/_cacache ~/.npm/_npx ~/.npm/content-v2
}
run_npm() { npm cache clean --force; rm -rf "$HOME"/.npm/_npx/* "$HOME"/.npm/content-v2; }

scan_gobuild() {
  have go || return 0
  add gobuild safe "Go build + test cache" "$(size ~/.cache/go-build)" ~/.cache/go-build
}
run_gobuild() { go clean -cache -testcache -fuzzcache; }

# Node's compile cache: one dir per Node version ever run, rebuilt on demand.
scan_node_compile_cache() {
  local dir=${NODE_COMPILE_CACHE:-$TMP/node-compile-cache}
  NODE_CC_DIRS=("$dir"/*)
  (( ${#NODE_CC_DIRS[@]} )) || return 0
  add nodecc safe "Node compile cache (${#NODE_CC_DIRS[@]} versions)" "$(size "$dir")" "${NODE_CC_DIRS[@]}"
}
run_nodecc() { rm -rf "${NODE_CC_DIRS[@]}"; }

# JVM crash leftovers (IntelliJ OOM heap dumps can be several GB each).
scan_crash_dumps() {
  CRASH_DUMPS=(~/java_error_in_*.hprof ~/java_error_in_*.log ~/hs_err_pid*.log)
  (( ${#CRASH_DUMPS[@]} )) || return 0
  add crashdump safe "JVM crash dumps in ~ (${#CRASH_DUMPS[@]} files)" "$(size "${CRASH_DUMPS[@]}")" "${CRASH_DUMPS[@]}"
}
run_crashdump() { rm -f "${CRASH_DUMPS[@]}"; }

# Run from ~: uv is a mise shim, and a project dir can pin another uv version
# or its own cache-dir.
scan_uv() {
  local dir free
  have uv && dir=$(cd ~ && uv cache dir 2>/dev/null) && [[ -d $dir ]] || return 0
  # uv hard-links cache files into venvs; those stay on disk after a clean, so
  # count only files nothing else links to, and skip the step below 1 MB.
  free=$(find "$dir" -type f -links 1 -printf '%b\n' 2>/dev/null | awk '{s += $1} END {print s * 512}')
  (( free >= 1048576 )) || return 0
  # Every `uv run`/`uvx` (e.g. an MCP server) holds the cache lock for its whole
  # life, and `uv cache clean` would wait for it. Skip instead, also if one
  # starts before the step runs.
  UV_LOCK=$dir/.lock
  if uv_locked; then
    note "uv cache skipped: a running uv process (uv run, uvx) holds it"
  else
    add uv safe "uv cache (files shared with venvs stay)" "$(numfmt --to=iec "$free")" "$dir"
  fi
}
uv_locked() { [[ -e $UV_LOCK ]] && ! flock -n "$UV_LOCK" true 2>/dev/null; }
run_uv() {
  cd ~ || return
  if uv_locked; then
    echo '    skipped: a running uv process (uv run, uvx) holds the cache'; return 0
  fi
  timeout 120 uv cache clean
}

# Node headers for native addons; re-downloaded by the next native build.
scan_node_gyp() {
  [[ -d ~/.cache/node-gyp ]] || return 0
  add nodegyp safe "node-gyp headers" "$(size ~/.cache/node-gyp)" ~/.cache/node-gyp
}
run_nodegyp() { rm -rf "$HOME"/.cache/node-gyp; }

scan_gomod() {
  have go || return 0
  add gomod deep "Go module cache (re-downloads on next build)" "$(size ~/go/pkg/mod)" ~/go/pkg/mod
}
run_gomod() { go clean -modcache; }

# Toolchain versions no tracked mise config references; reinstalled on demand.
scan_mise() {
  local dirs=()
  have mise || return 0
  mapfile -t dirs < <(cd / && mise prune --dry-run 2>&1 | sed -n 's|.*remove ~|'"$HOME"'|p')
  (( ${#dirs[@]} )) || return 0
  add mise deep "unused mise tool versions (${#dirs[@]})" "$(size "${dirs[@]}")" "${dirs[@]}"
}
run_mise() { cd / && mise prune -y; }

# Node versions Volta must keep: the default, versions tools were installed
# with, and every `volta.node` pin in a package.json under $PROJECT_ROOT.
# Lines starting with "!" mean the set is incomplete and nothing may be removed.
volta_needed() {
  local list f pin
  if ! list=$(volta list all --format plain 2>/dev/null) \
     || ! grep -qE 'node@[0-9.]+ \(default\)' <<<"$list"; then
    echo "!volta list failed or shows no default node"; return
  fi
  grep -oE 'node@[0-9.]+ \(default\)|/ node@[0-9.]+' <<<"$list" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+'
  have jq || { echo "!jq not installed"; return; }
  # One jq per file: a single unparseable package.json must not hide later pins.
  while IFS= read -r -d '' f; do
    if pin=$(jq -r 'if type == "object" then (.volta.node? // empty) else empty end' "$f" 2>/dev/null); then
      [[ -n $pin ]] && echo "$pin"
    else
      echo "!unreadable ${f#"$HOME"/}"
    fi
  done < <(find "$PROJECT_ROOT" -name node_modules -prune -o -name package.json -print0 2>/dev/null)
}

# Only unpacked runtimes go. inventory/node-v*-npm are metadata Volta needs to
# start node — never delete those. Pinned versions re-download on demand.
scan_volta() {
  local needed d
  have volta && [[ -d ~/.volta/tools/image/node ]] || return 0
  needed=$(volta_needed)
  if grep -q '^!' <<<"$needed"; then
    note "Volta step skipped: $(grep -m1 '^!' <<<"$needed" | cut -c2-)"
    return 0
  fi
  VOLTA_OLD=()
  for d in ~/.volta/tools/image/node/*/; do
    d=${d%/}
    grep -qxF "${d##*/}" <<<"$needed" || VOLTA_OLD+=("$d")
  done
  (( ${#VOLTA_OLD[@]} )) || return 0
  add volta deep "unused Volta node versions: ${VOLTA_OLD[*]##*/}" "$(size "${VOLTA_OLD[@]}")" "${VOLTA_OLD[@]}"
}
run_volta() { rm -rf "${VOLTA_OLD[@]}"; rm -f "$HOME"/.volta/tools/inventory/node/*.tar.gz; }
