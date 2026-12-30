# Progress: S08c-context-range

## Summary of Changes

Implemented configurable surrounding-context range (`context_range`: integer `1..=200` per side or `"line"`, default `40`) across settings, UI, input method, worker, model prompt/KV-cache engine, range correction, CLI, and evaluation, added beyond-40-character evaluation rows, measured `20`/`40`/`80`/`"line"` on the tune halves, and resolved both low findings from `design-docs/reviews/K1-kana-input.md`.

### 1. Settings & UI (`settings/`, `app/konbu-ui/`)
- **`settings/settings.odin`, `settings/settings_test.odin`**:
  - Added `DEFAULT_CONTEXT_RANGE :: u16(40)`, `MIN_CONTEXT_RANGE :: u16(1)`, `MAX_CONTEXT_RANGE :: u16(200)`, `Context_Range_Kind {.Chars, .Line}`, `Context_Range`, `Settings.context_range`, `Field.Context_Range` (in `ALL_FIELDS`), and `Load_Result.invalid_context_range`.
  - Strict JSON parsing accepts bare integers `1..=200` or `"line"`. Missing `context_range` defaults to `40` with no note; invalid values fall back to `40` with `invalid_context_range = true` while preserving all other fields and without overwriting `settings.json` until saved.
  - `save_fields` merges and writes `"context_range": <int>` or `"line"` atomically while preserving unknown keys.
- **`app/konbu-ui/scene.odin`, `pages.odin`, `check.odin`, `ui_test.odin`**:
  - Added a **Context range** card on the Settings page offering presets (`20`, `40`, `80`, `200`, `Whole line`) and fine steppers (`-10`, `-1`, `+1`, `+10`) covering every integer `1..=200` plus `"Whole line"`, responsive down to `320px`.
  - Explicitly states that numeric mode reads before the cursor in the paragraph and after to sentence end, whereas `"Whole line"` reads to the line break on both sides, not where the window wraps.
  - Displays non-destructive warning banners independently for retired models (`app.load_status != .Broken && app.legacy_model != .None`) and invalid `context_range` (`app.load_status != .Broken && app.invalid_context_range`), rendering each banner at most once and showing both when both conditions hold without overwriting `settings.json` until saved (review finding #1 resolved).
  - Updated `test_s08c_settings_context_range_controls_and_invalid_note` to assert the `"Invalid context_range"` banner appears exactly once and that a combined retired-model + invalid-`context_range` file displays both banners once each without overwriting `settings.json` until saved.
  - Wired `model_context_range(app.cfg.context_range)` into `correct.checker_init` on the Check page (with `#assert` matching `settings` and `model` constants).

### 2. Single Canonical Definition & Propagation (`model/`, `worker/`, `engine/`, `correct/`, `imk/`, `cmd/`)
- **`model/context.odin`, `model/model.odin`, `model/fake.odin`, `model/model_test.odin`**:
  - Replaced scattered `40` constants with single canonical constants: `DEFAULT_CONTEXT_RANGE :: 40`, `MIN_CONTEXT_RANGE :: 1`, `MAX_CONTEXT_RANGE :: 200`, `LINE_MAX_CONTEXT_RUNES :: 256`, `COMPOSITION_RESERVE_TOKENS :: u16(112)`.
  - Added `Context_Range` (`.Default` zero-value resolves to 40, `.Chars`, `.Line`), `parse_context_range`, `resolve_context_range`, `context_range_limit`, and updated `sanitize_left`, `sanitize_right` (numeric stops at sentence end; `.Line` crosses sentence end to `\n`/`\r`), and `has_lexical_right_context`.
  - Added `context_range` and `context_reserve_tokens` to `model.Request` and `model.Generate_Request`.
- **`model/gpt2/prompt.odin`, `engine.odin`, `score_generate.odin`, `gpt2_test.odin` & `model/gpt2/metal/{encode,beam,metal}_darwin.odin`, `metal_test.odin`**:
  - Enforced the 256-token total budget (`MAX_TOTAL_TOKENS :: 256`, `MAX_LM_PROMPT :: 256`) identically across CPU and Metal.
  - Implemented `select_context_pair` to drop tokens farthest from the cursor first across both left and right sides without ever cutting the reading or candidates.
  - Kept default-`40` (`context_reserve_tokens == 0`) Self-LM prompt sizing bit-identical to before so all existing prompts, scores, and evaluations at `40` match prior baselines identically.
  - Added composition reserve handling (`context_reserve_tokens = 112`) so the kept context prefix is chosen once per composition with room for a growing reading, keeping KV-cache prompt recomputation bounded (`<= 4` tokens/key KKC, `0` tokens/key Self-LM on a 200+200 long line — verified on both CPU and Metal).
- **`worker/job.odin`, `worker/worker.odin`**: Propagated `context_range` and `context_reserve_tokens` through `Job` to `model.Request` and `model.Generate_Request`.
- **`engine/model_rank.odin`, `session_keys.odin`, `long_convert.odin`**: Threaded `context_range` and `context_reserve_tokens` through ranking, session scoring, and long-text conversion.
- **`correct/recovery.odin`, `spans.odin`, `correct.odin`, `scored.odin`, `correct_test.odin`**: Removed hardcoded `40`, threaded `context_range` through `Checker`, `Batch`, `build_trimmed_left_context`, `build_trimmed_right_context` (crossing `。` in `.Line` mode), `sentence_fits_model`, and `run_sync`.
- **`imk/client.odin`, `access.odin`, `session_host.odin`, `model_host.odin`, `fix_host.odin`, `controller_darwin.odin`, `access_test.odin`, `s11_ui_launcher_darwin_test.odin`**:
  - Removed duplicate `CONTEXT_MAX_CHARS :: 40` constants; bounded `read_context`/`read_context_around` to `model.context_range_limit(cr)` (`256` runes per side in `"line"` mode, 1 read per side at composition start, never calls `length`, trims at `\n`/`\r`).
  - Reloaded `context_range` and `settings_invalid_context_range` at next `activateServer:` (with menu note when invalid), while `context: false` still sends no text.
  - Passed `COMPOSITION_RESERVE_TOKENS` for composition scoring requests and `st.context_range` to range correction.
  - Measured bounded `"line"` read on a 100,000-character single-line document (`2.62 µs` p50 / `2.75 µs` p95 in release, `2` `stringFromRange` calls, `0` `length` calls) and verified design 10.4 exclusions (Word/Excel/PowerPoint, secure input, unsupported clients) for every range value.
- **`cmd/konbu-cli/main.odin`, `cli_test.odin`**: Added `--context-range <1..200|line>` to `konbu-cli check`.
- **`cmd/konbu-eval/main.odin`, `context.odin`, `check.odin`, `check_report.odin`**: Added `--context-range` and `--tune-only` flags plus per-request latency timing in `eval:check`; updated canonical corpus counts to `270` (`context.tsv`), `136` (`correct.tsv`), `116` (`planted.tsv`).

### 3. Both Low Findings of `design-docs/reviews/K1-kana-input.md`
- **Finding 1 (findings panel fallthrough in Kana mode)**: Updated `imk/controller_darwin.odin` (`imp_handle_event`) and `imk/session_host.odin` (`session_handle_key`) to pass a second translated non-panel kana key (`fix_fallthrough_key`) when `use_kana && fix_showing`; if an external selection move closes the findings panel and falls through, physical `a` and `z` type `ち` and `つ`. Verified in `imk/controller_darwin_test.odin` (`test_k1_kana_mode_full_matrix` subtest 8).
- **Finding 2 (transactional voicing rollback on OOM)**: Refactored `engine/session.odin` (`prepare_conversion` / `commit_prepared_conversion`) and `engine/session_voicing.odin` (`apply_kana_voicing`, `prepare_settle_for_display`) so failed allocations at any point of voicing roll back all session state. Updated `engine/session_test.odin` (`test_k1_direct_kana_voicing_and_punctuation` subtest 5) to sweep every allocation site `fail_at = 0..N` across live, live+settling, and classic paths.

### 4. Evaluation, Measurements & Documentation
- Verified bit-identical parity at `context_range = 40` on the unchanged corpora (`mozc` 275/307 89.58%, `context` 217/230 94.35% / test 104/114 91.23%, `live_vs_classic` 230/230, `typing_stability` 0.76%, `correct` 0/4,268 0.000/1k, `planted` 118/134 88.06%).
- Authored beyond-40-character natural Japanese rows before running any model on them: `+20` pairs (`+40` rows) in `eval/context.tsv` (total 270), `+16` rows in `eval/correct.tsv` (total 136), `+16` rows in `eval/planted.tsv` (total 116).
- Ran `20`, `40`, `80`, and `"line"` on the tune halves for both `eval:context` and `eval:check`, recorded full tables in `design-docs/measurements.md`, kept default `40`, and reported `"line"` (`+3.67 pts` `context` tune, `+2.74 pts` `planted` tune, zero extra false alarms, at `+17.4%`–`+30.6%` p95 and `+53.3%`–`+115.6%` p99 tail latency cost) to the owner.
- Updated `design-docs/design.md`, `eval/README.md`, `docs/settings.md`, `docs/install.md`, and `docs/manual-check.md` (stating line-break vs window-wrap semantics and `"line"` latency cost next to the setting).

## Verification Commands & Evidence

### Post-Merge with `main` (`G4-speed-and-memory`, Attempt 3)
Resolved all 7 merge conflicts listed in `.raven/workflow/verify.log` while preserving both sides' meaning (and confirmed zero `.main-version` files or conflict markers remain):
- `design-docs/measurements.md`: retained both the `G4-speed-and-memory` and `S08c-context-range` measurement sections.
- `model/model.odin`: retained both `G4` fields (`Request.known_kkc_log_probs`, `Generate_Request.draft_surface`) and `S08c` fields (`context_range`, `context_reserve_tokens`).
- `engine/model_rank.odin`: retained `num_beams = gen_beams` (live 1-beam / pause 5-beam) and `draft_surface` from `G4` alongside `context_range` and `context_reserve_tokens` from `S08c`.
- `model/gpt2/score_generate.odin` & `model/gpt2/metal/encode_darwin.odin`: retained both `known_kkc_log_probs` prompt-cache checks and `total_cap := effective_total_tokens(max_seq)`, and updated `use_known_kkc`'s `model.has_lexical_right_context(r.right, r.context_range)` check so `.Line` cross-sentence right context stays consistent with `has_lex_right`.
- `model/gpt2/gpt2_test.odin` & `model/gpt2/metal/metal_test.odin`: retained all `S08c` tests alongside `G4` speculative-beam, `known_kkc_log_probs`, and `Q6_G64`+`Q8_G64` tests.

### Verified via `scripts/verification.py` (Post-Merge)
| Check | Hash | Result | Evidence Log |
|---|---|---|---|
| `mise run model:fetch all` | `821d789ac64f45ff90780a7aa3c677394533a3ac300f58a909f142837741ad20` | passed | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/821d789ac64f45ff90780a7aa3c677394533a3ac300f58a909f142837741ad20-1798603251055374000.log` |
| `mise run model:conformance all` (`--alone`) | `efa07a0afd197dca82f9dec82239c3db22c34669029912a56034c798a3a8ed34` | passed | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/efa07a0afd197dca82f9dec82239c3db22c34669029912a56034c798a3a8ed34-1798603258142377000.log` |
| `mise run eval:context` (`--alone`, `Q6_G64`+`Q8_G64`, `all_passed=true`, req p50 `8.69 ms`, p95 `20.77 ms`, footprint `51.66 MB`) | `9c4a3bb178b194c08a92224d732261154e3733cae9b516f889256587e202795c` | passed | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/9c4a3bb178b194c08a92224d732261154e3733cae9b516f889256587e202795c-1798603334212202000.log` |
| `mise run eval:check` (`--alone`, `Q6_G64`+`Q8_G64`, `all_passed=true`, `correct` `0.540/1k`, `planted` `86.00%`, `doc_2000` `2,319.19 ms`) | `425d37cc277413431b2fe0135bb54fd9361b14ebc23fc535f616368efa51aef8` | passed | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/425d37cc277413431b2fe0135bb54fd9361b14ebc23fc535f616368efa51aef8-1798603369597565000.log` |
| `mise run bundle` | `66889169d5b86ebbe722e8c40b0727b7fcc4587d5cd24ff91e3ece4bd3f52aa8` | passed | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/66889169d5b86ebbe722e8c40b0727b7fcc4587d5cd24ff91e3ece4bd3f52aa8-1798603388442155000.log` |
| `mise run bundle:check` (`--alone`) | `320f60c1ce9c81ee01f1562908ad673049d256e5f590842e19f2730772714b14` | passed | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/320f60c1ce9c81ee01f1562908ad673049d256e5f590842e19f2730772714b14-1798603406185188000.log` |
| `mise run verify:ui` (`--alone`) | `174650a32e08d4fbfc2a7f6a8f33e757890c458dbee672213a90a39fae89f7d2` | passed | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/174650a32e08d4fbfc2a7f6a8f33e757890c458dbee672213a90a39fae89f7d2-1798603409944890000.log` |

### Direct Unit, Sanitizer, Static & Tune-Sweep Checks
- `mise run verify:packages` — **PASS** (Darwin imports checked in 119 production files; all package dependency rules satisfied).
- `mise run verify:safety` — **PASS** (166 files, 0 findings; 6/6 scanner tests, 7/7 safety example tests).
- `mise run verify:ui` — **PASS** (`settings` 7/7, `model/fetch` 9/9, `app/konbu-ui` 20/20, `test_ui.py` smoke ok, `test_model_fetch_lifecycle.py` pass).
- `python3 -B tests/test_imk_client.py` — **PASS** (68/68 debug + 68/68 ASan + 68/68 release + static guards; 100k-char single-line bounded read release p50 `2.62 µs` / p95 `2.75 µs`).
- `odin test` on changed/merged packages (with fatal memory tracking, post-merge):
  - `settings`: 7/7 PASS
  - `model`: 4/4 PASS
  - `model/gpt2`: 13/13 PASS (all `S08c` + `G4` tests)
  - `model/gpt2/metal` (`-define:ODIN_TEST_THREADS=1`): 17/17 PASS (all `S08c` + `G4` tests)
  - `worker` (`-define:ODIN_TEST_THREADS=1`): 15/15 PASS
  - `engine`: 78/78 PASS
  - `correct`: 14/14 PASS
  - `cmd/konbu-cli`: 3/3 PASS
  - `cmd/konbu-eval`: 12/12 PASS
- `python3 -B tests/test_eval_context.py` & `python3 -B tests/test_eval_check.py` — **PASS** (`context.tsv` 270 cases / 135 pairs; `correct.tsv` 136 rows / 5,553 chars; `planted.tsv` 116 rows / 150 errors).
- Tune-half `20`/`40`/`80`/`line` runs (`.raven/konbu-eval {context,check} --context-range <V> --tune-only`) — **PASS**.

## Unverified / Deferred Items
- **Full suite & formal coverage (deferred to integration stage 4 per `AGENTS.md`)**:
  - `mise run test` (full project test suite)
  - `mise run coverage:full` (uncached Lean/Quint/replay/mutant coverage; note `core/`, `proofs/`, `specs/`, `replay/`, and `coverage/` were not modified in this slice)
  - `mise run eval:keys` and `mise run eval:long`
  - `mise run model:parity all` and `mise run model:bench`
- **Live macOS IMK manual checks (owner-only, never installed/registered by automation)**:
  - All items in `docs/manual-check.md`, including live TextEdit/Safari/Terminal/Office behavior with `context_range` set to `80` and `"line"`, and visual confirmation of the **Context range** controls in `konbu-ui`.
