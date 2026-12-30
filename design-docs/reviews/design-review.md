# Independent Design Review

Date: 2026-12-27  
Reviewed: [design.md](../design.md), [slices.json](../../impl-plans/slices.json)  
Against: [requirements.md](../requirements.md) (R1–R10), [research.md](../research.md), `vendor/raven`, `vendor/gekko`, macOS SDK headers (`IMKInputController.h`, `IMKServer.h`), `.raven/downloads`, and `.raven/experiments/design2` probes/logs.

**Decision: Approved** (0 high, 0 medium, 2 low findings).

---

## Verification of Prior Review Findings (F1–F11)

All eleven findings from the prior review were independently checked against the revised `design.md`, `impl-plans/slices.json`, `vendor/raven`, `vendor/gekko`, SDK headers, downloaded model metadata, and the `.raven/experiments/design2` probes:

- **F1 (`lean-odin/` deletion) — Resolved**: Section 15.1 and `S01` now remove only `lean-odin/lean.odin`, preserving `lean-odin/` and its Raven symlinks (`Audit.lean`, `audit_axioms.py`, `bindings.py`, `runtime.c`), plus `ir` and `quint-odin`, and requiring `scripts/raven-setup.py` to succeed.
- **F2 (Obligation coverage enforcement) — Resolved**: Section 5.4 specifies the planned `*_ok` no-fault theorems and their preconditions/shell enforcement; Section 15.1 adds Step 4 (requiring a `no_fault` theorem for every Lean-mapped procedure whose extraction emits `P_no_fault`, cross-checked against `raven-ir obligations`, mechanically checking conclusion shape on distinct bound variables, transitive freedom from faulting constants used by `P`, and an existential `witness` theorem for hypotheses) plus Step 5's Quint fault probe (injecting a guaranteed overflow at the start of each mapped procedure in a copy and requiring unchanged `safe` to fail). Verified against `vendor/raven/ir/emit_lean_adv.odin` (`la_emit_no_fault`), `vendor/raven/ir/emit_lean.odin`, `.raven/experiments/design2/Check.lean`, and `.raven/experiments/logs/design2-nofault.log` (1 valid accepted, 7 invalid/vacuous/absurd/special-case forms rejected). `tests/coverage_negative.py` now tests all 16 failure modes.
- **F3 (`zenz` weight precision & CPU fallback unlinking) — Resolved**: Section 4.3 stores separate `f16` (29 MB) and `f32` (58 MB) matrix sections in `konbu.weights` for `zenz` alongside `f16` n-gram tables (34 MB) so each backend maps zero-copy without runtime conversion; BF16→`f32` is exact and BF16→`f16` is exact in `f16`'s normal range (10 vs 7 mantissa bits) with subnormal/underflow rounding count reported and overflow failing conversion. Section 8.6 and `S09` keep the CPU path always linked (matching R7), unlinking only a losing `model/zenz/metal` package.
- **F4 (Multi-request `Check` and `Rank` round 2) — Resolved**: Range correction (`core/fix`, Sections 10.2–10.3) drives one batch at a time with sentence-based progress (`in_part <= 32`), dedicated deadlines (500 ms per batch, 15 s total), and invariants `batches_in_order` and `check_ends`. Second-search `Rank` round 2 (`core/compose`, Sections 5.3 & 7.1) holds round 1 (`held: bool`) under the same absolute per-adapter `rank_deadline_ms` (60 ms for `zenz`, 200 ms for `RWKV`), revises the display at most once per key (`revised_once`), and falls back to round 1 on failure, deadline, or reload (`held_resolved`).
- **F5 (`actualRange`, exceptions, Office exclusions) — Resolved**: Section 10.4 separates **Exact** (`actualRange == requested`, for replacement/undo) from **Context** (cursor-anchored, tolerating EOF clamping and split surrogate pairs). Section 8.7 records `imk/client_call.m` (~60 lines Objective-C `@try/@catch`, verified at `-o:none` and `-o:speed` in `.raven/experiments/design2/exc/`). The Word/Excel/PowerPoint bundle-ID exclusion sits inside the single `selectedRange` wrapper, covering context reads, undo, and range correction.
- **F6 (Classic conversion model ranking) — Resolved**: Sections 7.1 & 7.3 run model requests in both live and classic modes and add `Convert` mode (first Space converts inline and allows one late model revision; second Space opens the frozen `Choose` list). Invariants `classic_quiet`, `choice_frozen`, and `revised_once` plus witnesses for pre- and post-Space arrival are specified.
- **F7 (Controller init/dealloc, non-blocking model switch, worker startup) — Resolved**: Section 12 specifies `initWithServer:delegate:client:` and `dealloc` chaining through `objc_msgSendSuper`, the session-id ivar, non-retaining session table cleared in `inputControllerWillClose` and `dealloc`, and `[controller client]` lookup on main-queue callbacks (probed in `.raven/experiments/design2/ctl/` with `nil` server/client and the `Client` procedure table). `core/request` adds `reload` and `opened` so model changes never block the main thread and close the old adapter before opening the new one; the worker starts on first `activateServer:` without submitting GPU work.
- **F8 (Raven CLI mechanics) — Resolved**: Section 15.1 and `S01` specify `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native`, `RAVEN_LEAN_SRC=.`, `RAVEN_LEAN_OLEAN=.raven/coverage/olean`, `raven-lean olean` (verified in `vendor/raven/cli/lean.odin:192` and `vendor/raven/lean-odin/audit_axioms.py` to run full kernel replay and axiom/sorry/attribute audit in `defs` mode while publishing `.olean` files for the generated checker via `LEAN_PATH`), and `raven-quint simulate` + direct `odin build` with `scripts/odin_flags.py` and `-collection:konbu=.raven/coverage/src` (verified in `.raven/experiments/logs/design2-replay.log`).
- **F9 (Evaluation gates, package boundary, memory metric) — Resolved**: Blocked-model gate is now numeric (`p99 <= 16 ms`, `p50 <= max(1.25x, +0.5 ms)` in alternating runs) plus a deterministic check that all 300 keys finish while the adapter stays blocked; controller benchmarks run in `konbu --self-test --bench` and merge into `.raven/eval/report.json` so `cmd/*` never imports `imk`; footprint is defined as `ri_phys_footprint` with `ri_resident_size` printed alongside.
- **F10 (Tokenizer formats & `nagamochi` parity) — Resolved**: `konbu-model` parses both `vocab.json`+`merges.txt` (`zenz`) and `tokenizer.json` (`nagamochi`) into one compiled merge table in `konbu.weights` read by `model/bpe`; `nagamochi` parity uses the published Python `modeling_rwkv7.py` + `tokenizer.json` in a pinned-hash `.raven/tools` environment.
- **F11 (Loose ends) — Resolved**: `ComposeProofs.lean` dropped; `konbu-ui` check page includes offer (c) candidate choice; `konbu-ui` is reaped non-blockingly via `DISPATCH_SOURCE_TYPE_PROC` + `WNOHANG`; Cocoa↔top-left coordinate conversion (`overlay.from_cocoa` using `NSScreen.screens[0]`) is specified and tested across multi-display layouts; `single_kanji/README.md` was verified to hold no licence terms.

Additional cross-checks verified sound:
- `zenz-v3.5-xsmall/modeling_zenz_hc.py:392` confirms `logits = F.linear(hidden, self.embed_tokens.weight)` (embedding weight reused as output head despite `tie_word_embeddings=False` in `config.json`), and both model READMEs confirm `add_special_tokens=False` (no BOS token) with `eos_token_id = 3`.
- `boundary.def` costs are `0..9,000`, keeping path cost bounds (`64 * 3 * 32,767`) well within `i32` and `mix` (`10 * lp500 - 7 * cost`) well within `i64`.
- `IMKInputController.h:284-296` confirms `doCommandBySelector:commandDictionary:` dispatches to `menuAction:` on the controller with `infoDictionary` (`kIMKCommandMenuItemName`, `kIMKCommandClientName`).
- `vendor/gekko/text_field/field.odin:17` (`MAX_MULTI_BYTES :: 16384`) accommodates 2,000 Japanese characters (~6,000 UTF-8 bytes) for `konbu-ui`'s check page, and `vendor/gekko/window` supports unattended test mode.
- Requirements R1–R10 are all delivered by `design.md` and `impl-plans/slices.json` with concrete, measurable acceptance criteria and clean slice dependencies.

---

## Findings

### Low Severity

#### L1 (Low) — `core/request` should explicitly drain `waiting` when `model` transitions to `Off`
- **Requirement / Area**: R6, R9, `design.md` Section 9.1, `slices.json` (`S01`).
- **Evidence**:
  - Section 9.1 states that while `model == Loading`, the latest request sits in `waiting`, and that a failed `opened` or three consecutive `Failed` results set `model` to `Off` (where `take` will not return `Score`).
  - The invariant `none_forgotten` states: *"Every published request ends in exactly one of: superseded or invalidated, returned by `reload`, or a `finish` with `Status` or `Scores`."*
  - If a request is in `waiting` when `opened(version, false)` or the third `finish(Failed)` transitions `model` to `Off`, leaving `waiting != 0` undrained would strand its `Job` until a future `reload` or `stop` and violate `none_forgotten`.
- **Required change**: In `S01` (`core/request` and `specs/request_spec.qnt`), have `opened(_, false)` and a `finish(Failed)` that switches `model` to `Off` also drain and return any `waiting` request as `Cancelled` (just as `reload` does) so main frees the `Job` and resolves any held round 1 or active check.

#### L2 (Low) — Section 3 package table omits `dictfile` and model adapters for `app/konbu-ui`
- **Requirement / Area**: R5, R7, `design.md` Section 3, `slices.json` (`S11`, `S12`).
- **Evidence**:
  - Section 3's package table lists `app/konbu-ui` `May import` as `engine, correct, worker, settings, gekko`.
  - Section 11.2, `S11`, and `S12` require `konbu-ui` to run range correction with the dictionary and selected model as well as model download/conversion, so `app/konbu-ui` must also import `dictfile`, `model`, `model/zenz`, and `model/rwkv` (note that the `verify:packages` rules below the table already allow this, since they only restrict `core/*`, `engine`, `correct`, `worker`, `imk`, adapter-to-adapter, and `cmd/*`).
- **Required change**: When updating package docs in `S11`/`S12`, align `app/konbu-ui`'s `May import` row in Section 3 with the `verify:packages` rule (adding `dictfile` and the model packages).

---

## Coverage Assessment (`mise run coverage`)

Section 15 and `S01` define a rigorous, mechanically enforced coverage pipeline that closes all three gaps from the prior review (F1, F2, F8):

1. **No hidden or unmapped core code**: Every package under `core/` and every procedure (including private ones) is discovered via `core:odin/parser`; file-scope `when` and nested procedures are rejected; unmapped procedures and stale map entries fail Step 1.
2. **No stale or hand-edited extractions**: Step 2 runs `raven-ir check-lean` / `check-quint --fragment=advanced` against checked-in extractions with `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native`.
3. **No vacuous theorems, `sorry`, or custom axioms**: Step 3 compiles proof modules and imports into a fresh `.raven/coverage/olean` via `raven-lean olean` (which runs `audit_axioms.py defs` — replaying every declaration and theorem body through the Lean kernel and forbidding `sorryAx`, custom axioms, `Lean.ofReduceBool`, `Lean.trustCompiler`, `unsafe`, `@[implemented_by]`, `@[extern]`, and `@[csimp]`) and checks that each mapped theorem's elaborated statement contains the extracted constant of the mapped procedure. Step 7 (mutation testing, 100% of mapped procedures with ≥1 killed mutant and ≥80% overall) prevents tautological mappings like `f x = f x` and weak Quint invariants.
4. **Enforced fault-freedom obligations**: Step 4 enforces a `no_fault` theorem for every Lean-mapped procedure emitting `P_no_fault` (cross-checked against `raven-ir obligations`), mechanically rejecting partial-correctness implications (`f x = .ok y → ...`), hidden wrappers, constant arguments, and contradictory preconditions (via a matched existential `witness`), and printing preconditions in the report for human review. Step 5 enforces Quint fault coverage via a per-procedure injected overflow probe against unchanged `safe`.
5. **Production-linked Quint replay**: Step 6 builds instrumented replay drivers directly with `scripts/odin_flags.py` and `-collection:konbu=.raven/coverage/src`, checking 100% action reachability and ≥95% branch-outcome coverage while comparing every state field and return value.
6. **Negative self-tests**: `tests/coverage_negative.py` runs in `mise run test` and verifies both failure and failure reason for all 16 bypass scenarios.

With L1 addressed in `S01`, `mise run coverage` cannot be satisfied by empty mappings, stale extractions, or unproved fault obligations.
