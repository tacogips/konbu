# Word Prediction

This document describes Konbu's word prediction system across engine lookup, count-only own learning, Self-LM context scoring, calm-pause worker scheduling, inline ghost-text display with safe candidate-window fallback, `Tab` / `Space` acceptance, settings, invariants, and offline evaluation (`konbu-eval predict`).

## 1. Engine, Index, Learning, and Scoring

- **Reading-prefix dictionary lookup** (`dictfile/prefix.odin`, `engine/predict_index.odin`):
  - `dictfile.key_prefix_iter` seeks in `O(log B)` over front-coded v3 key blocks via `core/dict.find_compact_block` and stops immediately once the lexicographical prefix range ends.
  - `engine.Predict_Index` precomputes compact CSR top-K tables in a single sequential scan (~22–32 ms on `konbu.dict`, ~1.28M entries): top 64 lowest-cost strict completions per 1-kana prefix (`ぁ..ゖ`, `ー`) and top 32 per 2-kana prefix.
  - For 3+-kana and non-hiragana prefixes, `predict_index_lookup` scans at most `PREDICT_SCAN_MAX_KEYS` (`1,024`) keys and merges matching entries from the 2-kana bucket if the scan cap is reached, keeping work strictly bounded.
  - `SuggestOnlyWord` and `IsolatedWord` POS classes are filtered out, and optional pending romaji bytes (`pending_romaji`) filter candidates by valid next kana using the compiled romaji table.
- **Indexed, privacy-safe count-only own learning** (`engine/predict_learn.odin`):
  - `engine.Predict_Learning` stores bounded counts of confirmed chosen Japanese `(reading, surface)` pairs (`<= 4,096`) and confirmed chosen English words (`<= 1,024`, case-insensitive prefix lookup preserving chosen case).
  - Lookups use an open-addressed FNV-1a hash table (`PREDICT_LEARN_HASH_CAP = 8,192`, O(1) lookup and update) plus intrusive first-kana (`word_buckets`) and first-letter (`eng_buckets`) prefix chains so candidate assembly never linearly scans all learned entries.
  - English predictions come strictly from own learning only (never an English dictionary).
  - Counts persist atomically to `~/Library/Application Support/konbu/predict_learning.bin` with mode `0600` (magic `"KBL1"`, symlink/NUL/corrupt refusal), flushed on session deactivation and table teardown. No typed sentences, surrounding text, or keystroke logs are ever written.
- **Engine prediction procedure** (`engine/predict.odin`):
  - `engine.predict_assemble_drafts` and `engine.predict_finalize_drafts` (and the convenience wrapper `engine.predict_words`) assemble up to `MAX_PREDICT_CANDIDATES` (`24`) deduplicated candidates from own learning and the reading-prefix index, then sort deterministically by `(score desc, dict_cost asc, reading asc, surface asc)`.
  - Under `.Model_In_Context`, the 24 candidates are scored in one Self-LM trie pass (`model.Adapter.score_lm` on `<s> EE02 left <cand> [right]`, sharing `lm_cache`).
  - Combined score: `score = -dict_cost_weight * (dict_cost / 1000) + learn_weight * ln(1 + learn_count) + lm_left_weight * log P_LM(cand | left) + lm_right_weight * log P_LM(right | left, cand)`.
  - Calibrated Bayesian certainty over the candidate set plus a virtual unseen-word prior (`other_prior_score`):
    `certainty = exp(s_1) / (exp(other_prior_score) + sum_j exp(s_j))`.
  - **Display gate (`k >= 2` and certainty >= `0.60`)**: `show_top1` is true only when `complete_kana >= 2` (identical in Kana and Romaji modes; pending romaji bytes do not count toward `k`, and English own-learned completions require `>= 2` typed ASCII letters) AND `top1_certainty >= 0.60`.
  - **Certain particles and endings**: when `allow_ending` is enabled, `show_top1` holds, the model ran, and `right_context` is empty, `model.Adapter.continue_lm` checks up to 3 greedy continuation tokens after `left + base_surface` and attaches pure-hiragana tokens whose individual probability is `>= 0.85`, up to 3 kana.

## 2. Calm-Pause Scheduling, Display, and Acceptance

- **Calm-pause worker scheduling** (`worker/job.odin`, `worker/worker.odin`, `imk/calm.odin`, `imk/model_host.odin`, `imk/predict_host.odin`):
  - No prediction work runs while keys are arriving. At most one `PREDICT_ROUND` (`7`) job is published per calm pause (`120 ms` idle in live or classic Edit, after any Round 1 / MIXED / ENGLISH work finishes for the same `comp.gen`, and only when a resident model is ready and `settings.predict` is enabled).
  - Any newer key, Backspace, Escape, Return, mode switch, focus loss, secure input, or session close immediately cancels in-flight prediction jobs and invalidates stale results via `(session_id, comp.gen, ticket)`.
- **Ghost text inside marked text and safe fallback** (`imk/client_call.m`, `imk/predict_host.odin`):
  - When `show_top1` holds, `konbu_client_set_marked_text_ghost` draws `base_marked + ghost_suffix` inside the client's marked text with `NSColor.placeholderTextColor` and `NSUnderlineStyleNone` on the ghost suffix and places the caret strictly at `{utf16_len(base_marked), 0}`.
  - Immediately after setting marked text, `imk` checks `client_marked_range` and `document_selection` (`imk/access.odin`). If the client lacks document access (e.g., Terminal) or fails to honor a mid-marked caret (e.g., clamps selection to the end), `imk` immediately restores plain `base_marked` and shows the single top prediction in the candidate window (`Panel_Mode.Predict`) annotated `"予測"` instead.
  - Typing on, Backspace, Escape, Return, focus loss, mode switch, session close, secure input, and passthrough keys strip ghost text and clear `Session.predict` immediately so Return and non-acceptance exits never commit an unaccepted prediction.
- **Accepting predictions (`Tab` and `Space`)** (`engine/session_predict.odin`, `engine/session_keys.odin`, `imk/key_darwin.odin`, `imk/session_host.odin`):
  - When a prediction is visible (inline ghost text or candidate-window fallback), `Tab` (or any configured `keys.take_prediction` chord; `Shift+Tab` is never bound or accepted) accepts the top prediction, replaces the active word span, commits the composition, and records the chosen base word into `Predict_Learning` only after confirmed client insertion.
  - When no prediction is visible (empty, Choose, Convert, Secure, or below gate), `Tab` preserves its exact existing behavior and passes through unchanged to the client app.
  - Pressing `Space` opens the candidate list with all typed conversions first, followed by up to 5 deduplicated predictions annotated `"予測"` (`Seg_Candidate_Kind.Prediction`), selectable with the same keys (`Space`, arrows, `1`–`9`, `Return`).
- **Settings** (`settings/settings.odin`, `app/konbu-ui/{pages.odin,scene.odin,texts.odin}`):
  - `predict` boolean setting in `settings.json` and the **入力予測** toggle in the Settings window (default `true`, since all precision, latency, memory, and safety gates hold).

## 3. Session Invariants and Seeded Schedule Verification

- `engine.session_check_invariant` (`engine/session_invariant.odin`) verifies `Predict_State_Invalid`: `s.predict` is empty outside `.Edit`, empty when secure/escaped/pending commit, generation-matched, span-bounded, and never `visible` unless `show_top1` and `k >= 2` (or `>= 2` English letters) hold. `session_guard_before_commit` clears `s.predict` before any commit staging.
- `imk.session_entry_check_invariant` (`imk/calm.odin`) additionally checks `Predict_Ghost_Invalid` and `Predict_Panel_Invalid` so ghost-text length, display mode, panel mode, and `s.predict.visible` stay strictly synchronized.
- `imk.test_race_seeded_async_schedules_with_predictions` (`imk/race_regression_darwin_test.odin`) runs 60 deterministic seeded schedules interleaving early, late, stale, out-of-order, and dropped `PREDICT_ROUND`, Round 1, `MIXED_ROUND`, and `ENGLISH_ROUND` worker results with Kana/Romaji typing, Backspace, Escape, Return, Space, `Tab`, `Shift+Tab`, mode switches, focus loss, secure input, and abrupt session closes on both safe and fallback clients.

## 4. Measurement Command (`konbu-eval predict`)

```sh
python3 -B scripts/build_eval.py
../out/konbu-eval predict \
  --dict ../out/konbu.dict \
  --model-dir ../out/models/genmai-90M \
  --eval-dir eval \
  --out ../out/eval/predict_round2.json
```

Useful flags:
- `--tune-only`: evaluate the tune half only (never touches test).
- `--tune-sweep`: run a single model pass on the tune half and sweep weights and certainty thresholds on tune only.
- `--threshold F`: override certainty threshold in `[0, 1]`.
- `--no-continue`: skip the Point 8 sentence-continuation measurement.

Datasets and deterministic 50/50 tune/test splits (by `core/dict.key_hash(...) & 1`):
- `eval/context.tsv` (270 rows / 135 pairs, split by `pair_id`, exact left and right context)
- `eval/long.tsv` (40 rows, split by `id`, DP-aligned into words, left-to-right typing with empty right context)
- `eval/typing.tsv` (50 rows, split by `keys`, exact romaji key boundaries, left-to-right typing with empty right context)

## 5. Tests

- `dictfile/prefix_test.odin`: v3 reading-prefix lookup
- `model/gpt2/predict_lm_test.odin`, `model/gpt2/metal/predict_lm_darwin_test.odin`: 24-candidate Self-LM & continuation
- `engine/predict_test.odin`: prefix index, bounded scan, `k >= 2` gate, tie-break sort, hash/bucket learning index, `0600` persistence, privacy, certainty gate, endings
- `engine/session_invariant_test.odin`: prediction session invariants, `Tab` accept, dismissal, `Space` 5 marked predictions
- `worker/worker_test.odin`: `publish_predict`, LM scoring, ending continuation, cancellation
- `settings/settings_test.odin` & `app/konbu-ui/ui_test.odin`: `predict` setting default/roundtrip and UI toggle
- `imk/predict_darwin_test.odin` & `imk/race_regression_darwin_test.odin`: ghost text rendering, safe fallback, all dismissal paths, `Tab`/`Shift+Tab`/custom chord, `Space` list, calm-pause scheduling, learning persistence, privacy, and 80-trial seeded async schedule search
- `cmd/konbu-eval/predict_test.odin`: romaji mapping and continuation helpers
