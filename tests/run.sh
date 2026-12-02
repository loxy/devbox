#!/usr/bin/env bash
# Run the test suite: tests/run.sh [name-filter]
#
# Every test runs in its own subshell and sandbox (tests/lib/sandbox.sh): a
# fake HOME and TMPDIR, stub commands, fake processes. The script under test
# never sees the real home, real tools or real processes, and can't signal any.
# Also lints bin/vm-cleanup with shellcheck, if installed (or via Docker).
set -uo pipefail
cd "$(dirname "$0")" || exit 2
filter=${1:-}
source lib/sandbox.sh
source lib/assert.sh

pass=0 failed=() skipped=0
for file in vm-cleanup/test_*.sh; do
  # shellcheck source=/dev/null
  source "$file"
  for t in $(declare -F | awk '{ print $3 }' | grep '^test_'); do
    [[ -z $filter || $t == *"$filter"* ]] || { unset -f "$t"; continue; }
    log=$(
      sandbox_new
      trap 'chmod -R u+w "$SB" 2>/dev/null; rm -rf "$SB"' EXIT
      "$t" 2>&1
    )
    case $? in
      0)  pass=$((pass + 1)); printf 'ok    %s\n' "$t" ;;
      77) skipped=$((skipped + 1)); printf 'skip  %s %s\n' "$t" "$log" ;;
      *)  failed+=("$t"); printf 'FAIL  %s\n%s\n' "$t" "$log" ;;
    esac
    unset -f "$t"
  done
done

lint=(-x -P SCRIPTDIR -S warning bin/vm-cleanup)
if [[ -z $filter ]]; then
  if command -v shellcheck >/dev/null; then
    (cd .. && shellcheck "${lint[@]}") && echo "ok    shellcheck" || failed+=(shellcheck)
  elif docker image inspect koalaman/shellcheck:v0.11.0 >/dev/null 2>&1; then
    docker run --rm -v "$PWD/..:/m" -w /m koalaman/shellcheck:v0.11.0 "${lint[@]}" \
      && echo "ok    shellcheck" || failed+=(shellcheck)
  else
    echo "skip  shellcheck (not installed)"
  fi
fi

echo
echo "$pass passed, ${#failed[@]} failed, $skipped skipped"
(( ${#failed[@]} == 0 ))
