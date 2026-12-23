# shellcheck shell=bash
# devbox-disk: areas, growth, missing root access, baseline; the short line in
# vm-cleanup and devbox-doctor.

# 3 MB in both Docker roots, an IDE cache, a repo and a folder no rule knows.
fixture_disk() {
  mkfile "$SB/var/lib/containerd/snapshots/1/x" 3145728
  mkfile "$SB/var/lib/docker/volumes/db/x" 3145728
  mkfile "$SB/home/dev/shop/src/x" 3145728
  mkfile "$SB/home/dev/shop/web/node_modules/a/x" 6291456
  mkfile "$SB/home/.cache/JetBrains/RemoteDev/x" 3145728
  mkfile "$SB/srv/surprise/x" 3145728
}
LAST=.local/state/devbox/disk-last.tsv
area_kib() { awk -F'\t' -v a="$1" '$1 == a { print $3 }' "$SB/home/$LAST"; }

test_disk_report_names_growth_by_area_and_path() {
  fixture_disk
  run_disk --all
  assert_rc 0
  assert_out_has "+5.0 GiB since baseline (5.0 GiB → 10.0 GiB used)"
  assert_out_has "/var/lib/containerd/snapshots"
  assert_out_has "/var/lib/docker/volumes"
  assert_out_has "~/dev/shop"
  assert_out_has "/srv/surprise"                     # no rule knows it: still named
}

test_disk_counts_every_directory_once() {
  fixture_disk
  run_disk
  local sum real
  sum=$(awk -F'\t' '!/^#/ { s += $3 } END { print s }' "$SB/home/$LAST")
  real=$(du -xsk "$SB" | cut -f1)
  (( sum > real - 200 && sum < real + 200 )) || fail "areas add up to $sum KiB, the disk has $real"
  (( $(area_kib jetbrains) >= 3072 )) || fail "JetBrains: $(area_kib jetbrains)"
  (( $(area_kib caches) < 1024 )) || fail "JetBrains also counted as caches"
}

test_disk_subtracts_the_baseline_per_path() {
  fixture_disk
  printf 'docker\t/var/lib/docker/volumes\t204800\n' >>"$SB/baseline.tsv"
  run_disk
  grep -qE '/var/lib/docker/volumes +-19[0-9] MiB' "$SB/out" || fail "no shrinkage" "$(cat "$SB/out")"
}

test_disk_without_root_says_docker_is_missing() {
  fixture_disk; touch "$SB/no-sudo"
  run_disk
  assert_rc 0
  assert_out_has "NOT MEASURED: Docker"
  grep -qE '^Docker +0 MiB +\? +unknown' "$SB/out" || fail "Docker shown as a number" "$(cat "$SB/out")"
  assert_gone "$LAST"                                # no wrong split for the short line
}

test_disk_reports_growth_no_folder_explains() {
  run_disk
  grep -qE '^Not in folders .*\+5\.0 GiB' "$SB/out" || fail "gap not shown" "$(cat "$SB/out")"
}

# Real sizes from Docker, not the "of 2GB" in vm-cleanup's hint: only private,
# old, unused build cache goes, dangling images and unused anonymous volumes.
fixture_docker_df() {
  fixture_docker
  mkfile "$SB/var/lib/docker/data" 210239488   # 200.5 MiB: folders have no size on some file systems
  local now old; now=$(date -u '+%F %T'); old=$(date -u -d '10 days ago' '+%F %T')
  jq -n --slurpfile images "$SB/docker/images.json" --arg now "$now.1 +0000 UTC" --arg old "$old.1 +0000 UTC" '
    def cache(size; shared; used; at): {Size: size, Shared: shared, InUse: used, LastUsedAt: at, CreatedAt: $old};
    {Images: $images[0], Containers: [{Size: "20MB"}],
     Volumes: [{Name: "db", Links: "0", Size: "30MB"}, {Name: ("a" * 64), Links: "0", Size: "5MB"},
               {Name: ("b" * 64), Links: "1", Size: "7MB"}],
     BuildCache: [cache("90MB"; "true"; "false"; $old), cache("11MB"; "false"; "false"; $old),
                  cache("3MB"; "false"; "false"; ""), cache("13MB"; "false"; "false"; $now), cache("2MB"; "false"; "true"; $old)]}
  ' >"$SB/docker/df.json"
  sed -i 's/echo "Build Cache 2GB"/printf "%s\\n" "Images 60MB" "Build Cache 119MB"/' "$SB/stubs/docker"
}

test_disk_estimates_what_cleanup_frees() {
  fixture_docker_df; fixture_caches
  mkfile "$SB/home/.cache/node-gyp/20.0.0/x" 5242880
  run_disk --all
  # 11+3 MB cache, 10 MB dangling image, 5 MB volume, crossbuilder 3 GB capped at 2 GB: more than there is
  grep -qE '^Docker .*up to 200 MiB' "$SB/out" || fail "Docker estimate" "$(cat "$SB/out")"
  grep -qE '^Caches .*up to [0-9]+ MiB' "$SB/out" || fail "cache estimate" "$(cat "$SB/out")"
  sed -i 's/^CROSSBUILDER=.*/CROSSBUILDER=/' "$SB/home/.config/devbox/vm-cleanup.conf"
  run_disk --all
  grep -qE '^Docker .*up to 27 MiB' "$SB/out" || fail "Docker estimate" "$(cat "$SB/out")"
  assert_out_lacks "cannot tell"
  assert_exists .cache/node-gyp go/pkg/mod
}

test_disk_estimate_without_docker_details() {
  fixture_caches; rm "$SB/sys/jq"
  sed -i 's/^  "images -qf dangling=true").*/  "images -qf dangling=true") echo abc ;;/' "$SB/stubs/docker"
  run_disk
  assert_rc 0
  assert_out_has "plus Docker leftovers whose size it cannot tell"
}

# A new vm-cleanup step must be assigned to an area in devbox-disk.
test_disk_knows_every_cleanup_step() {
  local id ids
  ids=$(cat "$REPO_DIR"/lib/vm-cleanup/*.sh | grep -oE '\badd [a-z]+ (safe|deep)' | cut -d' ' -f2 | sort -u)
  [[ -n $ids ]] || fail "no steps found"
  eval "$(sed -n '/^step_area() {/,/^}/p' "$REPO_DIR/bin/devbox-disk")"
  for id in $ids; do [[ $(step_area "$id") != other ]] || fail "step without an area: $id"; done
}

test_disk_repos_view_splits_node_modules() {
  fixture_disk
  run_disk repos
  assert_rc 0
  grep -qE '9 MiB +~/dev/shop +node_modules 6 MiB, \.git 0 MiB' "$SB/out" || fail "$(cat "$SB/out")"
}

test_disk_docker_view_lists_images() {
  fixture_disk; fixture_docker
  run_disk docker
  assert_rc 0
  assert_out_has "/var/lib/containerd/snapshots/1"
  grep -qE '1\.5GB +0 +app:1' "$SB/out" || fail "$(cat "$SB/out")"
}

test_disk_baseline_is_replaced_only_with_force() {
  fixture_disk
  run_disk --write-baseline
  assert_rc 1
  assert_eq "$(cat "$SB/baseline.tsv")" "$(printf '# used_kib\t5242880')"
  run_disk --write-baseline --force
  assert_rc 0
  run_disk
  assert_out_has "+0 MiB since baseline"
}

# The baseline is committed to a public repo.
test_disk_baseline_holds_no_personal_names() {
  fixture_disk; mkfile "$SB/home/private-notes/x" 3145728
  run_disk --write-baseline --force
  ! grep -E 'shop|surprise|private' "$SB/baseline.tsv" || fail "personal names in the baseline"
  grep -q $'^docker\t/var/lib/containerd/snapshots\t' "$SB/baseline.tsv" || fail "$(cat "$SB/baseline.tsv")"
}

test_disk_committed_baseline_is_valid() {
  local f=$REPO_DIR/lib/disk-baseline.tsv
  grep -qP '^# used_kib\t[0-9]+$' "$f" || fail "no used_kib"
  ! grep -vP '^(#.*|[a-z]+\t[^\t]+\t[0-9]+)$' "$f" || fail "malformed lines"
  ! grep -P '^(home|repos|other)\t[^(]' "$f" || fail "personal names"
}

# The usual case: devbox-disk runs in the IDE's own terminal.
test_disk_says_what_a_running_ide_keeps_from_the_estimate() {
  fixture_jetbrains; fixture_backend_running
  run_disk
  assert_out_has "not counted: JetBrains indexes skipped: backend still running (shop, up 2d)"
}

test_disk_estimate_never_exceeds_the_area() {
  fixture_jetbrains
  mkfile "$SB/home/.cache/JetBrains/IntelliJIdea2025.3/index/big" 20971520   # an index AND an old version
  run_disk
  grep -qE '^JetBrains .*up to 20 MiB' "$SB/out" || fail "$(cat "$SB/out")"
}

test_disk_says_when_cleanup_cannot_be_asked() {
  echo '[[ $0 == *vm-cleanup ]] && exit 3' >>"$SB/home/.config/devbox/vm-cleanup.conf"
  run_disk
  assert_out_has "not counted: vm-cleanup failed"
  assert_out_lacks "Docker leftovers"
}

test_disk_reads_size_hints_of_every_locale() {
  eval "$(sed -n '/^hint_kib() {/,/^}/p' "$REPO_DIR/bin/devbox-disk")"
  assert_eq "$(hint_kib 1.5G) $(hint_kib 1,5G) $(hint_kib 'of 2GB') $(hint_kib 0B) $(hint_kib '3 images')" \
    "1572864 1572864 1953125 0 ?"
}

test_disk_finds_a_moved_docker_folder() {
  mkfile "$SB/data/docker/overlay2/x" 5242880
  sed -i 's|^case "$\*" in|&\n  "info -f {{.DockerRootDir}}") echo /data/docker ;;|' "$SB/stubs/docker"
  run_disk --all
  grep -qE '^Docker .*\+5 MiB' "$SB/out" || fail "$(cat "$SB/out")"
}

test_disk_project_root_with_a_trailing_slash() {
  echo 'PROJECT_ROOT=$HOME/work/' >>"$SB/home/.config/devbox/vm-cleanup.conf"
  mkfile "$SB/home/work/shop/x" 5242880
  run_disk --all
  grep -qE '^Repos .*\+5 MiB' "$SB/out" || fail "$(cat "$SB/out")"
}

test_disk_names_big_files_directly_in_home() {
  mkfile "$SB/home/dump.bin" 5242880
  run_disk --all
  assert_out_has "~ (files directly in it)"
}

test_disk_help_is_only_the_help() {
  run_disk --help
  assert_out_has "See docs/maintenance.md."
  assert_out_lacks "pipefail"
}

# Ubuntu's default awk is mawk, which is stricter than gawk.
test_disk_works_with_mawk() {
  type -P mawk >/dev/null || skip "needs mawk"
  fixture_disk
  run_disk --all; mv "$SB/out" "$SB/out-default"; rm -r "$SB/home/.local/state/devbox"
  ln -sfn "$(type -P mawk)" "$SB/sys/awk"
  run_disk --all
  assert_rc 0
  assert_out_has "/var/lib/containerd/snapshots"
  assert_eq "$(grep -v home/.local "$SB/out")" "$(cat "$SB/out-default")"
}

test_disk_unknown_argument_exits_2() {
  run_disk --bogus
  assert_rc 2
}

test_disk_guard_catches_a_scan_of_the_real_disk() {
  echo 'DISK_ROOT=' >>"$SB/hooks.sh"
  if (run_disk) >/dev/null 2>&1; then fail "a crawl of / went unnoticed"; fi
  [[ -s $SB/escapes ]] || fail "not recorded"
}

# --- growth no step covers ---

# The lines of that section, whitespace squeezed.
uncovered() { sed -n '/^Grew, but/,/^More:/p' "$SB/out" | tr -s ' '; }

test_disk_lists_growth_without_a_cleanup_step() {
  fixture_caches
  mkfile "$SB/home/.cache/ms-playwright/chromium/x" 5242880
  mkfile "$SB/home/.cache/node-gyp/20.0.0/x" 5242880        # has a step
  mkfile "$SB/home/.claude/projects/p/x" 5242880
  run_disk --all
  uncovered | grep -qx ' ~/.cache/ms-playwright +5 MiB no cleanup step' || fail "$(cat "$SB/out")"
  uncovered | grep -q '~/.claude/projects .*kept on purpose' || fail "$(cat "$SB/out")"
  ! uncovered | grep -q 'node-gyp' || fail "node-gyp listed although a step covers it"
}

# Steps that delete single files: their folder counts without them.
test_disk_subtracts_files_a_step_deletes() {
  fixture_claude_versions
  mkfile "$SB/home/java_error_in_idea_1.hprof" 5242880
  mkfile "$SB/home/.local/share/claude/versions/2.1.1" 5242880; chmod +x "$SB/home/.local/share/claude/versions/2.1.1"
  run_disk --all
  ! uncovered | grep -E 'directly in it|claude/versions' || fail "covered files listed"
  mkfile "$SB/home/dump.bin" 3145728
  run_disk --all
  uncovered | grep -q '~ (files directly in it) +3 MiB no cleanup step' || fail "$(cat "$SB/out")"
}

# Every step but Docker's must report its paths, or its files show as uncovered.
test_cleanup_list_reports_paths_of_every_step() {
  fixture_all; mkfile "$SB/home/.cache/uv/archive/y" 2000000
  run_vmc --list
  assert_rc 0
  local id
  for id in $(awk -F'\t' '$1 != "note" && $1 != "path" { print $1 }' "$SB/out"); do
    case $id in buildkit|crossbuild|images|volumes|tagged) continue ;; esac
    grep -q "^path"$'\t'"$id"$'\t'"$SB" "$SB/out" || fail "no paths for step $id"
  done
  grep -q '^path'$'\t''jbdist' "$SB/out" || fail "fixture without jbdist"
  assert_exists .cache/node-gyp go/pkg/mod .npm/_cacache
}

test_disk_uncovered_repo_shows_node_modules() {
  fixture_disk
  run_disk --all
  uncovered | grep -q '~/dev/shop +9 MiB your repo; node_modules 6 MiB' || fail "$(cat "$SB/out")"
}

test_disk_uncovered_docker_by_kind() {
  fixture_docker_df
  sed -i 's/^CROSSBUILDER=.*/CROSSBUILDER=/' "$SB/home/.config/devbox/vm-cleanup.conf"
  mkfile "$SB/var/lib/docker/containers/abc/json.log" 5242880
  run_disk --all
  local want
  for want in 'Docker images +47 MiB unused ones' 'Docker containers +19 MiB no cleanup step' \
      'Docker volumes +35 MiB named or in use' 'Docker build cache +14 MiB used in the last 7 days' \
      'Docker, other data +56 MiB on disk, but not in' '/var/lib/docker/containers +5 MiB no cleanup step; container logs'; do
    uncovered | grep -qF " $want" || fail "lacks: $want" "$(cat "$SB/out")"
  done
  ! uncovered | grep -q '^ /var/lib/docker/data' || fail "Docker counted twice"
}

test_disk_uncovered_docker_folders_when_docker_is_down() {
  fixture_disk; printf '#!%s\nexit 1\n' "$SB/sys/bash" >"$SB/stubs/docker"
  run_disk --all
  uncovered | grep -q '/var/lib/containerd/snapshots +3 MiB' || fail "$(cat "$SB/out")"
}

test_disk_uncovered_uv_files_shared_with_a_venv() {
  mkfile "$SB/home/.cache/uv/archive/shared" 20971520; mkfile "$SB/home/.cache/uv/archive/own" 5242880
  mkdir -p "$SB/home/dev/app/.venv"; ln "$SB/home/.cache/uv/archive/shared" "$SB/home/dev/app/.venv/shared"
  run_disk --all
  # du counts a hard-linked file where it finds it first, which depends on the
  # file system. Either place is right, as long as the 20 MiB are listed once.
  local lines; lines=$(uncovered | grep -E '^ ~/(\.cache/uv|dev/app) ')
  [[ $lines == ' ~/.cache/uv +20 MiB also used by venvs'* || $lines == ' ~/dev/app +20 MiB your repo' ]] \
    && [[ $(wc -l <<<"$lines") == 1 ]] || fail "$(cat "$SB/out")"
}

test_disk_uncovered_ide_data_with_the_ide_stopped() {
  fixture_jetbrains; mkfile "$SB/home/.cache/JetBrains/IntelliJIdea2026.3/jcef_cache/x" 5242880
  run_disk --all
  uncovered | grep -qx ' ~/.cache/JetBrains/IntelliJIdea2026.3 +5 MiB IDE data, no cleanup step' || fail "$(cat "$SB/out")"
}

test_disk_uncovered_index_of_a_running_ide_is_explained() {
  fixture_jetbrains; fixture_backend_running
  mkfile "$SB/home/.cache/JetBrains/IntelliJIdea2026.3/index/big" 5242880
  run_disk --all
  uncovered | grep -q 'IntelliJIdea2026.3 +5 MiB indexes: only while the IDE is stopped' || fail "$(cat "$SB/out")"
}

# --- history ---

HIST=.local/state/devbox/disk-history.tsv
# history_run <days ago> <used> <docker> <repos>, in KiB
history_run() {
  mkdir -p "$SB/home/.local/state/devbox"
  printf '%s\t%s\t%s\t%s\t0\t0\t0\t0\t0\t0\t0\n' "$(( $(date +%s) - $1 * 86400 ))" "$2" "$3" "$4" >>"$SB/home/$HIST"
}

test_disk_compares_with_the_last_run_and_a_week_ago() {
  history_run 20 1048576 0 0; history_run 9 5242880 0 0; history_run 3 8388608 0 1048576
  run_disk
  assert_out_has "since the last run, 3 days ago: +2.0 GiB (Repos -1.0 GiB)"
  assert_out_has "since the run 9 days ago: +5.0 GiB"
  assert_eq "$(wc -l <"$SB/home/$HIST")" 4
}

# The clock can be ahead before chrony corrects it.
test_disk_history_ignores_runs_from_the_future() {
  history_run 3 8388608 0 0; history_run -30 1048576 0 0
  run_disk
  assert_out_has "since the last run, 3 days ago: +2.0 GiB"
}

test_disk_history_survives_broken_lines() {
  history_run 3 8388608 0 0; printf 'garbage\n\n17\t\n%s\t5\tab\t0\n' "$(date +%s)" >>"$SB/home/$HIST"
  run_disk
  assert_rc 0
  assert_out_has "since the last run, 3 days ago: +2.0 GiB"
}

test_disk_history_without_root_compares_the_total_only() {
  history_run 3 8388608 8388608 0; touch "$SB/no-sudo"
  run_disk
  grep -qx '  since the last run, 3 days ago: +2.0 GiB' "$SB/out" || fail "$(cat "$SB/out")"
}

test_disk_history_view() {
  run_disk history
  assert_out_has "No runs yet"
  history_run 9 5242880 0 0; history_run 3 8388608 2097152 0
  run_disk history
  assert_rc 0
  assert_out_has "8.0 GiB used  +3.0 GiB (Docker +2.0 GiB)"
  assert_eq "$(wc -l <"$SB/out")" 2
}

test_disk_remembers_only_full_reports() {
  run_disk; run_disk
  assert_eq "$(grep -c '^[0-9]' "$SB/home/$HIST")" 2
  run_disk docker; run_disk --write-baseline --force; touch "$SB/no-sudo"; run_disk
  assert_eq "$(grep -c '^[0-9]' "$SB/home/$HIST")" 2
}

test_disk_baseline_keeps_three_columns() {
  fixture_disk; run_disk --write-baseline --force
  ! grep -vP '^(#.*|[a-z]+\t[^\t]+\t[0-9]+)$' "$SB/baseline.tsv" || fail "malformed lines"
}

test_cleanup_prints_growth_without_crawling_or_writing() {
  fixture_caches
  run_vmc
  assert_out_has "+5.0 GiB since baseline (devbox-disk shows where)"
  assert_gone .local/state/devbox
}

test_cleanup_line_names_areas_of_the_last_crawl() {
  fixture_caches; mkdir -p "$SB/home/.local/state/devbox"
  printf 'docker\t(rest)\t1048576\n' >>"$SB/baseline.tsv"
  printf '# time\t%s\ndocker\t-\t4194304\nrepos\t-\t2097152\ncaches\t-\t5\n' "$(( $(date +%s) - 72 * 3600 ))" \
    >"$SB/home/$LAST"
  run_vmc
  assert_out_has "+5.0 GiB since baseline (Docker +3.0 GiB, Repos +2.0 GiB, devbox-disk ran 3 days ago)"
}

test_doctor_prints_growth_and_stays_read_only() {
  local before; before=$(sandbox_state | sed '/^--- calls/,$d')
  run_cmd "$REPO_DIR/bin/devbox-doctor"
  assert_out_has "+5.0 GiB since baseline"
  assert_eq "$(sandbox_state | sed '/^--- calls/,$d')" "$before"
}

test_cleanup_line_says_when_the_last_crawl_is_outdated() {
  fixture_caches; mkdir -p "$SB/home/.local/state/devbox"
  printf '# time\t%s\n# used_kib\t20971520\ndocker\t-\t10485760\n' "$(date +%s)" >"$SB/home/$LAST"
  run_vmc
  assert_out_has "(Docker +10.0 GiB, devbox-disk ran less than an hour ago, -10.0 GiB since then)"
}

test_doctor_warns_without_a_baseline() {
  rm "$SB/baseline.tsv"
  run_cmd "$REPO_DIR/bin/devbox-doctor"
  grep -q '!.*no disk baseline' "$SB/out" || fail "$(grep baseline "$SB/out")"
}
