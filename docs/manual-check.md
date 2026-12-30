# Konbu Manual Verification Checklist

The checks below require installing and registering `Konbu.app` in `~/Library/Input Methods` and interacting with live macOS applications under a real `IMKServer`. Automated checks never install or register the input method, so every item below remains **UNVERIFIED** until the owner runs it and records the outcome.

## System Integration & Signing

- [ ] **UNVERIFIED** — Ad-hoc signed `Konbu.app` launches cleanly under macOS `IMKServer` after login without Gatekeeper or Mach connection errors.
- [ ] **UNVERIFIED** — Runtime-registered `KonbuInputController` class is instantiated by `IMKServer` and receives `activateServer:`, `handleEvent:client:`, `commitComposition:`, `deactivateServer:`, `setValue:forTag:client:`, `menu`, and `inputControllerWillClose` callbacks from live clients.
- [ ] **UNVERIFIED** — System Settings → Keyboard → Input Sources and the macOS input menu show readable localized names for all three modes: **Konbu Japanese (Romaji)**, **Konbu Japanese (Kana)**, and **Konbu Alphanumeric** in English (or **Konbu（ローマ字）**, **Konbu（かな）**, and **Konbu（英数）** on a Japanese system), rather than raw bundle mode identifiers.
- [ ] **UNVERIFIED** — The input menu and switcher show あ for romaji, か for direct kana and A for Latin, including on a dark menu bar. Check the selected row and the collapsed menu icon.
- [ ] **UNVERIFIED** — Switching between **Konbu Japanese (Romaji)** (romaji), **Konbu Japanese (Kana)** (direct JIS kana), and **Konbu Alphanumeric** (Latin) modes in the input menu works cleanly and commits any active composition on mode switch (flushing any pending romaji byte before switching).
- [ ] **UNVERIFIED** — Input method menu displays mode (**Japanese – Romaji** / **Japanese – Kana** / **Roman**), model state (including naming `genmai-90M` when not yet downloaded), and commands (**Live Conversion**, **Commit Composition**, **Check Selection**, **Check Text...**, **Settings...**), and choosing an item reaches `KonbuInputController`.
- [ ] **UNVERIFIED** — Choosing **Settings...** or **Check Text...** launches bundled `Konbu.app/Contents/MacOS/konbu-ui` without blocking typing, brings the running window to front if chosen again, and leaves no zombie process when closed.
- [ ] **UNVERIFIED** — `konbu-ui` Settings (`genmai-90M`, `genmai-310M`, `none`, **Context range** `1..=200` and **Whole line** with line-break vs window-wrap note), Models (size, base model, licence, and source shown before download; real HTTPS download of `genmai-90M` / `genmai-310M` with progress and cancellation), and Check (paste Japanese text, run check, apply one by one / choose alternative / apply all eligible / copy result) windows render and respond cleanly on screen, and switching models or context range takes effect at the next input method activation without reinstalling or blocking keys.
- [ ] **UNVERIFIED** — **Context range in live apps**: in TextEdit with `context_range` set to `80` and `"line"`, confirm typing inside a long single-line paragraph stays responsive with no key lag, and that `"line"` disambiguates across `。` on the same line while `context: false` sends no surrounding text.
- [ ] **UNVERIFIED** — Floating candidate panel (`gekko:overlay` + `panel`) appears without stealing focus or activating in normal and full-screen Spaces, positions cleanly near screen edges and on secondary displays, updates on arrows / Page Up / Page Down / Shift+arrows / hover / scroll, and selects candidates on digits, Return, or mouse click.

## Applications

- [ ] **UNVERIFIED** — **TextEdit**: live conversion while typing Japanese sentences, Enter commit, Control+Backspace one-shot undo (restores marked text without duplicating or losing text), Escape (raw kana then clear), Backspace, Space / arrows / Shift+arrows resize, focus loss commits active composition.
- [ ] **UNVERIFIED** — **Safari**: address bar and web form text inputs; live conversion, commit, undo (including fallback when replacement range is unsupported/ignored), and tab/window focus change without losing text.
- [ ] **UNVERIFIED** — **Terminal**: live conversion, Enter commit, Control+C / Command shortcuts commit active composition first and pass through; no lost or duplicated characters.
- [ ] **UNVERIFIED** — **Password field (Secure Input)**: e.g. macOS login/sudo/Keychain/Safari password input with `IsSecureEventInputEnabled()` active — keys pass through directly as ASCII, no composition starts, no context is read.
- [ ] **UNVERIFIED** — **Full-screen window**: live conversion, commit, and mode switching behave normally in a full-screen macOS Space.
- [ ] **UNVERIFIED** — **Second display**: typing and focus transitions across primary and secondary displays (including negative coordinates above/left of primary) work cleanly.
- [ ] **UNVERIFIED** — **Microsoft Word / Excel / PowerPoint** (if installed): typing and live conversion work without crashing (`selectedRange` is never invoked under their bundle identifiers).

## Direct Kana Typing (JIS)

- [ ] **UNVERIFIED** — **Enable & switch**: add or select **Konbu (Japanese – Kana)** (`dev.tacogips.inputmethod.konbu.Kana`) from System Settings → Keyboard → Input Sources or from the Konbu menu. Confirm the checkmark moves between **Japanese – Romaji**, **Japanese – Kana**, and **Roman**.
- [ ] **UNVERIFIED** — **Basic JIS keys & Shift**: in TextEdit with Live Conversion on and off, type ordinary kana keys (e.g. `き` + `Shift+9` `ょ` + `う` → `今日`), Shift small kana (`ぁぃぅぇぉゃゅょっ`), Shift `0` (`を`), Shift brackets/punctuation (`「」`, `、`, `。`, `・`), and JIS-only keys (`¥` → `ー`, `_` → `ろ`).
- [ ] **UNVERIFIED** — **Voicing (`゛` / `゜`)**: type `か` + `゛` → `が`, `は` + `゜` → `ぱ`, `う` + `゛` → `ゔ`; confirm live conversion updates cleanly (e.g. `き` + `か` → `気化`, then `゛` → `飢餓`). Confirm pressing `゛` at the start or after `あ` / `ん` / `が` leaves standalone `゛` visible.
- [ ] **UNVERIFIED** — **Candidate selection & modifiers**: open the candidate list with Space in Kana mode and press number-row `1`..`9` to confirm candidates are selected (rather than typing `ぬ`..`よ`); press `Shift+3` (`ぁ`) to confirm it commits and starts a new composition. Verify `Caps Lock` does not disrupt kana typing, `Command+C` / `Control+A` commit and pass through, and `Option` produces non-JIS characters or dead keys cleanly.
- [ ] **UNVERIFIED** — **Non-JIS (ANSI/US) keyboard** (if available): confirm `Grave` (`` ` ``) types `ろ` and `Shift+-` (`_`) types `ー`.
- [ ] **UNVERIFIED** — **Undo & Range Check with voiced kana**: commit a voiced word (e.g. `がっこう` → `学校`) with Enter, press `Control+Backspace` and confirm undo restores the precomposed reading (`がっこう`, not `か゛っこう`); select committed voiced text and press `Control+Shift+R`, confirming `a` (apply all) and `z` (revert) work while the findings panel is open.
- [ ] **UNVERIFIED** — **Mid-composition mode switch**: type `kan` (with pending `n`) in Romaji mode, switch to Kana mode and confirm `かん` is committed before kana typing begins; type a kana composition and switch to Romaji or Roman and confirm the kana composition commits cleanly.
