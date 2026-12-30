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
   example `raven verify specs/NAME.qnt`, and replay its traces against the real
   Odin code. `raven verify` without a file belongs to stage 4.
4. **Final version, before a merge or release.** Run the complete `mise run test`
   once. Repeat it if anything it checks changes afterwards; a change to prose
   alone needs no repeat.

An intermediate review runs the checks of the change, not the complete test. Name
the checks left for stage 4 in the report. If a change reaches shared code, also
run the tests of the packages that import it.

Use models and proofs where they pay off: several states, concurrency, recovery
after a crash, and calculations that must be exact. Plain commands, formatting
and configuration need ordinary tests only.

### Konbu verification evidence

These stages govern all workflow prompts and override blanket instructions in
local skills to run the suite before every handoff. For a changed shared package
include its importers. Run formal work during coding only when changing the
proof or model itself. At part completion check extraction freshness, the
affected mappings, proofs or models and native replay. Include changed imports
and replay code. An ordinary code edit can require fresh replay while leaving
the model verdict reusable.

Use `python3 -B scripts/verification.py --input FILE --input IMPORT ... -- COMMAND ...`
for each independent Lean or Quint check, including simulation, witnesses,
fault probes and replay. Declare the full transitive input closure, including
generated sources, tool configuration and the replay manifest. Directories
are recursive. Pass every option, seed, bound and target explicitly. Declare
required artifacts with repeated `--output FILE`. Record hash, result and log
path from the command in the slice progress file. Logs and input manifests
live under $RAVEN_OUTPUT_DIR/workflow/evidence. A passing matching hash with intact
evidence is reused across lanes. Refresh stale evidence by recomputing the
hash before scheduling anything. Reviewers read implementer logs and only
request a focused repeat for missing, failed or stale evidence. List all
deferred integration checks. Never run the full test in review.

For the Raven migration, start with design-docs/raven-baseline.md. Compare
each module, initializer, invariant, depth, witness and proof with its
recorded inputs. Historical results belong to the old revision only. Never
use them as passes for a different Raven commit. A missing individual
duration in an otherwise valid report does not justify rerunning a search.

Run independent work in parallel with two heavy slots total across lanes.
Use `--alone` for a command that already parallelizes. Put long work last.
Each search gets 180 seconds. Longer limits require `--limit N --reason TEXT`
with evidence for that particular search. Timeouts mean **no verdict** and
block approval. Never retry the same search at the same bounds and limit.
Retry a system kill once alone. Preserve all invariants, negative tests,
thresholds and bounds. Document suspected duplicates and the reason for
overlap before considering any removal.

Check `raven veil install --check` for ready. Never clean or reinstall the
shared installation. Use `raven quint verify` (Veil) for invariants and
`raven quint refute` (Rust simulator first) for expected violations.
Java is allowed only after no verdict, for one named model with a recorded
reason and log, and must exit immediately afterwards. Do not select Java as
a suite default. Keep the pinned Raven until the new version lands on
upstream main. In a separate migration compare every old/new verdict at
identical bounds and options, report differences as findings, and check
engine support before enabling integration. A missing capability blocks
that check. Do not substitute unsupported commands or claim a pass.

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

Integration owns the complete test and formal coverage. The explicit
uncached release check `coverage:full` satisfies the full coverage requirement
in that plan. Keep its cold-cache guarantee. Never stack a second cached pass
on it. Use fresh logs after source changes and keep all Konbu safety, package,
model, evaluation, bundle, licensing, privacy and performance gates.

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
Run `mise run verify:packages` after changing imports. Update its checks
when replacing the sample packages with your own.

## Temporary files

Bootstrap with `mise run build:cli`. Resolve active output before changing HOME or writing verification results. References to .raven in workflow prompts mean this directory, including on checkouts without a link.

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

After bootstrap, use `raven home --create` from the
checkout root. Check `raven builds path` for the configured destination.
Apply the same checks before and after preparation with these commands. Stop on placement errors. Never replace an existing directory or link
during normal setup. Use the captured paths after switching HOME.
Create Git worktrees outside `.raven`; its contents expire. When a worktree is
finished, run `builds-gc --checkout <worktree> --apply` if that command is
installed, then remove the worktree.
For disposable foreground test binaries use `raven builds run` and the
child's `RAVEN_RUN_DIR`. Keep durable evidence outside that directory.
