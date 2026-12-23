# Notes for coding agents

devbox provisions and maintains a Multipass dev VM. README.md has the overview;
docs/maintenance.md explains `vm-cleanup` and `devbox-disk`, and how to change them.

## Before committing

- Changed `bin/` or `lib/`? Run `tests/run.sh` (about 12 s, ends with shellcheck)
  and check its exit status on its own. Don't chain the commit behind a pipeline
  such as `tests/run.sh | tail`: the pipe hides a failure, and a broken commit
  went in that way once.
- Commits: one topic each, conventional subject (`fix(vm-cleanup): …`,
  `refactor`, `test`, `docs`), a body that says why.

## Never touch the real machine from a test

- Test the commands only in the sandbox (`tests/lib/sandbox.sh`): fake home, stub
  tools, fake processes. On the real VM, run dry runs only (`vm-cleanup` without
  `--apply`) unless the user asks for more.
- Never send signals to IDE or other processes to try something out. On this VM,
  Claude Code sessions run in the JetBrains IDE terminal: stopping the IDE
  backend kills them. That happened once, through a test that matched real
  processes.

## Changing vm-cleanup

- A step is a `scan_*`/`run_<id>` function pair in `lib/vm-cleanup/`, registered
  in the scan list in `bin/vm-cleanup` (see "Changing vm-cleanup" in
  docs/maintenance.md). Paths go in arrays; never build shell command strings.
- Read processes only through `all_exes`, `proc_info`, `proc_tree` and
  `proc_cmdline` in `common.sh`, so tests can fake them.
- Every bug fix gets a test that fails without the fix.
- Pass the paths a step deletes to `add`, and assign the step to an area in
  `step_area` in `bin/devbox-disk`. Tests check both.

## Changing devbox-disk

- A number it can't measure must be named as missing, never shown as 0 or left out.
- Don't trust sizes from a stub alone. The Docker estimate passed its tests and was
  still wrong: it counted build cache that no prune would free.
- `lib/disk-baseline.tsv` is public and comes from a freshly provisioned VM. Don't
  rewrite it on a VM in use.

## Editing files

- Prefer exact, checked string replacements over regex rewrites. One trap:
  with `|` as the delimiter of sed's `s` command, `\|` is a plain `|`, which
  `sed -E` reads as alternation. A pattern with an empty branch that way once
  prefixed every line of `bin/vm-cleanup`.
