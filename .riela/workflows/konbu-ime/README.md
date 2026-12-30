# konbu-ime

Build the pinned CLI first with `mise run build:cli`.

Start: `output=$(bin/raven home --create) && MISE_TRUSTED_CONFIG_PATHS="$(dirname "$PWD")/konbu-lanes" riela workflow run konbu-ime --workflow-definition-dir .riela/workflows --session-store "$output/workflow/store" --artifact-root "$output/workflow/artifacts" --variables '{"workflowInput":{"request":"Build konbu per design-docs/requirements.md"}}' --output jsonl`

Resume after a stop: fix the cause, then add `--entry-step dispatch`.

`dispatch` fans out three lanes. Each lane takes the first slice of `impl-plans/slices.json` whose `needs` are done, works in `../konbu-lanes/<lane>/konbu`, and goes through implement, verify, review and publish. `verify` first merges what the main checkout gained and allows 8 attempts per slice. `publish` copies the lane's changes to the main checkout only if main is still what the checks ran on; otherwise the slice is verified again. A blocked slice stops its lane, and the other lanes finish what does not depend on it.

State is in `.raven/workflow`: `done.json`, and `lanes.json` with the slice, attempts and conflicts of each lane. Each lane has its own `.raven/workflow/verify.log`. The lane directories can be deleted once the workflow has ended.

## Verification and integration

Keep three lanes available so a resumed claim can always run. Limit heavy work
with the two shared slots in scripts/verification.py. Reserve both slots for
internally parallel tasks. See AGENTS.md for input declarations, search limits
and the one isolated retry after a system kill.

Lane review reads impl-plans/progress/<slice>.md and the logs cited there.
After synchronization, compare the evidence with the merged inputs. Return
missing, failed or stale checks to implementation. A timeout at unchanged
limits remains unresolved. Lane publication is internal staging only.

The joined command in gate.py integrates the staged tree after every slice
has passed review. It requires a ready native Raven, then runs the complete
test once and the plan's coverage gate once. The uncached coverage:full
already includes the ordinary coverage assertions. Do not run both commands.
Read .raven/workflow/integration.log and the cited evidence in final review.
Re-enter joined after a fix. Unchanged passing results are reused.

Use the pinned Raven CLI. Run `bin/raven home --create` in each checkout
to resolve every output path shown as .raven here or in the prompts.
Do not require a checkout link. A Veil timeout leaves the check open.
