# shellcheck shell=bash
# Driver: arguments, tiers, dry run, apply, -i, failures, health check, log.

test_dry_run_lists_safe_steps_and_changes_nothing() {
  fixture_all
  local files; files=$(sandbox_state | sed '/^--- calls/,$d')
  run_vmc
  assert_rc 0
  assert_out_has "Dry run — pass --apply"
  assert_out_has "would: npm + npx caches"
  assert_out_has "would: Claude Code temp idle 3d+"
  assert_out_lacks "would: Go module cache"          # deep
  assert_eq "$(sandbox_state | sed '/^--- calls/,$d')" "$files"
  assert_not_called "npm cache clean"
  assert_not_called "docker image prune"
  assert_gone .local/state/vm-cleanup.log
}

test_deep_dry_run_lists_deep_steps() {
  fixture_all
  run_vmc --deep
  assert_out_has "would: Go module cache"
  assert_out_has "would: unused Volta node versions: 16.0.0"
  assert_out_has "would: JetBrains indexes + caches"
  assert_exists go/pkg/mod
}

test_apply_runs_safe_tier_only_and_logs() {
  fixture_all
  run_vmc --apply
  assert_rc 0
  assert_gone .npm/_cacache .cache/go-build java_error_in_idea_1.hprof .cache/node-gyp
  assert_exists go/pkg/mod .volta/tools/image/node/16.0.0 .cache/JetBrains/IntelliJIdea2026.3/index
  assert_called "docker image prune -f"
  assert_not_called "docker volume prune"
  grep -q 'steps: npm buildkit crossbuild images gobuild nodecc claudetmp crashdump claudever uv nodegyp$' \
    "$SB/home/.local/state/vm-cleanup.log" || fail "log line: $(cat "$SB/home/.local/state/vm-cleanup.log")"
}

test_apply_deep_runs_everything() {
  fixture_all
  run_vmc --apply --deep
  assert_rc 0
  assert_gone go/pkg/mod .volta/tools/image/node/16.0.0 .local/share/mise/installs/go/1.20
  assert_called "docker volume prune -f --filter all=false"
  assert_called "mise prune -y"
  assert_out_has "Health check:"
}

test_failing_step_continues_and_exits_1() {
  fixture_all; touch "$SB/go-fails"
  run_vmc --apply
  assert_rc 1
  assert_out_has "==> Go build + test cache"
  assert_out_has "(failed, continuing)"
  assert_gone .cache/node-gyp                         # later steps still ran
  grep -q 'gobuild! .*FAILURES: 1$' "$SB/home/.local/state/vm-cleanup.log" \
    || fail "log line: $(cat "$SB/home/.local/state/vm-cleanup.log")"
}

test_health_check_reports_missing_keep_image() {
  fixture_all; sed -i '/keep-me/d' "$SB/docker/names"
  run_vmc --apply
  assert_rc 1
  assert_out_has "keep-me:latest                     MISSING"
  assert_out_has "1 failure(s) — see above."
}

test_unknown_argument_exits_2() {
  run_vmc --bogus
  assert_rc 2
  assert_out_has "unknown argument: --bogus"
}

test_help_prints_usage_without_scanning() {
  run_vmc -h
  assert_rc 0
  assert_out_has "vm-cleanup --apply --deep"
  assert_out_has "Per-machine settings:"
  [[ ! -s $SB/calls ]] || fail "help ran commands: $(cat "$SB/calls")"
}

test_nothing_to_clean() {
  rm "$SB/stubs/docker" "$SB/stubs/npm" "$SB/stubs/go"   # their steps register whenever the tool exists
  run_vmc
  assert_rc 0
  assert_out_has "Nothing to clean."
}

test_runs_through_a_symlink_from_elsewhere() {
  fixture_caches
  mkdir -p "$SB/home/.local/bin"; ln -s "$VMC" "$SB/home/.local/bin/vm-cleanup"
  VMC=$SB/home/.local/bin/vm-cleanup run_vmc
  assert_rc 0
  assert_out_has "would: npm + npx caches"
}

test_interactive_needs_a_terminal() {
  fixture_caches; touch "$SB/no-tty"
  run_vmc -i
  assert_rc 2
  assert_out_has "-i needs a terminal and whiptail"
}

test_interactive_cancel_changes_nothing() {
  fixture_all                               # no answer file: whiptail "Cancel"
  run_vmc -i
  assert_rc 0
  assert_out_has "Cancelled."
  assert_exists .npm/_cacache
}

test_interactive_runs_only_ticked_steps() {
  fixture_all
  echo "npm gomod" >"$SB/whiptail-main"
  run_vmc -i
  assert_rc 0
  assert_gone .npm/_cacache go/pkg/mod
  assert_exists .cache/go-build .cache/node-gyp     # safe, but unticked
  assert_out_has "Health check:"
}

test_interactive_marks_safe_tier_preselected() {
  fixture_all
  echo "npm" >"$SB/whiptail-main"
  run_vmc -i
  grep -q 'npm npm + npx caches .* ON buildkit' "$SB/calls" || fail "npm not ON"
  grep -q 'gomod Go module cache (re-downloads on next build) .* OFF' "$SB/calls" || fail "gomod not OFF"
}

# A copied (not linked) script has no modules next to it: say so and stop.
test_missing_modules_fail_clearly() {
  mkdir -p "$SB/copy"; cp "$VMC" "$SB/copy/vm-cleanup"
  VMC=$SB/copy/vm-cleanup run_vmc
  assert_rc 2
  assert_out_has "vm-cleanup: can't load"
  assert_out_lacks "command not found"
}

# Hooks replace process access. Outside a sandbox (HOME not next to the hooks
# file) a stray VMC_TEST_HOOKS would blind the IDE checks: refuse to run.
test_test_hooks_refused_outside_a_sandbox() {
  fixture_caches
  mkdir -p "$SB/elsewhere"; cp "$SB/hooks.sh" "$SB/elsewhere/hooks.sh"
  env -i HOME="$SB/home" TMPDIR="$SB/tmp" PATH="$SB/stubs:$SB/sys" SB="$SB" \
    VMC_TEST_HOOKS="$SB/elsewhere/hooks.sh" "$SB/sys/bash" "$VMC" --apply >"$SB/out" 2>&1
  echo $? >"$SB/rc"
  assert_rc 2
  assert_out_has "VMC_TEST_HOOKS is set outside a test sandbox"
  assert_exists .npm/_cacache
}
