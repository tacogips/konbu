# Progress: U1-japanese-texts

## Summary

Localized all user-facing texts in the candidate panel, range correction panel (including notices, progress, failure reasons, and key hints), input method menu, and `konbu-ui` (Settings, Models, and Check windows) into short, natural Japanese while keeping terminal, log, and test outputs in English and preserving product names (`Konbu`), model IDs, licence names, units (`B`, `KB`, `MB`, `GB`, `nats`, `%`), and file paths.

## What Was Built

1. **Centralized per-package UI texts (no translation framework, package rules preserved)**:
   - `correct/texts.odin`: added `correct.ui_status_message` producing concise Japanese UI status summaries (e.g. `1件の候補（2/2区間を確認）`, `モデルがないため確認できません`, `修正候補なし（N文字を除外）`, `中断: …`, `未完了: …`), while keeping `correct.status_message` in `correct/scored.odin` English for `cmd/konbu-cli` terminal output.
   - `imk/texts.odin`: centralized all `imk` user-facing Japanese texts — menu rows (`日本語 – ローマ字`, `日本語 – かな`, `英数`, `ライブ変換`, `変換を確定`, `選択範囲をチェック`, `文章をチェック…`, `設定…`, `辞書を読み込めません（かな入力のみ）`, settings warnings, and `format_model_status_label` such as `モデル: genmai-90M 未導入（辞書のみ）`), candidate annotations (`ひらがな`, `カタカナ`, `半角カナ`, `全角英数`, `半角英数`, `漢数字`, `記号`, `単漢字`), correction panel confidence labels (`確度 高` / `確度 中` / `確度 低`), status/progress/failure formatters, key hints, and `'a'` no-eligible notices.
   - `app/konbu-ui/texts.odin`: centralized all `konbu-ui` Japanese texts across **設定**, **モデル**, and **チェック** pages, including download stages, cleanup plan reasons/skips/errors, download errors, and dictionary errors.
2. **Correction panel key hint line & `'a'` no-eligible notice**:
   - `panel/layout.odin` and `panel/panel_darwin.odin`: added an optional footer key-hint row (`HINT_HEIGHT :: 20.0`, `HINT_FONT_PT :: 10.5`) to `panel.Layout`, `measure_size`, `compute_layout`, and `set_rows` (`hint: string = ""`), widened `PAGE_MARK_WIDTH` to `64.0` to fit 3-digit page counts (`999/999`), and cached `gekko:text` fonts on `panel.State`.
   - `imk/fix_host.odin`: passes `Return:適用  a:自動適用  z:元に戻す  Esc:閉じる` when findings are shown (`Esc: 中止` while checking, `Esc: 閉じる` for notices). When the user presses `'a'` and no finding is eligible for automatic application, the panel explicitly updates its status and presents `確度の高い候補がないため自動適用しません` (or `未適用の自動適用候補はありません` if all eligible findings were already applied).
   - `imk/controller_darwin.odin`, `imk/session_host.odin`, `app/konbu/selftest.odin`: wired to `imk/texts.odin` and widened UTF-8 menu title buffers to `[256]u8`.
3. **CoreText-exact width measurement, wrapping, ellipsis truncation, and glyph verification**:
   - `panel/panel_darwin.odin`: added `truncate_label_text` backed by `gekko:text` (`font_measure` + `fit`) so overflowing single-line labels in rows, annotations, status, and hints truncate cleanly with `…` on grapheme-safe boundaries without ever exceeding clip rects or overlapping adjacent columns.
   - `app/konbu-ui/pages.odin` and `app/konbu-ui/scene.odin`: added cached `gekko:text` fonts on `App`, CoreText-exact `gtext.fit` line wrapping in `push_wrapped_content_text`, CoreText-exact `"…"` truncation in `truncate_ui_single_line` / `push_label_clipped`, and tuned narrow (`320 px`) layout spacing (tab bar, 3-digit `200文字/側` context range stepper buttons, `再ダウンロード` button width).
4. **Tests & documentation**:
   - `correct/correct_test.odin`: added `test_u1_ui_status_message_japanese` (including 3-digit counts and incomplete/cut/no-model summaries).
   - `panel/panel_test.odin`: added `test_u1_panel_widths_truncation_3digit_counts_and_glyphs` checking every panel width `220..=440`, 3-digit counts (`999/999`, `111/111`, 128/456), zero overlap, CoreText advance `<= clip`, ellipsis truncation, 1x/2x rendering, and zero `.notdef` glyphs across all panel Japanese texts.
   - `imk/controller_darwin_test.odin`, `imk/model_host_darwin_test.odin`, `imk/fix_host_darwin_test.odin`: updated every existing UI-text assertion to the new Japanese strings (preserving every case) and added `test_u1_fix_panel_key_hints_and_no_eligible_notice`.
   - `app/konbu-ui/ui_test.odin`, `app/konbu-ui/check_test.odin`: updated existing UI-text assertions and added `test_u1_konbu_ui_320px_truncation_overlap_3digit_and_glyphs` covering Settings, Models (including 105-item 3-digit cleanup preview & download progress), and Check at `320 px` and `720 px`, verifying untruncated controls, ellipsis truncation on overlong candidate pills, zero overlap, and zero `.notdef` glyphs via CoreText.
   - Updated `docs/install.md`, `docs/settings.md`, `docs/manual-check.md`, `docs/requirements-status.md`, and `design-docs/design.md` to quote the new Japanese texts and document the key hint line, `'a'` no-eligible notice, and per-package `texts.odin` organization.

## Verification Commands and Results

Raven revision: `d097364f9215b92769a6e1d103569eab4a623684`. Load average at completion: `3.34 / 9.72 / 9.13`.

| Command | Result | Evidence / Notes |
|---|---|---|
| `mise run verify:packages` | PASS | `Darwin imports checked in 125 production files`, all package boundary rules green (`3.90 s`) |
| `mise run verify:safety` | PASS | `odin safety: 176 files, 0 findings`, 6 Python safety tests, `odin check` on all packages, 7 Odin safety example tests (`2.34 s`) |
| `python3 -B tests/test_packages.py` | PASS | 6/6 package boundary and test-group coverage tests (`0.61 s`) |
| `odin test correct` (`-o:none`, fatal bad memory) | PASS | 15/15 tests (`515.5 ms`) |
| `odin test cmd/konbu-cli` (`-o:none`, fatal bad memory) | PASS | 3/3 tests (`360 µs`) — CLI English output preserved |
| `odin test cmd/konbu-eval` (`-o:none`, fatal bad memory) | PASS | 12/12 tests (`82.4 ms`) |
| `odin test panel` normal & ASan (`-define:ODIN_TEST_INLINE=true`) | PASS | Normal: 8/8 (`257.4 ms`); ASan (`KONBU_ASAN_SHIM=true`): 8/8 (`478.3 ms`) |
| `python3 -B tests/test_imk_client.py` via `scripts/verification.py` | PASS | 69/69 tests (debug, ASan, release, static guards); hash `a45c080ae78e05b204728e4155cda119a46d37b8e9321d8bf441dda0e7717d24`, log `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/a45c080ae78e05b204728e4155cda119a46d37b8e9321d8bf441dda0e7717d24-1798629397950516000.log` |
| `mise run verify:ui` via `scripts/verification.py` | PASS | `settings` 7/7, `model/fetch` 17/17, `app/konbu-ui` 22/22, `test_ui.py` (`konbu-ui smoke ok draws=3 gpu_completed=3 models=2`), `test_model_fetch_lifecycle.py` PASS (`4.75 s`); hash `dcb4e6e94622c2074ec4c28f0f611a50f7fdc246fa53d3026833ffe36247eed3`, log `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/dcb4e6e94622c2074ec4c28f0f611a50f7fdc246fa53d3026833ffe36247eed3-1798629626353164000.log` |
| `mise run bundle && mise run bundle:check` via `scripts/verification.py` | PASS | `bundle` (`19.84 s`) + `bundle:check` (`3.71 s`): `Info.plist`, `en.lproj`/`ja.lproj` `InfoPlist.strings`, notices, ad-hoc codesign, system-only linkage, `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=28/28 panel=3/3 path_ok_failures=0 real_model=OK pause_changes=3/10`, `--server-check PASS`, `konbu-ui --smoke` (`draws=3 gpu_completed=3 models=2`); hash `14ccc14c9bdb8e8568768a6118ec3e4f84ee39c32da546bfa5ef866ba81be4c6`, log `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/14ccc14c9bdb8e8568768a6118ec3e4f84ee39c32da546bfa5ef866ba81be4c6-1798630041312283000.log` |

## Formal Coverage Status

- No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified.
- Zero core procedures, theorems, invariants, witnesses, fault probes, thresholds, or gates were added, removed, or weakened; prior formal coverage evidence remains intact and reusable.

## Deferred to Stage 4 Integration / Unverified

- Live macOS `IMKServer` installation and manual visual/interactive checks in `docs/manual-check.md` (owner-only; automated checks never install into `~/Library/Input Methods/`).
- Full offline suite `mise run test` (including `tests/coverage_negative.py` and full `verify:sanitizers`).
- Uncached formal coverage `mise run coverage:full`.
