# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem,
then implement the smallest change that satisfies it. Use the stages below.
Keep generated traces and binaries under the Raven output directory. Check in a minimized failing
trace under tests when it becomes a regression test.

## When to verify

Check the idea early and the whole project once. Do not run the complete
`mise run test` after every change.

1. **Design.** For a new or changed state machine, write the Quint model and its
   invariant, simulate it, then model check it. For a verified algorithm, write
   the Lean theorem to be proved. Do this before writing the Odin code: a wrong
   model costs minutes here and a rewrite later.
2. **While coding.** Run `odin check` on the changed package, its own tests, and
   the safety or package check named below when it applies.
3. **When a part is finished.** Run only the models and proofs of that part, for
   example `bin/raven verify specs/NAME.qnt` or `bin/raven verify proofs/NAME.lean`,
   and replay its traces against the real Odin code. `bin/raven verify` without a
   file belongs to stage 4.
4. **Final version, before a merge or release.** Run `bin/raven verify`,
   `mise run test`, and `mise run coverage` (or `mise run coverage:full` for a
   cold release check) once. Repeat only if something checked changes afterwards;
   a change to prose alone needs no repeat.

An intermediate review runs the checks of the change, not the complete test. Name
the checks left for stage 4 in the report. If a change reaches shared code, also
run the tests of the packages that import it.

Use models and proofs where they pay off: several states, concurrency, recovery
after a crash, and calculations that must be exact. Plain commands, formatting
and configuration need ordinary tests only.

## Time budget

A slow check is a defect of the check. On an otherwise idle machine the complete
`mise run test` takes at most 30 minutes, at most 10 when nothing changed, and
one task at most 5. When a check exceeds this, measure what its time is spent on
and remove work before running more of it in parallel. State the cause in the report.

- Every model, proof, extraction, codegen, witness, vector check, and plain
  replay runs through `bin/raven verify` (configured by `raven.json`), with
  input-keyed reuse in Raven's store. `scripts/coverage.py` consumes those
  verdicts instead of duplicating them and adds core mapping, Lean theorem and
  obligation audits, fault probes, branch-instrumented replay, and mutants.
- Keep `raven.json` and `coverage/map.json` in lockstep (`tests/test_raven_manifest.py`).
- A script that starts Quint, Lean or Veil outside `raven verify` is declared with
  a reason in `outside` of `raven.json`. `bin/raven formal places` checks the counts
  (part of `mise run test`).
- Linked Git worktrees share passed models and proofs. Separate clones do not.
- Unit tests stay pooled by `scripts/run_tests.py` (one process for many packages).
  Raven's `tests` programs start one process per package, which was slower here.
- Compiled Odin tests and builds in checkout scripts route through
  `bin/raven builds odin` (`scripts/odin_build.py` / `scripts/odin-build.py`) so
  unchanged test binaries are compiled once and reused.
- Mutants run in parallel within Raven's shared verification slots
  (`RAVEN_VERIFY_SLOT_DIR`, max 2 heavy slots across lanes) and reuse precompiled
  unchanged Lean `.olean` modules.

## Formal verification

- Check `bin/raven veil install --check` for `ready`. Never clean, move, or
  reinstall the shared Veil installation.
- Run at most two heavy searches at once (`--jobs 2`), 180 seconds each. Longer
  limits require a recorded reason and evidence for that specific search.
  Timeouts mean **no verdict** and block approval. Never repeat the same search
  at identical bounds and inputs.
- Use Veil (`bin/raven verify` / `bin/raven quint verify`) for invariants and
  `bin/raven quint refute` (Rust simulator first, then Veil) for expected
  violations. Java (Apalache) is never selected as a default.
- Preserve all invariants, theorems, witnesses, fault probes, mutants,
  obligations, bounds, thresholds, and replays.
- Keep `mise run coverage:full` (`--no-cache`, running `bin/raven verify --fresh`)
  cold and uncached for release checks; never stack a second cached pass on it.

Owner decision (2026-12-30): when Veil gives no verdict for a Quint invariant,
`scripts/coverage.py` accepts a passing bounded Java (Apalache) record written
beside the native evidence by `scripts/bounded_fallback.py` only when the
native key for the current inputs, module, invariant, initializer, depth and
options all match `coverage/map.json`, the native evidence says no verdict,
both logs are intact, and the Java log parses as a complete `NoError`.
Coverage never starts Java itself and Java is never the default; a violation
from either engine always fails. Every report names the engine and bounded
scope (`up to N steps`, never `all reachable states`), lists accepted bounded
checks separately with `Veil: no verdict`, and does not call them Veil passes
or cold results. A mutant not refuted by the simulator for which Veil gives no
verdict is reported as not decided and counts as not killed; tool crashes stay
errors.

## Safety and builds

Threads, `defer` cleanup, allocations and foreign callbacks follow the memory
safety rules of the odin-coding skill, with details in `.agents/odin-safety/GUIDE.md`.
Run `mise run verify:safety` after changing Odin code.

Compile checks and tests with `-o:none`. Use `-o:speed` only for the release
check (`ODIN_CHECK_RELEASE=1`), benchmarks and shipped binaries.

Use the homebrew-release skill for Odin CLI archives, GitHub Releases for
Homebrew, tap formula updates and installation checks.

For Odin package boundaries and dependency checks, use the
[odin-package-design skill](.agents/skills/odin-package-design/SKILL.md).
Run `mise run verify:packages` after changing imports.

## Temporary files

Bootstrap with `mise run build:cli`. `scripts/build_raven.py` (written by
`raven init --build-script`, never edited here) builds the pinned Raven once and
shares it with every checkout on this computer. `scripts/raven-setup.py` maintains only
the `quint-odin` link (root `ir` and `lean-odin/*` links are obsolete and
removed). Resolve active output before changing HOME or writing verification
results. References to `.raven` in workflow prompts mean this directory,
including on checkouts without a link.

```sh
output=$(bin/raven home --create) || exit $?
test -n "$output" && test -d "$output" || exit 1
export RAVEN_OUTPUT_DIR="$output"
root=$(python3 -B scripts/odin_paths.py) || exit $?
```

To keep the configured spelling of the Odin output root (symlink aliases and
spaces, never the physical target), capture it the same way, after the Raven
checks and before changing HOME. `--logical` accepts no other flag and fails
instead of printing a physical fallback:

```sh
logical=$(python3 -B scripts/odin_paths.py --logical) || exit $?
```

Hand it to the foreground subprocess started by the existing background runner
as one quoted argument, and propagate its status:

```sh
HOME="$private_home" some-command "$logical" || exit $?
```

It names the same directory as the default output, so no separate output tree
exists. Do not start extra runners, terminals or watchers for it.

After bootstrap, use `bin/raven home --create` from the checkout root. Check
`bin/raven builds path` for the configured destination. Stop on placement
errors. Never replace an existing directory or link during normal setup. Use
the captured paths after switching HOME. Create Git worktrees outside `.raven`;
its contents expire. When a worktree is finished, run
`builds-gc --checkout <worktree> --apply` if installed, then remove the
worktree. For disposable foreground test binaries use `bin/raven builds run`
and the child's `RAVEN_RUN_DIR`. Keep durable evidence outside that directory.
