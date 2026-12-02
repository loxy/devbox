# shellcheck shell=bash
# JetBrains: IDE detection (fake processes only), indexes, old backends/versions.

dist() { echo "$SB/home/.cache/JetBrains/RemoteDev/dist/a_idea-2026.3"; }

test_ide_detected_by_executable_not_command_line() {
  fixture_jetbrains
  fake_procs <<EOF
9000010 1 $(dist)/bin/remote-dev-server remote-dev-serv 1:00 remote-dev-server run /p
9000011 9000010 $(dist)/bin/fsnotifier fsnotifier 1:00 fsnotifier
9000020 1 /opt/idea/bin/idea idea 1:00 idea
9000030 1 /opt/jdk/bin/java java 1:00 java -cp x com.intellij.idea.Main
9000040 1 $(dist)/jbr/bin/java java 1:00 java org.gradle.launcher.daemon.bootstrap.GradleDaemon
9000050 1 /usr/bin/bash bash 1:00 bash -c grep remote-dev-server com.intellij.idea.Main RemoteDev
EOF
  assert_eq "$(in_sandbox 'ide_procs' | cut -d' ' -f1 | tr '\n' ' ')" "9000010 9000011 9000020 9000030 "
}

test_ide_detected_through_a_symlinked_dist() {
  fixture_jetbrains
  local c=$SB/home/.cache
  mv "$c" "$SB/home/real-cache"; ln -s "$SB/home/real-cache" "$c"
  echo "9000010 1 $SB/home/real-cache/JetBrains/RemoteDev/dist/a_idea-2026.3/bin/fsnotifier fsnotifier 1:00 fsnotifier" \
    | fake_procs
  assert_eq "$(in_sandbox 'ide_procs' | cut -d' ' -f1)" "9000010"
}

test_backend_project_and_uptime() {
  fixture_jetbrains
  fake_procs <<EOF
9000010 1 $(dist)/bin/remote-dev-server x 3-01:02:03 remote-dev-server run /home/dev/shop/
9000020 1 $(dist)/bin/remote-dev-server x 05:02:03 remote-dev-server run /home/dev/api
9000030 1 $(dist)/bin/remote-dev-server x 07:09 remote-dev-server
EOF
  assert_eq "$(in_sandbox 'ide_backends')" "$(printf '9000010\tshop\t3d\n9000020\tapi\t5h\n9000030\t?\t7m')"
}

test_dependents_count_sessions_not_subagents() {
  fixture_backend_running
  assert_eq "$(in_sandbox 'ide_dependents')" "1 Claude session, 2 terminal shells"
  fake_procs <<EOF
9000010 1 $(dist)/bin/remote-dev-server x 1:00 remote-dev-server run /p
EOF
  assert_eq "$(in_sandbox 'ide_dependents')" ""
}

test_backend_running_blocks_index_steps_and_explains() {
  fixture_all; fixture_backend_running
  run_vmc --apply --deep
  assert_rc 0
  assert_out_has "note: JetBrains indexes skipped: backend still running (shop, up 2d), closing Gateway doesn't stop it. Stop it via Gateway ⋮ > Stop IDE Backend or kill 9000101, which also ends what runs in its terminal: 1 Claude session, 2 terminal shells"
  assert_out_lacks "JetBrains indexes + caches"
  assert_out_lacks "old JetBrains backend versions"
  assert_exists .cache/JetBrains/IntelliJIdea2026.3/index .cache/JetBrains/RemoteDev/dist/b_idea-2026.2
  assert_out_has "==> previous JetBrains IDE versions"   # safe while connected
}

test_no_backend_cleans_indexes_old_dist_and_old_versions() {
  fixture_jetbrains
  run_vmc --apply --deep
  local c=.cache/JetBrains
  assert_gone $c/IntelliJIdea2026.3/index $c/IntelliJIdea2026.3/caches $c/IntelliJIdea2026.3/log
  assert_exists $c/IntelliJIdea2026.3/LocalHistory/x                   # user data
  assert_gone $c/RemoteDev/dist/b_idea-2026.2
  assert_exists $c/RemoteDev/dist/a_idea-2026.3                        # newest backend
  assert_gone $c/IntelliJIdea2025.3 .local/share/JetBrains/IntelliJIdea2025.3
  assert_exists .local/share/JetBrains/IntelliJIdea2026.3/plugins/x
}

test_old_dist_kept_while_a_daemon_runs_from_it() {
  fixture_jetbrains
  echo "9000040 1 $SB/home/.cache/JetBrains/RemoteDev/dist/b_idea-2026.2/jbr/bin/java java 1:00 java GradleDaemon" \
    | fake_procs
  run_vmc --apply --deep
  assert_out_lacks "old JetBrains backend versions"
  assert_exists .cache/JetBrains/RemoteDev/dist/b_idea-2026.2
  assert_gone .cache/JetBrains/IntelliJIdea2026.3/index     # a daemon is not the IDE
}

test_ide_connecting_mid_run_skips_index_steps() {
  fixture_all
  # The IDE starts while the run is under way (during the npm step).
  echo "echo '9000010 1 $(dist)/bin/remote-dev-server x 00:01 remote-dev-server run /p' >\"\$SB/procs\"" \
    >"$SB/npm-hook"
  run_vmc --apply --deep
  assert_rc 0
  grep -A1 -F '==> JetBrains indexes + caches (backend kept)' "$SB/out" \
    | grep -qF 'skipped: JetBrains backend is running (stop it via Gateway ⋮ > Stop IDE Backend)' \
    || fail "index step not skipped" "$(_out_tail)"
  assert_exists .cache/JetBrains/IntelliJIdea2026.3/index .cache/JetBrains/RemoteDev/dist/b_idea-2026.2
}

# An IDE installed outside the Gateway dist (Toolbox, /opt) on an older version:
# its caches and plugins must survive while it runs.
test_old_versions_keep_a_running_local_ide() {
  fixture_jetbrains
  mkdir -p "$SB/opt/idea/bin"
  echo '{"productCode":"IU","dataDirectoryName":"IntelliJIdea2025.3"}' >"$SB/opt/idea/product-info.json"
  echo "9000020 1 $SB/opt/idea/bin/idea idea 1:00 idea" | fake_procs
  run_vmc --apply --deep
  assert_out_lacks "previous JetBrains IDE versions"
  assert_exists .cache/JetBrains/IntelliJIdea2025.3 .local/share/JetBrains/IntelliJIdea2025.3/plugins/x
}

test_old_versions_skipped_while_an_unknown_ide_runs() {
  fixture_jetbrains
  echo "9000030 1 /opt/jdk/bin/java java 1:00 java -cp x com.intellij.idea.Main" | fake_procs
  run_vmc --apply --deep
  assert_out_has "note: previous JetBrains IDE versions skipped: a JetBrains IDE is running whose version can't be told"
  assert_exists .local/share/JetBrains/IntelliJIdea2025.3/plugins/x
}

# The index steps are deep-tier: a safe-tier run (cron) must not suggest
# stopping the backend, which would end the Claude sessions in its terminal.
test_backend_note_only_when_the_index_steps_could_run() {
  fixture_all; fixture_backend_running
  run_vmc --apply
  assert_out_lacks "JetBrains indexes skipped"
  run_vmc --deep
  assert_out_has "note: JetBrains indexes skipped"
  touch "$SB/whiptail-main"; run_vmc -i     # empty answer: nothing selected
  grep -q 'JetBrains indexes skipped' "$SB/calls" || fail "note missing from the checklist"
}
