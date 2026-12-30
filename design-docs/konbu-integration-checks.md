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
