# Notes for coding agents

devbox provisions and maintains a Multipass dev VM. README.md has the overview;
docs/maintenance.md explains `vm-cleanup` and how to change it.

## Before committing

- Changed `bin/` or `lib/`? Run `tests/run.sh` (about 12 s, ends with shellcheck)
  and check its exit status on its own. Don't chain the commit behind a pipeline
  such as `tests/run.sh | tail`: the pipe hides a failure, and a broken commit
  went in that way once.
- Commits: one topic each, conventional subject (`fix(vm-cleanup): …`,
  `refactor`, `test`, `docs`), a body that says why.

## Never touch the real machine from a test

- Test `vm-cleanup` only in the sandbox (`tests/lib/sandbox.sh`): fake home, stub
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

## Editing files

- Prefer exact, checked string replacements over regex rewrites. One trap:
  with `|` as the delimiter of sed's `s` command, `\|` is a plain `|`, which
  `sed -E` reads as alternation. A pattern with an empty branch that way once
  prefixed every line of `bin/vm-cleanup`.
