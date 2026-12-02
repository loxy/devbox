# shellcheck shell=bash
# Docker: BuildKit, dangling images, the image picker, volumes.

test_buildkit_prunes_the_default_builder_not_the_selected_one() {
  fixture_docker
  run_vmc --apply
  assert_called "docker buildx prune --builder default -f --filter until=168h"
  assert_called "docker buildx prune --builder crossbuilder -f --max-used-space 2gb"
}

test_buildkit_keep_days_from_config() {
  fixture_docker
  echo "BUILDKIT_KEEP_DAYS=2" >>"$SB/home/.config/devbox/vm-cleanup.conf"
  run_vmc --apply
  assert_called "docker buildx prune --builder default -f --filter until=48h"
}

test_without_buildx_uses_builder_prune() {
  fixture_docker
  sed -i 's/^  "buildx version") .*/  "buildx version") exit 1 ;;/' "$SB/stubs/docker"
  run_vmc --apply
  assert_called "docker builder prune -f --filter until=168h"
}

test_no_crossbuild_step_when_the_builder_is_missing() {
  fixture_docker
  sed -i 's/^CROSSBUILDER=.*/CROSSBUILDER=gone/' "$SB/home/.config/devbox/vm-cleanup.conf"
  run_vmc
  assert_out_lacks "BuildKit cache capped"
}

test_unused_images_one_row_per_image_with_all_names() {
  fixture_docker
  local rows; rows=$(in_sandbox 'KEEP_IMAGES=(keep-me:latest); unused_images' | cut -f1,2,6 | sort)
  assert_eq "$rows" "$(printf '%s\n' \
    $'app:1\tapp:1 app@sha256:a1a1\t' \
    $'base@bbbb00000000\tbase@sha256:b2b2\tuntagged' \
    $'tool:1\ttool:1 tool:latest tool@sha256:f6f6\t+1 more tags')"
}

test_images_only_counted_without_interactive() {
  fixture_docker
  run_vmc --deep
  assert_out_has "note: 3 Docker images no container uses: vm-cleanup -i lets you pick"
  assert_out_lacks "pick on next screen"
}

test_picker_deletes_ticked_images_under_all_names() {
  fixture_docker
  echo "tagged" >"$SB/whiptail-main"
  echo "app:1 base@bbbb00000000" >"$SB/whiptail-images"
  run_vmc -i
  assert_rc 0
  assert_out_has "==> Docker images you ticked (2)"        # images, not names (3)
  assert_called "docker rmi app:1"
  assert_called "docker rmi app@sha256:a1a1"
  assert_called "docker rmi base@sha256:b2b2"
  assert_not_called "docker rmi tool"
}

test_picker_name_already_gone_is_not_a_failure() {
  fixture_docker
  echo "tagged" >"$SB/whiptail-main"; echo "app:1" >"$SB/whiptail-images"
  echo "app@sha256:a1a1" >"$SB/docker/rmi-missing"
  run_vmc -i
  assert_rc 0
  assert_out_lacks "(failed, continuing)"
}

test_picker_real_rmi_error_fails_the_step() {
  fixture_docker
  echo "tagged" >"$SB/whiptail-main"; echo "app:1" >"$SB/whiptail-images"
  echo "app:1" >"$SB/docker/rmi-error"
  run_vmc -i
  assert_rc 1
  assert_out_has "conflict: unable to remove app:1"
  assert_out_has "(failed, continuing)"
}

test_picker_skip_drops_the_step_and_runs_the_rest() {
  fixture_all
  echo "npm tagged" >"$SB/whiptail-main"           # no whiptail-images: "Skip"
  run_vmc -i
  assert_rc 0
  assert_not_called "docker rmi"
  assert_gone .npm/_cacache
}

test_picker_marks_images_a_project_mentions() {
  fixture_docker
  mkdir -p "$SB/home/dev/shop"; echo "image: app:1" >"$SB/home/dev/shop/compose.yaml"
  echo "tagged" >"$SB/whiptail-main"
  run_vmc -i
  local picker; picker=$(sed -n '/--title vm-cleanup: Docker images/,$p' "$SB/calls")   # message spans lines
  grep -q 'app:1 .*built 3 weeks ago *used in ~/dev OFF' <<<"$picker" || fail "app:1 not marked" "$picker"
  grep -q 'tool:1 .*built 5 days ago *+1 more tags OFF' <<<"$picker" || fail "tool:1 note missing" "$picker"
  grep -q 'base@bbbb00000000 .*untagged OFF' <<<"$picker" || fail "base not untagged" "$picker"
}

test_volumes_prune_only_anonymous() {
  fixture_docker
  run_vmc --deep
  assert_out_has "would: unused anonymous Docker volumes                          [1 volumes]"
  run_vmc --apply --deep
  assert_called "docker volume prune -f --filter all=false"
}
