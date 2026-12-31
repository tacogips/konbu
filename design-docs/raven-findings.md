# Raven / Quint 0.35.0 Veil Findings

Observed against pinned `vendor/raven` `9fb5bc05a5e8e5299daec843e15e59b1f72c0258` and Quint `0.35.0` (Veil backend, Lean 4.36.0) while getting exhaustive Veil verdicts for all ten Konbu invariants. Neither Raven nor Quint was patched; the specs were restructured around both defects so every invariant holds over all reachable states.

## Finding 1: Multi-module sum-type constructor collision in Veil translation

When a single `.qnt` file defines two modules that each declare a sum type with overlapping constructor names (for example, `type Action = | Init(int) | End` in `m_a` and `type Action = | Init(int) | Mid | End` in `m_b`), Quint's Veil backend collides the constructors in its generated Lean code. Depending on the module checked, Lean fails with:
- `Application type mismatch` (in actions assigning or matching the sum type),
- `Missing cases` (exhaustiveness check against the wrong module's constructors), or
- `Unbound uncapitalized variable: «raven_m0::safe»` (downstream cascade after elaboration failure).

This caused the original Veil `no verdict` failures on `fix_check_spec`, `fix_reject_spec`, and `fix_apply_spec` in `specs/fix_spec.qnt` (where `fix_spec`, `fix_check_spec`, `fix_reject_spec`, and `fix_apply_spec` all declared `type Action` with overlapping `Init`, `End`, etc.).

### Minimal reproduction (14 lines)

Save as `multi_mod_sum.qnt` and run `bin/raven quint verify multi_mod_sum.qnt --main m_a --invariant safe`:

```quint
module m_a {
  type Action = | Init(int) | End
  var last: Action
  action init = all { last' = Init(0) }
  action step = all { last' = End }
  val safe = match last { | Init(_) => true | End => true }
}
module m_b {
  type Action = | Init(int) | Mid | End
  var last: Action
  action init = all { last' = Init(0) }
  action step = all { last' = Mid }
  val safe = match last { | Init(_) => true | Mid => true | End => true }
}
```

### Spec workaround

Give each module in a multi-module `.qnt` file disjoint sum-type and constructor names (e.g. `ReqAction`, `CompAction`, `RejAction`, `AppAction`), or replace sum-type step-contract tracking with flat boolean/integer latches.

## Finding 2: Lean `maxRecDepth` exceeded above ~29–31 top-level `var` declarations

Veil's Lean translation elaborates state tuples and `all { v0' = ..., ..., vN' = ... }` linearly in the number of top-level `var` declarations. On Lean 4.36.0's default `maxRecDepth`, a module with 28 `var`s builds and passes, whereas a trivial 32-`var` module fails with `maximum recursion depth has been reached` before state exploration starts. Grouping the exact same 25+ fields into a single record `var r: R` builds and passes quickly.

This caused the original Veil `no verdict` failures on `request_spec` (33 top-level `var`s), `compose_spec` (41 top-level `var`s), and `fix_apply_spec` (25 `var`s plus 18 `val`s).

### Minimal reproduction (failing: 32 top-level `var`s)

Save as `vars_32.qnt` and run `bin/raven quint verify vars_32.qnt --main vars_32 --invariant safe` (fails with `maximum recursion depth has been reached` in ~3.5 s; reducing to 28 `var`s passes in ~14.2 s):

```quint
module vars_32 {
  var v0: int
  var v1: int
  var v2: int
  var v3: int
  var v4: int
  var v5: int
  var v6: int
  var v7: int
  var v8: int
  var v9: int
  var v10: int
  var v11: int
  var v12: int
  var v13: int
  var v14: int
  var v15: int
  var v16: int
  var v17: int
  var v18: int
  var v19: int
  var v20: int
  var v21: int
  var v22: int
  var v23: int
  var v24: int
  var v25: int
  var v26: int
  var v27: int
  var v28: int
  var v29: int
  var v30: int
  var v31: int
  action init = all { v0' = 0, v1' = 0, v2' = 0, v3' = 0, v4' = 0, v5' = 0, v6' = 0, v7' = 0, v8' = 0, v9' = 0, v10' = 0, v11' = 0, v12' = 0, v13' = 0, v14' = 0, v15' = 0, v16' = 0, v17' = 0, v18' = 0, v19' = 0, v20' = 0, v21' = 0, v22' = 0, v23' = 0, v24' = 0, v25' = 0, v26' = 0, v27' = 0, v28' = 0, v29' = 0, v30' = 0, v31' = 0 }
  action step = all { v0' = v0, v1' = v1, v2' = v2, v3' = v3, v4' = v4, v5' = v5, v6' = v6, v7' = v7, v8' = v8, v9' = v9, v10' = v10, v11' = v11, v12' = v12, v13' = v13, v14' = v14, v15' = v15, v16' = v16, v17' = v17, v18' = v18, v19' = v19, v20' = v20, v21' = v21, v22' = v22, v23' = v23, v24' = v24, v25' = v25, v26' = v26, v27' = v27, v28' = v28, v29' = v29, v30' = v30, v31' = v31 }
  val safe = v0 == 0
}
```

### Control (passing: 25 fields grouped into one record, ~6.4 s)

```quint
module rec_25 {
  type R = { f0: int, f1: int, f2: int, f3: int, f4: int, f5: int, f6: int, f7: int, f8: int, f9: int, f10: int, f11: int, f12: int, f13: int, f14: int, f15: int, f16: int, f17: int, f18: int, f19: int, f20: int, f21: int, f22: int, f23: int, f24: int }
  var r: R
  action init = all { r' = { f0: 0, f1: 0, f2: 0, f3: 0, f4: 0, f5: 0, f6: 0, f7: 0, f8: 0, f9: 0, f10: 0, f11: 0, f12: 0, f13: 0, f14: 0, f15: 0, f16: 0, f17: 0, f18: 0, f19: 0, f20: 0, f21: 0, f22: 0, f23: 0, f24: 0 } }
  action step = all { r' = { ...r, f0: r.f0 } }
  val safe = r.f0 == 0
}
```

### Spec workaround

Group ghost/observer fields into a small number of record `var`s (e.g. `var st` and `var g`) and keep witness-only bookkeeping in the simulation/replay module (`request_spec`, `compose_spec`, `fix_spec`) while checking the invariants in dedicated Veil check modules (`request_check_spec`, `compose_check_spec`, `fix_check_spec`, `fix_reject_spec`, `fix_apply_spec`) over the exact same generated `m::*` transitions.

## Finding 3: `raven verify` prints identical `check` detail for multi-module checks in one `.qnt` file

When `raven.json` defines multiple `check` entries for the same `.qnt` file with the same invariant name (such as `fix_check_spec`, `fix_reject_spec`, and three initializers of `fix_apply_spec` all checking `safe` in `specs/fix_spec.qnt`), `raven verify` caches and runs all five distinctly in its reuse store, but prints the same label `check specs/fix_spec.qnt (safe: veil)` for all five lines without including `main` or `init` in the detail string. This is cosmetic (all five run and reuse independently), but makes per-check timing attribution from stdout ambiguous when multiple modules in one file share an invariant name.
