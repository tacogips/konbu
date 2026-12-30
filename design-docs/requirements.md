# konbu requirements

konbu is a Japanese input method for macOS, written in Odin. These are the owner's requirements. Later documents may refine them, never drop them.

## Product

- R1. A working macOS input method (InputMethodKit bundle) implemented in Odin, taking [mozkey](https://github.com/koyasi777/mozkey) and [mozc](https://github.com/google/mozc) as its base: their conversion approach, dictionary data and behaviour.
  - Decided by the owner on 2026-12-29: romaji typing and direct kana typing (JIS) are both supported, and both are to be covered by formal proof as far as the logic is pure. Slice K1 does this.
  - Owner's decision: the conversion engine is written in Odin. Do not link or call Mozc's C++ through FFI unless measurements show a clearly large benefit that Odin cannot reach. In that case stop at the design and put the evidence to the owner. Do not adopt FFI on your own.
  - Port only the parts konbu needs, and improve on them where context gives a better result. A full port of Mozc is not a goal. For each Mozc feature considered, the design says ported, improved or left out, with a reason.
  - Mozc's dictionary and connection data are used as data. A separately built Mozc may serve as a comparison baseline in the evaluation, never as part of the product.
- R2. Predict the best characters from the text before and after the cursor, using a recent lightweight language model or similar.
- R3. The first quality goal is to remove as many conversions that do not fit the context as possible.
- R4. Live conversion mode: the user only keeps typing hiragana and the text converts by itself, with no conversion key. This mode is the DEFAULT. Classic conversion with a key stays available.
- R5. Select a range of existing text: find the several places in it that look misconverted, then offer (a) suggestions, (b) automatic correction and (c) a choice from candidates for each place.
- R6. Fast and light. Typing never waits for the model.
- R7. Models are downloadable and replaceable. Only the interface is unified, in Odin. Each supported model has an adapter behind it. Use a good light model from Hugging Face by default.
  - Owner's decision: konbu has its own inference engine in Odin, built only for the algorithm of the chosen model and optimised for Metal on the Mac. It is not a general runtime. Do not contain, link or start llama.cpp, ggml or another general inference runtime: they are too heavy for this product.
  - Small C or Rust libraries may be imported or called through FFI where they save real work, for example for tokenizing, compression or kernels. For each one record the reason, licence, size and build cost. This does not reopen the Mozc decision in R1.
  - Implement only what the chosen model needs: its weights, tokenizer, layers and quantization. Fix shapes, layouts and kernels to that model. A different model family gets its own specialised engine behind the same small Odin adapter interface, with nothing generalised in advance.
  - Metal is the main target: compute shaders shaped for this model, few command buffers, no copies on unified memory, reuse of state while the user types. Measure the whole request, including dispatch and first use after idle, on short inputs of a few tokens. Keep a CPU path in Odin as the reference for correctness and as the fallback, and use it for a step where measurements show it is faster than Metal.
  - Keep the engine ready: one resident inference worker with the pipelines compiled, buffers allocated and weights resident before the first key. While the user is typing, keep the GPU awake if measurements show it helps, starting at the first key of a burst and ending shortly after the last one. Measure cold, warm and kept-awake latency, and the energy cost. Do no GPU work while the user is not typing.
  - Owner's decision, 2026-12-27: zenz-v3.5-xsmall is the default model. Build both its CPU (Accelerate) and Metal paths and ship as default the one that whole-request measurements show is faster. nagamochi-v1-stage2 is the selectable high-accuracy model with a Metal-first engine. This settles the open decision in the risks of basic-design.md and takes precedence over "Metal is the main target" for the default model.
  - Owner's decision, 2026-12-29, replaces the one above: genmai-90M (GPT-2, Metal, CC BY-SA 4.0) is the default model and genmai-310M the selectable high-accuracy model. Baseline figures and the targets for latency and memory are in design-docs/model-baseline.md. The engine comes from the accuracy work and enters the product with the slices planned there; until then other slices keep using the adapter interface and name no model as fixed.
  - Owner's decision, 2026-12-29: zenz-v3.5-xsmall and nagamochi-v1-stage2 are removed from the product once genmai-90M is the default (slice G5). The adapter interface stays, so that other models remain possible.
  - llama.cpp may be built under .raven as a reference to check that the Odin inference gives the same logits and tokens, and as a speed comparison. It is never a dependency of the product or of `mise run test`.
  - Prefer a model whose architecture is simple enough to implement correctly and whose licence is clear. Weigh accuracy, size, latency and implementation effort together.
- R8. All UI uses tacogips/gekko, the submodule at vendor/gekko. Change gekko itself where it lacks something general.

## Assurance

- R9. Lean proofs and Quint models cover the core logic. Coverage is measured by a command, not asserted in prose, and every implementation review checks it.
- R10. Conversion quality, latency and memory are measured by repeatable commands on a checked-in evaluation set that includes homophones decided only by context.
