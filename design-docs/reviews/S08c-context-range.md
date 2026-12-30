# Independent Implementation Review: S08c-context-range

Date: 2026-12-30  
Slice: `S08c-context-range` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S08c-context-range.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R4, R5, R6, R8, R9, R10), [design.md](../design.md) (Sections 4.3, 8.3, 10.1, 10.4, 11.2, 16), [measurements.md](../measurements.md), [docs/settings.md](../../docs/settings.md), [K1-kana-input.md](K1-kana-input.md), [G4-speed-and-memory.md](G4-speed-and-memory.md), `.raven/workflow/verify.log`, `.raven/eval/{context,check}.json`, and tracked `scripts/verification.py` manifests under `/Users/taco/gits/tacogips/konbu/.raven/workflow/evidence`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Post-Merge Audit (`G4-speed-and-memory` Integration, Attempt 3 → Attempt 4)

Independently audited every file resolved in the post-merge conflict pass with `main` (`G4-speed-and-memory`) and confirmed zero `.main-version` files and zero conflict markers remain anywhere in the workspace:

- [model/model.odin](../../model/model.odin): Preserves both `G4` fields (`Request.known_kkc_log_probs`, `Generate_Request.draft_surface`, `Generated_Candidate.exact_canonical_kkc`) and `S08c` fields (`context_range`, `context_reserve_tokens` on both `Request` and `Generate_Request`).
- [engine/model_rank.odin](../../engine/model_rank.odin): Preserves `G4` speculative 1-beam live recovery (`rank.should_run_live_generation`, `best_kkc_draft_surface`, `known_kkc_log_probs`) and interactive live stability (`session_score_sync` staying on `rank.should_run_generation`) while threading `context_range` and `context_reserve_tokens` through Round 1, Round 2, `Generate_Request`, and beam rescoring.
- [model/gpt2/score_generate.odin](../../model/gpt2/score_generate.odin) & [model/gpt2/metal/encode_darwin.odin](../../model/gpt2/metal/encode_darwin.odin): Both CPU and Metal preserve `effective_total_tokens(max_seq)` (`min(256, max_seq)`), `select_context_pair`, `context_reserve_tokens`, and `G4`'s `use_known_kkc` prompt-token cache check (verifying exact cached KKC tokens so any prompt-length difference between `generate` and `score` safely falls back to full KKC scoring), and consistently pass `r.context_range` to `model.has_lexical_right_context(r.right, r.context_range)` so `.Line` cross-sentence right context is handled identically under `use_known_kkc` and full KKC paths.
- [model/gpt2/metal/metal_darwin.odin](../../model/gpt2/metal/metal_darwin.odin) & [model/gpt2/metal/beam_darwin.odin](../../model/gpt2/metal/beam_darwin.odin): Verified `MAX_HEAD_CHUNKS = 128` (`128 * 64 = 8,192` nodes >= `MAX_SELF_LM_TRIE_NODES_EXTENDED = 2,048`) and single-layer trie KV buffer sizing handle extended `context_range` trie sizes without overflow or buffer aliasing.
- [model/gpt2/gpt2_test.odin](../../model/gpt2/gpt2_test.odin) & [model/gpt2/metal/metal_test.odin](../../model/gpt2/metal/metal_test.odin): Both `S08c` (`256`-token budget, symmetric farthest-first trim, long-line KV-cache reuse) and `G4` (speculative beam parity, `known_kkc_log_probs` reuse, `Q6_G64`+`Q8_G64`) tests are retained intact and pass independently with fatal memory tracking.
- [design-docs/measurements.md](../measurements.md): Retains both `G4-speed-and-memory` and `S08c-context-range` measurement sections cleanly.

---

## Acceptance Check

1. **`settings.json` `context_range` (`1..=200` or `"line"`, default `40`), non-destructive invalid note, `context: false` unchanged, Settings controls, and IMK reload at next activation**: **Met.**
   - [settings/settings.odin](../../settings/settings.odin) strictly parses bare whole decimal integers `1..=200` or `"line"`, defaults missing `context_range` to `40` (`invalid_context_range = false`), falls back invalid values to `40` with `invalid_context_range = true` without overwriting `settings.json` until save, and merges/writes `"context_range"` atomically via `save_fields` while preserving unknown keys.
   - [app/konbu-ui/pages.odin](../../app/konbu-ui/pages.odin#L287-L398) and [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L536-L654) offer presets (`20`, `40`, `80`, `200`, `Whole line`) and fine steppers (`-10`, `-1`, `+1`, `+10`) covering every integer `1..=200` plus `"Whole line"`, render broken-file, retired-model, and invalid-`context_range` banners independently (each at most once, without overwriting `settings.json` until saved), and wire `model_context_range(app.cfg.context_range)` into `correct.checker_init` on the Check page.
   - [imk/model_host.odin](../../imk/model_host.odin#L311-L390) and [imk/controller_darwin.odin](../../imk/controller_darwin.odin#L716-L720) reload `context_range` and `settings_invalid_context_range` on the next `activateServer:`, display a menu note when invalid, and still read/send zero surrounding text when `context: false`.

2. **Numeric vs `"line"` boundary rules and documentation in design & Settings page**: **Met.**
   - [model/context.odin](../../model/context.odin#L127-L194), [correct/spans.odin](../../correct/spans.odin#L170-L276), and [imk/access.odin](../../imk/access.odin#L1215-L1318) retain paragraph-left / sentence-end-right in numeric mode and extend both sides to `\n`/`\r` (crossing `。`/`！`/`？`) in `"line"` mode.
   - Both [design-docs/design.md](../design.md#L474-L478) and [app/konbu-ui/pages.odin](../../app/konbu-ui/pages.odin#L371-L374) state explicitly that `"line"` reads to the line break on both sides, not where the window wraps.

3. **Single definition passed as a value; bit-identical prompts, scores, and evaluations at `40`**: **Met.**
   - Canonical constants (`DEFAULT_CONTEXT_RANGE = 40`, `MIN_CONTEXT_RANGE = 1`, `MAX_CONTEXT_RANGE = 200`, `LINE_MAX_CONTEXT_RUNES = 256`, `COMPOSITION_RESERVE_TOKENS = 112`) are defined once in [model/context.odin](../../model/context.odin#L7-L15) with compile-time `#assert` parity in [imk/model_host.odin:36-38](../../imk/model_host.odin#L36-L38) and [app/konbu-ui/check.odin:27-29](../../app/konbu-ui/check.odin#L27-L29), and passed by value through `imk`, `worker`, `model/gpt2`, `model/gpt2/metal`, `engine`, `correct`, `app/konbu-ui`, `cmd/konbu-cli`, and `cmd/konbu-eval`.
   - Pre-merge unchanged-corpus parity at `40` in [design-docs/measurements.md](../measurements.md#L700-L702) matched `G3-genmai-default` bit-identically; post-merge canonical evaluation matches `G4-speed-and-memory`'s `Q6_G64`+`Q8_G64` baseline cleanly (`mozc` `273/307 = 88.93%`, `phys_footprint = 51.61 MB`).

4. **Bounded line read (cap per side, 1 read at composition start, no `length` call, measured on long single-line doc, design 10.4 rules for every range)**: **Met.**
   - [imk/access.odin](../../imk/access.odin#L1260-L1318) caps `"line"` at `LINE_MAX_CONTEXT_RUNES = 256` runes per side, executes 1 read per side on BMP text (and at most one bounded `2 * max_chars` retry for surrogate pairs) without ever calling `length`, trims at `\n`/`\r`, and enforces design 10.4 secure-input, excluded-app (Word/Excel/PowerPoint), and unsupported-client rules for every range value.
   - Measured in `imk.test_s08c_bounded_context_range_line_long_doc_and_rules` on a 100,000-UTF-16-unit single-line document: `2` `stringFromRange` calls, `0` `length` calls, release p50 `2.62 µs` / p95 `2.75 µs`.

5. **256-token total budget, symmetric farthest-first trimming, reading/candidates never cut, composition prefix stability with per-key token count test**: **Met.**
   - [model/gpt2/prompt.odin](../../model/gpt2/prompt.odin) enforces `MAX_TOTAL_TOKENS = 256` (`effective_total_tokens(max_seq)`), trims farthest runes from the cursor first symmetrically across left and right (`select_context_pair`) without ever cutting reading or candidates, and holds the kept prefix stable across keystrokes when `context_reserve_tokens = COMPOSITION_RESERVE_TOKENS (112)` is passed (threaded through both Round 1 and Round 2 in [imk/model_host.odin:492,765](../../imk/model_host.odin#L492)).
   - Independently verified via `gpt2.test_s08c_256_token_budget_farthest_trim_and_long_line_cache_reuse` and `gpt2_metal.test_s08c_metal_long_line_prompt_cache_reuse_and_parity`: `<= 4` KKC prompt tokens/key and `0` Self-LM prompt tokens/key across keys `2..N` on a 200+200 long line on both CPU and Metal.

6. **New beyond-40-character rows, tune-half `20`/`40`/`80`/`"line"` comparison in `measurements.md`, default stays `40`, latency gates hold, `"line"` cost stated next to setting in `docs/`**: **Met.**
   - Verified natural beyond-40-character rows added to [eval/context.tsv](../../eval/context.tsv) (`270` cases / `135` pairs), [eval/correct.tsv](../../eval/correct.tsv) (`136` rows / `5,553` chars), and [eval/planted.tsv](../../eval/planted.tsv) (`116` rows / `150` errors).
   - Tune-half comparison tables for `20`, `40`, `80`, and `"line"` with quality, p50, p95, p99, mean, and load are recorded in [design-docs/measurements.md](../measurements.md#L708-L735); default remains `40`; `"line"` improvement (`+3.67 pts` `context` tune, `+2.74 pts` `planted` tune) and tail-latency cost (`+17.4%`–`+30.6%` p95, `+53.3%`–`+115.6%` p99) are reported to the owner and documented next to `context_range` in [docs/settings.md](../../docs/settings.md#L17-L29).
   - Post-merge canonical gates pass in `.raven/workflow/verify.log` and `.raven/eval/{context,check}.json` (`all_passed: true`):
     - `eval:context`: `mozc` `88.93%` (`273/307`, gate `>= 79%` PASS), `context` test `82.84%` (`+38.81 pts`, gates `>= 60%` / `+15 pts` PASS), `live_vs_classic` `270/270`, `typing_stability` `0.76%` (`0` flickers/bounces/settled changes), req p50 `8.797 ms <= 20 ms` PASS (p95 `20.917 ms`), ranking_op p50 `9.818 ms <= 20 ms` PASS, `phys_footprint = 51.61 MB <= 160 MB` PASS.
     - `eval:check`: `correct` `0.540/1k` (`3/5,553`, test `0.738/1k <= 2/1k` PASS, `0` auto FA PASS), `planted` `86.00%` (`129/150`, test `85.71% >= 40%` PASS), `doc_2000` `2,323.76 ms <= 5,000 ms` PASS, req p50 `22.078 ms` / p95 `40.906 ms`, `phys_footprint = 50.64 MB`.

7. **No theorem, invariant, witness, fault probe, test, threshold, or gate removed or weakened; coverage does not fall**: **Met.**
   - Confirmed `S08c-context-range` made no edits under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` (the latest files under `core/rank/`, `proofs/RankProofs.lean`, `proofs/extracted/Rank.lean`, and `coverage/map.json` are from the approved `G4-speed-and-memory` merge from `main`). Confirmed `tests/test_eval_context.py`, `tests/test_eval_check.py`, and `cmd/konbu-eval/main.odin` preserve all canonical checks and gates.

8. **Both low findings of `design-docs/reviews/K1-kana-input.md` resolved**: **Met.**
   - **Finding 1 (Kana findings-panel fallthrough)**: [imk/controller_darwin.odin:502-510](../../imk/controller_darwin.odin#L502-L510) and [imk/session_host.odin:2176,2211-2213](../../imk/session_host.odin#L2176) pass `fix_fallthrough_key` translated with `fix_showing = false` when `use_kana && fix_showing`, ensuring physical `a`/`z` type `ち`/`つ` after an external selection move closes the panel (verified in `imk/controller_darwin_test.odin:4950-4994`).
   - **Finding 2 (Transactional voicing OOM rollback)**: [engine/session.odin:967-1146](../../engine/session.odin#L967-L1146) (`prepare_conversion` / `commit_prepared_conversion`) and [engine/session_voicing.odin:39-329](../../engine/session_voicing.odin#L39-L329) (`prepare_settle_for_display`, `apply_kana_voicing`) perform every fallible allocation before mutating session state; `engine.test_k1_direct_kana_voicing_and_punctuation` subtest 5 sweeps `fail_idx = 0..255` across live, live+settling, and classic paths and verifies full rollback of every field.

---

## Author Logs & Independent Focused Verification

- **Author `scripts/verification.py` manifests** (under `/Users/taco/gits/tacogips/konbu/.raven/workflow/evidence`): Independently verified all 7 post-merge manifests cited in [impl-plans/progress/S08c-context-range.md](../../impl-plans/progress/S08c-context-range.md) (`821d789ac64f` `model:fetch all`, `efa07a0afd19` `model:conformance all`, `9c4a3bb178b1` `eval:context`, `425d37cc2774` `eval:check`, `66889169d5b8` `bundle`, `320f60c1ce9c` `bundle:check`, `174650a32e08` `verify:ui`): all `result = passed`, intact logs, and **`0` stale input hashes** across `41`–`128` tracked inputs each.
- **Author `.raven/workflow/verify.log`** (completed `2026-12-30 13:07`, post-dating all edits at `12:59`–`13:04`): all 10 slice checks exited `0` (`dict:build`, `model:fetch all`, `model:conformance all`, `eval:context`, `eval:check`, `verify:ui`, `bundle`, `bundle:check`, `verify:packages` `119` files, `verify:safety` `166` files / `0` findings).
- **Independent focused post-merge unit tests run in review** (covering post-merge edited packages whose direct unit tests are not run inside `verify.log`, `-o:none` with fatal memory tracking):
  - `model/gpt2` (`test_s08c_256_token_budget_farthest_trim_and_long_line_cache_reuse`, `test_speculative_beam_helpers_and_cpu_draft_parity`): **PASS** (`2/2` in `458.6 ms`, `0` leaks).
  - `model/gpt2/metal` (`-define:ODIN_TEST_THREADS=1`, `test_s08c_metal_long_line_prompt_cache_reuse_and_parity`, `test_gpt2_metal_speculative_beam_parity_and_known_kkc_reuse`): **PASS** (`2/2` in `1.18 s`, `0` leaks).
  - `engine` (`test_k1_direct_kana_voicing_and_punctuation`, `test_rank_two_round_success_fallback_and_deadline`): **PASS** (`2/2` in `2.59 ms`, `0` leaks).
  - `correct` (`test_s08c_correct_context_range_numeric_and_line`): **PASS** (`1/1` in `205 µs`, `0` leaks).
- No full test suite was run in review.

---

## Formal Coverage Assessment

- **Scope impact**: `S08c-context-range` modified no files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` and added no new `core/` procedures or exemptions. The latest changes under `core/` in this checkout (`core/rank/rank.odin`, `proofs/RankProofs.lean`, `proofs/extracted/Rank.lean`, `coverage/map.json`) come from the merged, approved `G4-speed-and-memory` slice (`should_run_live_generation`).
- **Lean (unchanged by S08c; `G4` approved baseline + `.raven/coverage/report.json`)**:
  - 7 packages (`core/text`, `core/dict`, `core/rank`, `core/segs`, `core/lattice`, `core/kana`, `core/verify`): `82/82` procedures mapped (`0` exemptions), `111/111` functional theorems, `82/82` `no_fault` obligations, `240/240` (`100%`) mutants killed. Latest `core/rank` changes verified in `G4` tracked evidence (`6fec978e8520` extraction freshness, `039243c35206` Lean build, `752170274875` audit `0` problems & `5/5` functional mutant kills).
- **Quint (unchanged by S08c; `G2`/`G4` baseline)**:
  - 3 packages (`core/request`, `core/compose`, `core/fix`): `44/44` procedures mapped (`0` exemptions), `40/40` (`100%`) model actions reached, `324/324` (`100%`) branches reached (`df16eea9d1d9`), all witnesses reachable (`f63641c59037`), `366/367` (`99.73%`) baseline + `12/12` focused mutants killed (`ab70692823d2`), tied to production Odin via `raven-ir` extraction and native `replay/{request,compose,fix}`.
- **Assessment**: Coverage is intact and non-vacuous (`126/126` `core/` procedures mapped, `0` exemptions). All `S08c` additions live in settings, UI, IMK host, worker, GPT-2/Metal prompt assembly, range correction, CLI, and evaluation outside `core/`, covered by unit tests, `model:conformance all`, `eval:context`, `eval:check`, `verify:ui`, and `bundle:check`.

### Deferred Integration Checks

Per `AGENTS.md`, `.raven/workflow/current.json`, and `.raven/workflow/verify.log`, the following remain deferred to Stage 4 integration:
- `mise run coverage:full` (cold-cache 10-package Lean/Quint/replay/mutant coverage)
- `mise run test` (complete project test suite including full `test:product`, `test:coverage-tool`, and `verify:gekko`)
- `mise run eval:dict`, `mise run eval:typing`, `mise run eval:keys`, `mise run eval:long`
- `mise run model:parity all` and `mise run model:bench`
- Owner-only live macOS IMK manual verification items in [docs/manual-check.md](../../docs/manual-check.md)
