# shellcheck shell=bash
# Claude Code: session temp dirs and installed versions.

test_claude_tmp_removes_idle_entries_and_keeps_fresh_ones() {
  fixture_claude_tmp
  local c=$SB/tmp/claude-$EUID
  run_vmc --apply
  assert_rc 0
  assert_out_has "==> Claude Code temp idle 3d+ (3 entries)"
  assert_gone "$c/-home-dev-proj/idle-sess" "$c/-home-dev-gone" "$c/stray.txt"
  assert_exists "$c/-home-dev-proj/fresh-sess/scratchpad/wip.md"
  assert_out_lacks "could not be removed"
}

test_claude_tmp_removes_project_dirs_it_empties() {
  local c=$SB/tmp/claude-$EUID
  mkfile "$c/-home-dev-old/sess/x"
  find "$c/-home-dev-old" -exec touch -h -d '10 days ago' {} +
  run_vmc --apply
  assert_gone "$c/-home-dev-old"
  assert_exists "$c"
}

test_claude_tmp_keep_days_from_config() {
  fixture_claude_tmp
  echo "CLAUDE_TMP_KEEP_DAYS=30" >"$SB/home/.config/devbox/vm-cleanup.conf"
  run_vmc
  assert_out_lacks "Claude Code temp"
}

# Needs another owner than the test user: a container writes root-owned dirs,
# as helm/terraform in Docker do. Uses the real Docker daemon for the fixture
# only; the script still runs in the sandbox with its stubs.
test_claude_tmp_reports_root_owned_dirs_and_removes_the_rest() {
  type -P docker >/dev/null && docker image inspect alpine >/dev/null 2>&1 || skip "needs docker + alpine image"
  local c=$SB/tmp/claude-$EUID s
  s=$c/-home-dev-proj/sess/scratchpad
  mkfile "$s/mine.txt"
  docker run --rm -v "$s:/s" alpine sh -c \
    'mkdir -p /s/charts/loki /s/emptyroot && echo x >/s/charts/loki/t && echo y >/s/rootfile && find /s -exec touch -t 202601010000 {} +' \
    || skip "docker run failed"
  CLEANUP+=("docker run --rm -v '$s:/s' alpine rm -rf /s/charts /s/emptyroot /s/rootfile >/dev/null 2>&1")
  find "$c" -user "$EUID" -exec touch -h -d '10 days ago' {} +
  run_vmc --apply
  assert_rc 0
  assert_out_has "left: 1 root-owned dirs (written by Docker containers)"
  assert_out_has "note: 1 root-owned dirs in idle Claude temp"
  assert_gone "$s/mine.txt" "$s/emptyroot" "$s/rootfile"      # removable without sudo
  assert_exists "$s/charts/loki/t"
}

test_claude_versions_keep_current_newer_and_running() {
  fixture_claude_versions; fixture_claude_running
  local v=.local/share/claude/versions
  run_vmc --apply
  assert_out_has "==> old Claude Code versions (1; 2.1.12 kept)"
  assert_gone $v/2.1.1
  assert_exists $v/2.1.10 $v/2.1.12 $v/2.1.13       # running (2.1.1 ≠ 2.1.10), current, newer
  assert_out_has "claude                             2.1.12 (Claude Code)"
}

test_claude_versions_untouched_without_the_native_launcher() {
  fixture_claude_versions
  ln -sfn /usr/lib/node_modules/claude "$SB/home/.local/bin/claude"   # e.g. an npm install
  run_vmc
  assert_out_lacks "old Claude Code versions"
}

# chmod -R follows a symlink given as an argument; the cleanup must not make
# the target (here a project) writable, nor delete it.
test_claude_tmp_symlink_entry_leaves_its_target_alone() {
  local c=$SB/tmp/claude-$EUID p=$SB/home/dev/shop
  mkfile "$p/src/main.go"; chmod 444 "$p/src/main.go"; chmod 555 "$p/src"
  mkdir -p "$c"; ln -s "$p" "$c/shop-link"; touch -h -d '10 days ago' "$c/shop-link"
  run_vmc --apply
  assert_rc 0
  assert_gone "$c/shop-link"
  assert_eq "$(stat -c '%A' "$p/src" "$p/src/main.go" | tr '\n' ' ')" "dr-xr-xr-x -r--r--r-- "
  assert_exists "$p/src/main.go"
  chmod u+w "$p/src"
}
