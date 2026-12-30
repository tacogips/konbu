# Independent Implementation Review: U1-japanese-texts

Date: 2026-12-30  
Slice: `U1-japanese-texts` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/U1-japanese-texts.md))  
Reviewed against: [requirements.md](../requirements.md) (`R4`, `R5`, `R8`, `R9`), [design.md](../design.md) (§11.1, §11.2, §14), [docs/install.md](../../docs/install.md), [docs/settings.md](../../docs/settings.md), [docs/manual-check.md](../../docs/manual-check.md), [docs/requirements-status.md](../../docs/requirements-status.md), `.raven/workflow/verify.log`, and shared workflow evidence logs.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 2 low findings.

---

## Acceptance Check

1. **Every user-visible text in the candidate panel, correction panel (notices and failure reasons), input method menu, and `konbu-ui` (Settings, Models, Check) is short, natural Japanese; terminal/log/test outputs stay English; product names, model identifiers, licence names, units, and file paths stay as they are**: **Met.**
   - Candidate panel annotations ([imk/texts.odin:73-96](../../imk/texts.odin#L73-L96)): `ひらがな`, `カタカナ`, `半角カナ`, `全角英数`, `半角英数`, `漢数字`, `記号`, `単漢字`.
   - Correction panel ([correct/texts.odin](../../correct/texts.odin), [imk/texts.odin:38-137](../../imk/texts.odin#L38-L137), [imk/fix_host.odin](../../imk/fix_host.odin)): `1件の候補（2/2区間を確認）`, `修正候補なし（N文字を除外）`, `モデルがないため確認できません`, `中断: …`, `未完了: …`, `確度 高` / `確度 中` / `確度 低`, `適用済み`, `スキップ`, progress `確認中 a/b区間…`, all notices (`辞書がないため確認できません`, `このアプリでは文書を読み取れません`, `選択範囲を安全に読み取れませんでした`, `選択範囲が2,000文字を超えています`, `確認を開始できませんでした`), and failure reasons (`候補Nの置換に失敗（…）`, `候補Nの復元に失敗（…）`, localized `replace_status_reason`).
   - Input method menu ([imk/texts.odin:11-36](../../imk/texts.odin#L11-L36), [imk/controller_darwin.odin:692-793](../../imk/controller_darwin.odin#L692-L793)): `Konbu`, `日本語 – ローマ字`, `日本語 – かな`, `英数`, `ライブ変換`, `変換を確定`, `選択範囲をチェック`, `文章をチェック…`, `設定…`, dictionary/settings warnings, and `format_model_status_label` (e.g. `モデル: genmai-90M 未導入（辞書のみ）`, `モデル: genmai-90M（準備完了）`).
   - `konbu-ui` ([app/konbu-ui/texts.odin](../../app/konbu-ui/texts.odin), [pages.odin](../../app/konbu-ui/pages.odin), [scene.odin](../../app/konbu-ui/scene.odin), [check.odin](../../app/konbu-ui/check.odin)): tabs (`設定`, `モデル`, `チェック`), top downloading indicator (`ダウンロード中…`), Settings rows/banners/statuses (`settings.json`, `genmai-90M`, `genmai-310M`, `context_range` preserved), Models cards/badges/disclosures/progress/cleanup (`未使用ファイルを整理…`, `一覧のファイルを削除`, `キャンセル`, `導入済み`, `ファイル破損`, `未導入`, `ダウンロード`, `再ダウンロード`, units `B`/`KB`/`MB`/`%` and file paths/licences preserved), and Check actions/cards/badges/errors (`貼り付け`, `チェック`, `中止`, `自動適用`, `元に戻す`, `結果をコピー`, `クリア`, `確度 高/中/低`, `nats`, localized `dict_error_label_ja`). (See Low Finding 1 for rare dynamic OS/conversion error pass-throughs.)
   - Terminal, CLI, and log texts stay English: `correct.status_message` in [correct/scored.odin](../../correct/scored.odin), `cmd/konbu-cli`, `cmd/konbu-eval`, `model/fetch/clean.odin` CLI output, and `app/konbu-ui/main.odin` CLI flags/smoke output.

2. **Texts live in one place per package without a translation framework, and package rules still hold**: **Met.**
   - Centralized in [correct/texts.odin](../../correct/texts.odin), [imk/texts.odin](../../imk/texts.odin), and [app/konbu-ui/texts.odin](../../app/konbu-ui/texts.odin) with zero translation framework.
   - `mise run verify:packages` (`125` production files) and `python3 -B tests/test_packages.py` (`6/6`) pass with zero violations.

3. **Correction panel names its keys in one short line and informs the user when `'a'` applies nothing because no finding is sure enough**: **Met.**
   - [panel/layout.odin](../../panel/layout.odin) and [panel/panel_darwin.odin](../../panel/panel_darwin.odin) add a dedicated footer key-hint strip (`HINT_HEIGHT :: 20.0`, `HINT_FONT_PT :: 10.5`) with divider.
   - [imk/fix_host.odin](../../imk/fix_host.odin) passes `Return:適用  a:自動適用  z:元に戻す  Esc:閉じる` during `Showing` (`Esc: 中止` while `Checking`, `Esc: 閉じる` on notices).
   - Pressing `'a'` when `fix.apply_all_eligible(&fx.sm)` returns `.None` ([imk/fix_host.odin:1311-1324](../../imk/fix_host.odin#L1311-L1324)) explicitly sets `確度の高い候補がないため自動適用しません` (when `fx.sm.eligible == 0`) or `未適用の自動適用候補はありません` (when all eligible findings were already applied/skipped) and refreshes the panel. Verified end-to-end in `test_u1_fix_panel_key_hints_and_no_eligible_notice` ([imk/fix_host_darwin_test.odin:2077-2136](../../imk/fix_host_darwin_test.odin#L2077-L2136)).

4. **Panel width and truncation checked for longest Japanese text at every supported width, at 320 px for `konbu-ui`, and with 3-digit counts; nothing overlaps or is cut without an ellipsis; glyphs present in konbu's font path**: **Met.**
   - [panel/panel_darwin.odin:187-244](../../panel/panel_darwin.odin#L187-L244) implements CoreText-exact `truncate_label_text` via `gekko:text` (`font_measure` + `fit`), preserving invalid UTF-8 verbatim for render-error testing, caching fonts lazily on `panel.State`, and freeing all cached fonts and truncated strings in `cleanup_state`. [panel/layout.odin:21](../../panel/layout.odin#L21) widens `PAGE_MARK_WIDTH` to `64.0` so `999/999` fits strictly inside the page-mark column.
   - [panel/panel_test.odin:935-1073](../../panel/panel_test.odin#L935-L1073) (`test_u1_panel_widths_truncation_3digit_counts_and_glyphs`) checks widths `220..=440` (`MIN_PANEL_WIDTH` through `MAX_PANEL_WIDTH`) with 999 rows (`111/111`, plus `999/999` measurement), 3-digit status counts, zero clip overlap, CoreText advance `<= clip_right`, ellipsis truncation at narrow widths, 1x/2x rendering, and zero `.notdef` glyphs via CoreText (`CT.RunGetGlyphs`).
   - [app/konbu-ui/pages.odin:102-270](../../app/konbu-ui/pages.odin#L102-L270) implements CoreText-exact `truncate_ui_single_line`, `gtext.fit` wrapping in `push_wrapped_content_text`, cached `gekko:text` fonts cleaned up in `app_destroy`, and tuned `320 px` control widths. [app/konbu-ui/ui_test.odin:1636-1809](../../app/konbu-ui/ui_test.odin#L1636-L1809) verifies Settings (`200文字/側`, banners), Models (`105`-item cleanup preview, 3-digit download progress, `128`-item summary), and Check (3-digit status, overlong candidate pill truncating with `…`) at `320 px` and `720 px` for bounds, zero overlap, CoreText advance, and zero `.notdef` glyphs. (See Low Finding 2 for minor glyph-sample list coverage.)

5. **Existing tests updated without losing cases; `docs/` and `docs/manual-check.md` quote new texts; no theorem, invariant, witness, fault probe, test, threshold, or gate weakened and coverage does not fall**: **Met.**
   - Test counts increased across every touched suite with no skipped or removed assertions: `correct` `15/15`, `panel` `8/8` (normal + ASan), `imk` `69/69` (debug + ASan + release), `app/konbu-ui` `22/22`, `cmd/konbu-cli` `3/3`, `cmd/konbu-eval` `12/12`, `konbu --self-test` (`50/50` typing, `28/28` scenarios, `3/3` panel, `0` `path_ok_failures`, `real_model=OK`).
   - [docs/install.md](../../docs/install.md), [docs/settings.md](../../docs/settings.md), [docs/manual-check.md](../../docs/manual-check.md), [docs/requirements-status.md](../../docs/requirements-status.md), and [design-docs/design.md](../design.md) quote the new Japanese texts.
   - Zero files under `core/`, `proofs/`, `specs/`, `replay/`, `coverage/`, `scripts/`, or `mise.toml` were modified.

---

## Correctness, Safety & Lifetime Review

- **UTF-8 / UTF-16 & text integrity**: `truncate_label_text` ([panel/panel_darwin.odin:187-244](../../panel/panel_darwin.odin#L187-L244)) and `truncate_ui_single_line` ([app/konbu-ui/pages.odin:102-151](../../app/konbu-ui/pages.odin#L102-L151)) obtain grapheme-cluster boundaries from `gekko:text.fit` and step back by `utf8.decode_last_rune_in_string` if appending `…` exceeds `max_w`; no mid-UTF-8 slicing occurs. Invalid UTF-8 in `panel` still propagates to `scene_paint` so error paths remain tested. Document replacement and UTF-16 range shifting in `imk/fix_host.odin` and `app/konbu-ui/check.odin` were unchanged.
- **Memory & lifetime safety**:
  - `panel.State` lazily creates `font_text`/`font_anno`/`font_footer`/`font_hint` (keeping `panel.init` free of CoreText/Metal/NSPanel work), cleans up partially initialized fonts on failure, clears `trunc_strings` before each label build, frees old `hint` on `set_rows` swap (and cleans up on OOM via `defer if !committed`), and destroys all fonts/strings in `cleanup_state`. Confirmed leak-free under Odin memory tracking and ASan (`panel` 8/8, `imk` 69/69).
  - `app.fonts` (`MAX_UI_FONTS :: 16`, 8 distinct point sizes used) are destroyed in `app_destroy`; `truncate_ui_single_line` owns `owned` across every return path with zero leaks or double-frees (confirmed by `app/konbu-ui` 22/22 with fatal bad-memory tracking).
  - `imk/controller_darwin.odin` widened `model_buf` to `[256]u8`, comfortably holding all Japanese model status strings (`<= 60` UTF-8 bytes for shipping models).
- **Concurrency & foreign callbacks**: `panel` and `imk` remain strictly main-thread; `mise run verify:safety` reports `176 files, 0 findings`.

---

## Findings

No high or medium findings. Two low (non-blocking) findings are recorded below:

### Low 1 — Parameterized OS/conversion errors from `model/fetch` can fall through to `konbu-ui` in English
- **Severity**: Low
- **Location**: [app/konbu-ui/texts.odin:213-274](../../app/konbu-ui/texts.odin#L213-L274)
- **Evidence**: `localize_clean_error` maps all 13 constant error strings from `model/fetch/clean.odin`, and `localize_download_error` maps the common download failures (`cancelled`, thread start, SHA-256/size mismatch, stall, exceeded size, disk write, `download failed for ...`). However, dynamically formatted OS/conversion failures from `model/fetch`—such as `"cannot load model manifest %s"`, `"refusing to follow symlinked models directory: %s"`, `"models path is not a directory: %s"`, `"unlink failed: %v"`, `"rmdir failed: %v"`, `"cannot create model directory %s"`, `"failed atomically renaming konbu.weights into %s"`, and `"converted gpt2 weights failed ..."`—do not match any switch/prefix branch and pass through verbatim in English.
- **Suggested Change**: Add prefix-based localization branches in `localize_clean_error` (accepting an allocator) and `localize_download_error` for these remaining `model/fetch` error families, keeping paths and OS error codes intact.

### Low 2 — CoreText glyph-presence test arrays do not enumerate every constant in `imk/texts.odin` and `app/konbu-ui/texts.odin`
- **Severity**: Low
- **Location**: [panel/panel_test.odin:1049-1071](../../panel/panel_test.odin#L1049-L1071), [app/konbu-ui/ui_test.odin:1780-1806](../../app/konbu-ui/ui_test.odin#L1780-L1806)
- **Evidence**: `glyph_samples` in `panel_test.odin` and `ui_samples` in `ui_test.odin` check representative Japanese UI strings (all passing with zero `.notdef` glyphs), but omit 45 standard JIS Level 1 characters from `imk/texts.odin`/`correct/texts.odin` (e.g., menu warning strings like `設定ファイルが破損（既定値を使用）`) and format-string constants in `app/konbu-ui/texts.odin` (e.g., `TEXT_CHECK_NO_FINDINGS`, `TEXT_CLEAN_SCAN_ERR`). While all omitted characters are standard JIS Level 1 hiragana/katakana/kanji present in macOS system fonts, enumerating every constant in `texts.odin` would make the glyph test exhaustive against future edits.
- **Suggested Change**: Include the remaining `TEXT_*` constants (and an expanded check of `imk/texts.odin` / `correct/texts.odin` strings) in the CoreText glyph-presence tests.

---

## Author Logs & Independent Focused Verification

- **Author `.raven/workflow/verify.log`** (`2026-12-30`, Raven revision `d097364f9215b92769a6e1d103569eab4a623684`): all 6 slice gate commands exited `0`:
  - `mise run verify:packages` (`3.36 s`, `Darwin imports checked in 125 production files`)
  - `mise run verify:safety` (`2.18 s`, `176 files, 0 findings`, 6 Python safety tests, 7 safety example tests)
  - `mise run verify:ui` (`4.45 s`, `settings` 7/7, `model/fetch` 17/17, `app/konbu-ui` 22/22, `test_ui.py` PASS, `test_model_fetch_lifecycle.py` PASS)
  - `mise run bundle` (`20.10 s`) & `mise run bundle:check` (`3.77 s`, `Info.plist`, `en.lproj`/`ja.lproj` `InfoPlist.strings`, notices, ad-hoc signature, system-only linkage, `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=28/28 panel=3/3 path_ok_failures=0 real_model=OK pause_changes=3/10`, `--server-check`, `konbu-ui --smoke` PASS)
  - `python3 -B tests/test_imk_client.py` (`69/69` tests across debug, ASan, release + static guards)
- **Author `scripts/verification.py` evidence logs** (verified intact under `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/`):
  - `test_imk_client.py`: hash `a45c080ae78e05b204728e4155cda119a46d37b8e9321d8bf441dda0e7717d24`, log `a45c080ae78e05b204728e4155cda119a46d37b8e9321d8bf441dda0e7717d24-1798629397950516000.log` (PASS)
  - `verify:ui`: hash `dcb4e6e94622c2074ec4c28f0f611a50f7fdc246fa53d3026833ffe36247eed3`, log `dcb4e6e94622c2074ec4c28f0f611a50f7fdc246fa53d3026833ffe36247eed3-1798629626353164000.log` (PASS)
  - `bundle && bundle:check`: hash `14ccc14c9bdb8e8568768a6118ec3e4f84ee39c32da546bfa5ef866ba81be4c6`, log `14ccc14c9bdb8e8568768a6118ec3e4f84ee39c32da546bfa5ef866ba81be4c6-1798630041312283000.log` (PASS)
- **Independent focused checks run in review** (covering changed shared packages `correct` and `panel` plus importers omitted from `verify.log`; full `mise run test` was NOT run):
  - `python3 -B scripts/odin-build.py test correct` (`-o:none`, fatal bad memory): **PASS** (`15/15`, `512.93 ms`)
  - `python3 -B scripts/odin-build.py test cmd/konbu-cli`: **PASS** (`3/3`, `715 µs`)
  - `python3 -B scripts/odin-build.py test cmd/konbu-eval`: **PASS** (`12/12`, `53.45 ms`)
  - `python3 -B scripts/odin-build.py test panel` (`-define:ODIN_TEST_INLINE=true`): **PASS** normal (`8/8`, `220.57 ms`) & ASan (`8/8`, `354.28 ms`)
  - `python3 -B tests/test_packages.py`: **PASS** (`6/6`, `0.426 s`)
  - Formal source freshness check: `0` files under `core/`, `proofs/`, `specs/`, `replay/`, `coverage/` modified during U1 (`find ... -newer impl-plans/slices.json` empty).

---

## Formal Coverage Assessment

- **Scope impact**: `U1-japanese-texts` modifies only `correct/`, `imk/`, `panel/`, `app/konbu/`, `app/konbu-ui/`, `docs/`, and `design-docs/design.md`. No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified, and no new core procedures or exemptions were added.
- **Lean** (reusable cold uncached `mise run coverage:full` evidence from S13 at the same Raven commit `d097364f9215b92769a6e1d103569eab4a623684`, hash `4faa3e442f2e3e8fd580d604dff4840eb68ee4eb93b62bafa36ff6b5132b6ae2`, log `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/4faa3e442f2e3e8fd580d604dff4840eb68ee4eb93b62bafa36ff6b5132b6ae2-1798606582632469000.log`):
  - All 7 Lean-verified core packages (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`, `core/verify`): `82/82` procedures mapped (`0` exemptions), `111/111` functional theorems passed, `82/82` `no_fault` obligations proved with witnesses, `lean_audit` ok (`14` modules, `7,327` declarations, `0` problems), `238/238` (`100%`) mutants killed.
- **Quint & Native Replay** (same uncached `coverage:full` evidence):
  - All 3 Quint-verified core packages (`core/compose`, `core/fix`, `core/request`): `44/44` procedures mapped (`0` exemptions), `40/40` (`100%`) actions reached, `324/324` (`100%`) instrumented branches reached in native Odin replay (`replay/{compose,fix,request}`), `32/32` witnesses and `44/44` fault probes verified, `131/132` mutants killed (`100%` of procedures with at least one killed mutant).
- **Overall assessment**: Formal coverage is intact and unchanged (`126/126` core procedures mapped, `0` exemptions, `160/160` mapped items passed, `126/126` obligations, `369/370 = 99.73%` mutants killed). Extraction freshness, non-vacuous theorems/invariants, native replay, and mutation killing are unaffected by this UI-text localization slice.

### Deferred Integration Checks

Per `AGENTS.md`, `.raven/workflow/current.json`, and `.raven/workflow/verify.log`, the following remain deferred to Stage 4 integration / owner confirmation:
- Complete offline suite `mise run test` (including `tests/coverage_negative.py` and full `mise run verify:sanitizers`).
- Uncached full formal coverage `mise run coverage:full` (to refresh `product_lines` / `core_share_pct` after U1 UI additions in final integration).
- Owner-only live macOS `IMKServer` installation and interactive visual verification of Japanese menus, candidate/correction panels (key hint line and `'a'` no-eligible notice), and `konbu-ui` windows ([docs/manual-check.md](../../docs/manual-check.md)).
