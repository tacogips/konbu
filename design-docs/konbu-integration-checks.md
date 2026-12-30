# Konbu integration checks, 2026-12-30

The local build at a040c1c passed mise run test. See
`workflow/evidence/ce359813f4310d688f48112443b64d8fc2864b9ad8f4cc7a0e289f990247573b-1798611308234903000.log`
under the Raven output directory. The package discovery change in mise.toml
only affects Odin safety checks. Logs span multiple mise.toml revisions and
retain their original hashes. All Quint source and import hashes below were
checked against the integration checkout. Recompute fingerprints before reuse.

Veil produced **no verdict** for all ten checks. Fix encountered type errors.
Request and Compose reached Lean's recursion limit. Each bounded Apalache
run used the original model and depth. NoError applies only to that bound.
Each log is under workflow/evidence alongside its input manifest and Raven
revision. The stale safe_scores run is excluded.

| Module | Initializer | Invariant | Depth | Apalache | Log |
|---|---|---|---:|---|---|
| compose_spec | init | safe_contract | 4 | NoError | `10caa588a27e9c644fc9270934a0cf3c69da3de6da17fe71a61e3809e9d54d7d-1798611430042747000.log` |
| compose_spec | init | safe_scores | 4 | NoError | `517fc32555a00a34b8a79c5db5c45212c89f386a2030d2f3a8d6ad106c7a590f-1798611524726562000.log` |
| compose_spec | init | safe_state | 4 | NoError | `68fd7628000d802d36490718fc104c4059862b4fefebf6168295d41773138bfe-1798611114971923000.log` |
| compose_spec | init | safe_text | 4 | NoError | `5df63c2d50c987621e2482b7e1186f5f38b0e5e55cd8a8193d2cce90c56b4f0c-1798610967325035000.log` |
| fix_apply_spec | init_high | safe | 4 | NoError | `4b29f401b99ca8f78d5a5591aa34ace0d44f7e0f9cf50a0d5527f0062f3bf236-1798610793307968000.log` |
| fix_apply_spec | init_low | safe | 4 | NoError | `fb5ad47b2f5b324e818f1f45ec4b5a4c1e2485557397743d1542f05f8eb6793f-1798610762200375000.log` |
| fix_apply_spec | init_single | safe | 4 | NoError | `48fabff5a2e17f0ec06f88bb2f1cbda0d6b87b30bc649414a274417d9036fe58-1798610838070944000.log` |
| fix_check_spec | init | safe | 4 | NoError | `edf2e808bdc524a9f528d0ab88f32a847d6df506b1b1f306de7ab5fbb5d8b71f-1798610438192734000.log` |
| fix_reject_spec | init | safe | 4 | NoError | `efa4cbe0947a0d3fa2b74603bc346fca89ab28967f3308a685387e412c8ef5b2-1798610719937763000.log` |
| request_spec | init | safe | 7 | NoError | `236c04c007e2789de885da43e302e6511403236ed0a7273ee8df6094089e0120-1798610876029008000.log` |

The Rust simulator reached all 23 requested witnesses in the updated
request and compose models. Their native replay runs passed 250 and 300
traces respectively. See current-witness.log and replay-now.log.

The signed application passed bundle checks including five fixed sequences
through KonbuInputController with a fake client. See bundle-final.log.
The installed macOS input source records returned distinct names and
image URLs. See install.log.

## Running the ten bounded checks for the final tree

`scripts/coverage.py` always runs the native Veil check first and never starts
Java itself. When Veil ends with **no verdict**, it checks for a passing
bounded Apalache record (`<native_key>.bounded.json`) beside the native
evidence (`<native_key>.json`) under `$RAVEN_OUTPUT_DIR/workflow/evidence/quint/`.
If a record is missing, stale, damaged, or shorter than the depth in
`coverage/map.json`, coverage fails and prints the exact
`scripts/bounded_fallback.py` command to run.

To produce or refresh the ten bounded records on the final tree:

1. Bootstrap Raven and generate fresh native Veil evidence for the current
   models (for example by running `mise run coverage` or `mise run coverage:full`;
   each unresolved Veil check records `no verdict` under
   `$RAVEN_OUTPUT_DIR/workflow/evidence/quint/<native_key>.json` and is not
   retried at identical inputs and limits).
2. Run each of the ten checks with `scripts/bounded_fallback.py` inside the same
   `mise` environment as `mise run coverage:full` (for example via
   `mise exec -- python3 -B scripts/bounded_fallback.py ...`), because
   `quint_search.identity` hashes all `RAVEN_TOOL_*` environment variables
   including `RAVEN_TOOL_LEAN` from `mise.toml`. Run at most two heavy checks
   at once, per `AGENTS.md`, and use `--limit 600` with a written reason for
   `compose_spec` invariants that exceeded 180 s in
   [raven-baseline.md](raven-baseline.md) (117–323 s):

```sh
mise exec -- python3 -B scripts/bounded_fallback.py request request_spec safe \
  --reason "Veil no verdict (maximum recursion depth)"
mise exec -- python3 -B scripts/bounded_fallback.py compose compose_spec safe_text \
  --limit 600 --reason "Veil no verdict (maximum recursion depth; baseline 268s)"
mise exec -- python3 -B scripts/bounded_fallback.py compose compose_spec safe_state \
  --limit 600 --reason "Veil no verdict (maximum recursion depth; baseline 323s)"
mise exec -- python3 -B scripts/bounded_fallback.py compose compose_spec safe_scores \
  --limit 600 --reason "Veil no verdict (maximum recursion depth; baseline 224s)"
mise exec -- python3 -B scripts/bounded_fallback.py compose compose_spec safe_contract \
  --limit 600 --reason "Veil no verdict (maximum recursion depth; baseline 118s)"
mise exec -- python3 -B scripts/bounded_fallback.py fix fix_check_spec safe \
  --reason "Veil no verdict (application type mismatch)"
mise exec -- python3 -B scripts/bounded_fallback.py fix fix_reject_spec safe \
  --reason "Veil no verdict (application type mismatch)"
mise exec -- python3 -B scripts/bounded_fallback.py fix fix_apply_spec safe --init init_low \
  --reason "Veil no verdict (application type mismatch)"
mise exec -- python3 -B scripts/bounded_fallback.py fix fix_apply_spec safe --init init_high \
  --reason "Veil no verdict (application type mismatch)"
mise exec -- python3 -B scripts/bounded_fallback.py fix fix_apply_spec safe --init init_single \
  --reason "Veil no verdict (application type mismatch)"
```

Each passing run writes `<native_key>.bounded.json` beside the native evidence
with the native key, package, module, invariant, initializer, depth, options,
result, UTC date, Apalache log path and SHA-256 hash. Any violation or failed
check exits non-zero and leaves no passing record.

3. Re-run `mise run coverage:full` for final integration. Coverage validates
   each native evidence record and bounded record (exact native key, module,
   invariant, initializer, depth, options, intact logs, and strict `NoError`
   parsing), reports `engine=apalache` and `scope=up to N steps`, lists all
   accepted bounded checks separately with `Veil: no verdict`, and records their
   original dates (never marking them as Veil passes or cold results). If any
   Quint spec or extracted model changes afterwards, its native key changes and
   the affected fallback command(s) must be re-run before integration.

## TextEdit follow-up on 2026-12-30

Computer Use reconnected. System Settings showed ABC, 日本語 – かな入力,
and Konbu（ローマ字） with the あ glyph. No sources were added or removed.
The input menu agent timed out. Input was switched by keyboard shortcut
and checked with TIS. The collapsed icon and menu commands remain unverified.

The following results were observed in a single new TextEdit document.
The document had keyboard focus within TextEdit, but macOS reported that
TextEdit was inactive even after Raise and makeKeyAndOrderFront.
With Konbu selected, the exact sequences below stayed in Latin letters
and Return inserted a newline.

- `kyouhaiitenkidesu`
- `kaigishitsuwoyoyakushitekudasai`
- `atarashiikikainotsukaikatawooboeru`

For `kikai`, Space twice appended two spaces. No candidate list was seen
in the document view. For `nihongo`, Escape left the letters intact.
The built-in Japanese kana source produced のんらな for `kyou` in the
same document. This comparison does not establish why Konbu received
no visible conversion. Foreground typing, candidate positioning and
latency still require verification. ABC was restored and the new document
was discarded without saving.

### Foreground retest on 2026-12-30

With TextEdit active, individual CGEvent key presses in an empty test
document produced the following marked text before Space. Return preserved
each result and ended the selection.

| Romaji | Marked and committed |
| --- | --- |
| kyouhaiitenkidesu | 今日はいい天気です |
| kaigishitsuwoyoyakushitekudasai | 会議室を予約してください |
| atarashiikikainotsukaikatawooboeru | 新しい機械の使い方を覚える |

The first Space after kikai showed 機会, 機械, 器械, 奇怪, キカイ, 喜界,
鬼界, 棋界 and きかい. The next Space selected 機械. On this build the
first Return left two selected characters and the second cleared the
selection. Escape after nihongo changed 日本語 to にほんご. A second
Escape cleared it.

Konbu（かな） produced 今日はいい天気です and 日本語 from JIS keys,
including shifted small ょ and dakuten. The は and handakuten keys produced
ぱ. The candidate panel previously began at y=142 over a marked line
spanning y=138..152. With the line-height anchor it began at y=156,
aligned to x=2249 in the tested TextEdit window. Other clients and screen
edges were not measured.

Build 5 was installed with a backup. After relaunching the input menu
agent, cursor UI service and TextEdit, Control-Space showed a plain あ
and two distinct kelp blades beside あ and か. Neither Konbu entry was
blank or a black circle. The menu read Konbu（ローマ字） and Konbu（かな）.
The active TextEdit document again produced 日本語 from kana and
今日はいい天気です from romaji. ABC was restored and the test documents
were closed without saving, one before relaunch and one afterwards.
