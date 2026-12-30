package zenz

import "core:math"

@(private = "file")
swiglu_in_place :: proc(gate: []f32, up: []f32, n: int) {
	for i in 0 ..< n {
		g := gate[i]
		silu := g / (1.0 + math.exp(-g))
		gate[i] = silu * up[i]
	}
}

// dense_ffn computes down(silu(gate(x)) * up(x)).
dense_ffn :: proc(
	backend: Backend,
	x_norm: []f32,       // [B, H]
	out: []f32,          // [B, H]
	lw: ^Layer_Weights,
	scratch_gate: []f32, // [B, I]
	scratch_up: []f32,   // [B, I]
	B: int,
	cfg: Model_Config,
) {
	H := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	linear(backend, scratch_gate[:B * I], x_norm[:B * H], lw.gate_proj, B, I, H)
	linear(backend, scratch_up[:B * I], x_norm[:B * H], lw.up_proj, B, I, H)
	swiglu_in_place(scratch_gate[:B * I], scratch_up[:B * I], B * I)
	linear(backend, out[:B * H], scratch_gate[:B * I], lw.down_proj, B, H, I)
}

// moe_ffn runs Top-1 MoE: router linear -> argmax -> grouped per-expert SwiGLU FFN.
// At inference time the straight-through scale 1 + (p - detach(p)) equals 1.0.
moe_ffn :: proc(
	backend: Backend,
	x_norm: []f32,          // [B, H]
	out: []f32,             // [B, H]
	lw: ^Layer_Weights,
	scratch_router: []f32,  // [B, num_experts]
	scratch_in: []f32,      // [B, H]
	scratch_out: []f32,     // [B, H]
	scratch_gate: []f32,    // [B, I]
	scratch_up: []f32,      // [B, I]
	scratch_routes: []u8,   // [B]
	scratch_indices: []int, // [B]
	B: int,
	cfg: Model_Config,
) {
	H := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	E := int(cfg.num_experts)

	linear(backend, scratch_router[:B * E], x_norm[:B * H], lw.moe_router, B, E, H)

	counts: [MAX_EXPERTS]int
	for b in 0 ..< B {
		sc := scratch_router[b * E : (b + 1) * E]
		best_e := 0
		best_v := sc[0]
		for e in 1 ..< E {
			if sc[e] > best_v {
				best_v = sc[e]
				best_e = e
			}
		}
		scratch_routes[b] = u8(best_e)
		counts[best_e] += 1
	}

	for e in 0 ..< E {
		cnt := counts[e]
		if cnt == 0 {
			continue
		}
		// Gather rows routed to expert e into contiguous scratch_in.
		k := 0
		for b in 0 ..< B {
			if int(scratch_routes[b]) == e {
				scratch_indices[k] = b
				copy(scratch_in[k * H : (k + 1) * H], x_norm[b * H : (b + 1) * H])
				k += 1
			}
		}
		exp := &lw.experts[e]
		linear(backend, scratch_gate[:cnt * I], scratch_in[:cnt * H], exp.gate_proj, cnt, I, H)
		linear(backend, scratch_up[:cnt * I], scratch_in[:cnt * H], exp.up_proj, cnt, I, H)
		swiglu_in_place(scratch_gate[:cnt * I], scratch_up[:cnt * I], cnt * I)
		linear(backend, scratch_out[:cnt * H], scratch_gate[:cnt * I], exp.down_proj, cnt, H, I)

		// Scatter results back to out.
		for j in 0 ..< cnt {
			b := scratch_indices[j]
			copy(out[b * H : (b + 1) * H], scratch_out[j * H : (j + 1) * H])
		}
	}
}
