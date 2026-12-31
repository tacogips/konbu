# Model Adapters

Konbu supports multiple language-model families behind one small table (`model.Adapter` in `model/model.odin`) without coupling `engine`, `correct`, `worker`, or `imk` to any concrete engine. Currently Konbu ships one family (`gpt2` for `genmai-90M` and `genmai-310M`); a new family can be bound through the same interface without changing shared code (verified by `test_m4_registry_unknown_adapter_and_third_binding` in `cmd/konbu-model/model_tools_test.odin`).

## 1. Runtime Contract (`model.Adapter`)

Every adapter provides a `model.Adapter` struct:

```odin
Adapter :: struct {
    name:             string,
    rank_deadline_ms: u16,
    open:             proc(dir: string, allocator: runtime.Allocator) -> (Handle, Error),
    close:            proc(h: Handle),
    info:             proc(h: Handle) -> Info,
    score:            proc(h: Handle, r: Request, cancel: ^u32, out: []Score) -> Status,
    fits:             proc(h: Handle, r: Request) -> bool,
    generate:         proc(h: Handle, r: Generate_Request, cancel: ^u32, out: []Generated_Candidate, allocator: runtime.Allocator) -> (int, Status), // optional (nil if unsupported)
    score_lm:         proc(h: Handle, r: LM_Request, cancel: ^u32, out: []LM_Score) -> Status,                                                       // optional (nil if unsupported; up to 24 candidates)
    continue_lm:      proc(h: Handle, r: Continue_Request, cancel: ^u32, out: ^Continue_Result, allocator: runtime.Allocator) -> Status,              // optional (nil if unsupported)
}
```

Required invariants:

- **Single-threaded handle access**: `open`, `score`, `fits`, `generate`, and `close` are called only by the worker thread, one call at a time. Tokens, caches, Metal objects, and threads stay private behind `Handle`.
- **Borrowed inputs & clean errors**: All strings in `Request` / `Generate_Request` are borrowed for the call. `open` must reject missing, truncated, malformed, or wrong-adapter directories with a non-`.None` `model.Error` and `nil` handle. `out` is meaningful only when `score` returns `.Done`; every returned `log_prob` must be finite and `<= 0` (`model.quantize` succeeds).
- **Consistent budget & info**: `info(h).rank_deadline_ms` must equal the static `Adapter.rank_deadline_ms` and be non-zero. `info(h).backend` must report the actual active backend (`"metal"`, `"accelerate"`, or `"plain"`).
- **Shared context cleaning**: Use `model/context.odin` (`sanitize_left`, `sanitize_right`, `has_lexical_right_context`) rather than duplicating context trimming or PUA stripping.
- **`fits` purity**: `fits(h, r)` checks whether the reading, trimmed context, and every candidate fit in the model's exact token budget using its compiled tokenizer, with zero inference, cache mutation, or GPU work.
- **Cancellation & deadlines**: Poll `sync.atomic_load_explicit(cancel, .Acquire) != 0` and `r.deadline` between layers/steps and again after the final CPU layer or GPU wait before returning `.Done`. Return `.Cancelled` or `.Deadline` while leaving the handle usable for the next request.
- **No GPU work while idle**: Opening a handle must submit 0 GPU command buffers (`open_cbs == 0`), and no GPU work may run between typing requests. On Apple Silicon, product `open` may fall back from Metal to CPU; measurement modes (`konbu-model bench` / `parity-eval`) reject silent fallback by checking `info(h).backend`.
- **Optional `generate`, `score_lm`, `continue_lm` & `allow_self_lm_skip`**: Leave `generate`, `score_lm`, or `continue_lm` as `nil` if the family does not support them. `score_lm` scores up to `MAX_PREDICT_CANDIDATES` (`24`) candidates under causal `P_LM(cand | left)` and `P_LM(right | left, cand)` without conditioning on a truncated KKC reading. `continue_lm` decodes greedy causal continuations from `left` (filtering control/PUA tags) for certain endings and sentence-continuation measurement. Honor `r.allow_self_lm_skip` only as an opt-in optimization when `true`; when `false` (the default), `score` must keep a single comparable log-probability scale across calls.
- **Conformance**: Every backend must pass `model.run_conformance` (`model/conformance.odin`) for repeatability, cache-vs-fresh agreement, order independence, cancellation, deadlines, bad files, empty context, 16 candidates, and `fits` agreement.

## 2. Weight Layout & Package Boundaries

- **Packages**: Place the CPU engine (Accelerate + plain reference) in `model/<family>` and the Metal path in `model/<family>/metal`. Add both to `scripts/packages.json` and `mise.toml` (`verify:safety`):
  - `model/<family>` may import `model` and `model/bpe` (plus Accelerate only in `*_darwin.odin`), never another adapter or `imk`/gekko.
  - `model/<family>/metal` may import `model/<family>`, `model`, and Metal (`*_darwin.odin`).
  - `engine`, `correct`, `worker`, and `imk` must never import any concrete `model/<family>` package.
- **Weight file (`konbu.weights`)**: Start with the 48-byte common header checked by `model/fetch.detect_weights_adapter`:
  - Bytes `0..8`: magic `KNBWGHT1`
  - Bytes `8..16`: adapter-private version/flags
  - Bytes `16..48`: NUL-padded ASCII adapter name matching `Adapter.name`
  - Align tensor arenas to 16 KB pages so Metal can wrap `mmap`ped weights zero-copy (`newBufferWithBytesNoCopy`). Embed the compiled `model/bpe` table inside `konbu.weights` and validate every token index on `open`.

## 3. Registration Points

To enable a new family end-to-end without editing shared command or fetch logic:

1. **Manifest & notices**: Add the pinned model entry (URL, revision, file sizes, SHA-256, licence) to `models/models.json`, add logit tolerances to `tests/model/tolerances.json`, and add licence/attribution text to `licenses/MODELS.md`.
2. **Fetch & conversion**: Register `{adapter, convert, inspect}` in `DEFAULT_CONVERTERS` in `model/fetch/converters.odin`.
3. **CLI tools (`konbu-model`)**: Add one `cmd/konbu-model/adapter_<family>.odin` returning an `Adapter_Binding` (`open_backend`, `open_parity`, `open_tokenizer`, `encode_request_shape`, GPU metric accessors, optional `extra_conformance`) and append it to `default_adapters()` in `cmd/konbu-model/registry.odin`.
4. **Parity reference**: Add an offline full-precision reference script under `scripts/` (run inside `.raven/tools/parity-venv`) and register it in `REFERENCE_HANDLERS` in `scripts/parity.py`.
5. **Product wiring**: Add the model ID to `settings/settings.odin`, wire the adapter factory in `app/konbu`, `app/konbu-ui`, `cmd/konbu-cli`, and `cmd/konbu-eval`, and keep the CPU path linked as fallback.

## 4. Verification

```sh
mise run verify:packages
mise run verify:safety
mise run model:fetch <name>
mise run model:conformance <name>
mise run model:parity <name>
mise run model:bench <name>                 # shipped backends (metal, metal+keep_awake, accelerate)
mise run model:bench <name> --include-plain # adds plain CPU reference backend
```
