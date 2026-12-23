# shellcheck shell=bash
# Package-manager, toolchain and build caches.

test_npm_clears_cache_npx_and_legacy_layout() {
  fixture_caches
  run_vmc --apply
  assert_called "npm cache clean --force"
  assert_gone .npm/_cacache .npm/_npx/abc .npm/content-v2
}

test_node_compile_cache_and_crash_dumps_and_node_gyp() {
  fixture_caches
  run_vmc --apply
  assert_gone "$SB/tmp/node-compile-cache/v20" java_error_in_idea_1.hprof .cache/node-gyp
}

test_uv_cleans_from_home() {
  fixture_caches; mkdir -p "$SB/home/dev/proj"
  run_vmc --apply
  assert_called "uv cache clean"
  assert_gone .cache/uv/archive
  assert_eq "$(cat "$SB/uv-cwd")" "$SB/home"
}

# Holds uv's cache lock the way a running `uv run`/`uvx` does: the test shell
# keeps the file locked through an open descriptor until release_uv_lock.
hold_uv_lock() {
  exec {UV_LOCK_FD}>"$SB/home/.cache/uv/.lock"
  flock -n "$UV_LOCK_FD" || fail "could not take the uv lock"
}
release_uv_lock() { exec {UV_LOCK_FD}>&-; }

test_uv_skipped_while_a_uv_process_holds_the_lock() {
  fixture_caches
  hold_uv_lock
  run_vmc --apply
  release_uv_lock
  assert_rc 0
  assert_out_has "note: uv cache skipped: a running uv process (uv run, uvx) holds it"
  assert_not_called "uv cache clean"
  assert_exists .cache/uv/archive/x
}

# secs: SECONDS counts clock ticks, so an instant step can read 1.
test_uv_run_skips_if_the_lock_is_taken_after_the_scan() {
  fixture_caches
  hold_uv_lock
  local out; out=$(in_sandbox 'UV_LOCK=$HOME/.cache/uv/.lock; time_start=$SECONDS; run_uv; echo "rc=$? secs=$((SECONDS - time_start))"')
  release_uv_lock
  [[ $out == *"skipped: a running uv process"*"rc=0 secs="[01] ]] || fail "got: $out"
  assert_not_called "uv cache clean"
}

test_uv_below_1mb_is_not_offered() {
  mkfile "$SB/home/.cache/uv/archive/small" 1000
  run_vmc
  assert_out_lacks "uv cache"
}

test_volta_keeps_default_tool_and_pinned_versions() {
  fixture_volta
  run_vmc --apply --deep
  assert_out_has "==> unused Volta node versions: 16.0.0"
  assert_gone .volta/tools/image/node/16.0.0 .volta/tools/inventory/node/node-v16.0.0-linux-arm64.tar.gz
  assert_exists .volta/tools/image/node/22.0.0 .volta/tools/image/node/20.0.0 .volta/tools/image/node/18.0.0
  assert_exists .volta/tools/inventory/node/node-v22.0.0-npm      # metadata Volta needs to start node
}

test_volta_skipped_when_a_package_json_is_unreadable() {
  fixture_volta
  echo '{ broken' >"$SB/home/dev/app/package.json"
  run_vmc --apply --deep
  assert_out_has "note: Volta step skipped: unreadable dev/app/package.json"
  assert_exists .volta/tools/image/node/16.0.0
}

test_volta_skipped_without_a_default_node() {
  fixture_volta
  echo 'runtime node@18.0.0' >"$SB/volta-list"
  run_vmc --deep
  assert_out_has "note: Volta step skipped: volta list failed or shows no default node"
}

test_volta_ignores_node_modules() {
  fixture_volta
  mkdir -p "$SB/home/dev/app/node_modules/x"
  echo '{ broken' >"$SB/home/dev/app/node_modules/x/package.json"
  run_vmc --deep
  assert_out_has "would: unused Volta node versions: 16.0.0"
}

test_mise_prunes_unused_versions() {
  fixture_caches
  run_vmc --apply --deep
  assert_called "mise prune -y"
  assert_gone .local/share/mise/installs/go/1.20
}

test_go_module_cache_is_deep() {
  fixture_caches
  run_vmc --apply
  assert_exists go/pkg/mod
  run_vmc --apply --deep
  assert_called "go clean -modcache"
  assert_gone go/pkg/mod
}
