package zenz

import "core:math"

ENGRAM_MARKER_0 :: u32(203)
ENGRAM_MARKER_1 :: u32(120)
ENGRAM_MARKER_2 :: u32(172)

@(private = "file")
is_engram_marker :: proc(history: [7]u32, lag: int) -> bool {
	return history[lag] == ENGRAM_MARKER_0 &&
		history[lag + 1] == ENGRAM_MARKER_1 &&
		history[lag + 2] == ENGRAM_MARKER_2
}

// compute_engram_slots implements ZenzEngram.slots from modeling_zenz_hc.py.
// history[0] is the current token, history[1] is lag 1, ..., history[6] is lag 6
// (padded with vocab_size when before sequence start).
compute_engram_slots :: proc(history: [7]u32, bucket_masks: [3]u32) -> [3]u32 {
	salts := [3]u32{0x85EBCA77, 0xC2B2AE3D, 0x27D4EB2F}
	recent := is_engram_marker(history, 0)
	first_tok := history[3] if recent else history[0]
	code := (first_tok + 1) * u32(0x9E3779B1)

	slots: [3]u32
	for lag in 1 ..= 3 {
		recent = recent || is_engram_marker(history, lag)
		tok := history[lag + (3 if recent else 0)]
		code ~= (tok + 1) * salts[lag - 1]
		mixed := (code ~ (code >> 16)) * u32(0x7FEB352D)
		slots[lag - 1] = (mixed ~ (mixed >> 15)) & bucket_masks[lag - 1]
	}
	return slots
}

// apply_engram gathers from the f16 n-gram tables, projects value/query/key,
// computes the RMS-normalised sigmoid gate, and adds value * gate into hidden.
apply_engram :: proc(
	backend: Backend,
	hidden: []f32, // [B, hidden_dim], updated in place
	ew: ^Engram_Weights,
	slots: [][3]u32, // [B]
	scratch_mem: []f32, // [B, mem_width]
	scratch_val: []f32, // [B, hidden_dim]
	scratch_q: []f32, // [B, gate_width]
	scratch_k: []f32, // [B, gate_width]
	B, hidden_dim: int,
	eps: f32,
) {
	if !ew.enabled || B == 0 {
		return
	}
	d0 := int(ew.dims[0])
	d1 := int(ew.dims[1])
	d2 := int(ew.dims[2])
	mem_width := d0 + d1 + d2
	gw := ew.gate_width

	// 1. Gather rows from f16 tables and widen on the fly into scratch_mem [B, mem_width].
	for b in 0 ..< B {
		row := scratch_mem[b * mem_width : (b + 1) * mem_width]
		s0 := int(slots[b][0]) * d0
		for i in 0 ..< d0 {
			row[i] = f32(ew.table2[s0 + i])
		}
		s1 := int(slots[b][1]) * d1
		for i in 0 ..< d1 {
			row[d0 + i] = f32(ew.table3[s1 + i])
		}
		s2 := int(slots[b][2]) * d2
		for i in 0 ..< d2 {
			row[d0 + d1 + i] = f32(ew.table4[s2 + i])
		}
	}

	// 2. Value, query, and key projections.
	linear(backend, scratch_val[:B * hidden_dim], scratch_mem[:B * mem_width], ew.value, B, hidden_dim, mem_width)
	linear(backend, scratch_q[:B * gw], hidden[:B * hidden_dim], ew.query, B, gw, hidden_dim)
	linear(backend, scratch_k[:B * gw], scratch_mem[:B * mem_width], ew.key, B, gw, mem_width)

	// 3. RMSNorm query and key (no learnable weights, eps=1e-6).
	rms_norm_no_weight(scratch_q[:B * gw], scratch_q[:B * gw], B, gw, eps)
	rms_norm_no_weight(scratch_k[:B * gw], scratch_k[:B * gw], B, gw, eps)

	// 4. Score = dot(q, k) / sqrt(gate_width); gain = 2 * sigmoid(score); hidden += val * gain.
	inv_sqrt_gw := 1.0 / math.sqrt(f32(gw))
	for b in 0 ..< B {
		qr := scratch_q[b * gw : (b + 1) * gw]
		kr := scratch_k[b * gw : (b + 1) * gw]
		dot: f32 = 0
		for i in 0 ..< gw {
			dot += qr[i] * kr[i]
		}
		gain := 2.0 / (1.0 + math.exp(-(dot * inv_sqrt_gw)))
		h_row := hidden[b * hidden_dim : (b + 1) * hidden_dim]
		v_row := scratch_val[b * hidden_dim : (b + 1) * hidden_dim]
		for h in 0 ..< hidden_dim {
			h_row[h] += v_row[h] * gain
		}
	}
}
