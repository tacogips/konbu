package zenz

import "core:math"

// embed_to_streams looks up token embeddings and copies each row into all num_streams streams.
embed_to_streams :: proc(
	residual: []f32,    // [B, num_streams, H]
	embed_table: []f32, // [V, H]
	tokens: []u32,      // [B]
	B, num_streams, hidden: int,
) {
	joined := num_streams * hidden
	for b in 0 ..< B {
		tid := int(tokens[b])
		emb := embed_table[tid * hidden : (tid + 1) * hidden]
		base := b * joined
		for s in 0 ..< num_streams {
			copy(residual[base + s * hidden : base + (s + 1) * hidden], emb)
		}
	}
}

// final_norm_and_head averages the streams, applies final RMSNorm, and projects
// through the tied embedding matrix to produce logits [B, V].
final_norm_and_head :: proc(
	backend: Backend,
	residual: []f32,      // [B, num_streams, H]
	norm_weight: []f32,   // [H]
	embed_table: []f32,   // [V, H]
	logits_out: []f32,    // [B, V]
	scratch_mean: []f32,  // [B, H]
	scratch_norm: []f32,  // [B, H]
	B: int,
	cfg: Model_Config,
) {
	H := int(cfg.hidden_size)
	S := int(cfg.num_streams)
	V := int(cfg.vocab_size)
	joined := S * H
	inv_s := 1.0 / f32(S)

	for b in 0 ..< B {
		res_b := residual[b * joined : (b + 1) * joined]
		m_row := scratch_mean[b * H : (b + 1) * H]
		for h in 0 ..< H {
			sum: f32 = 0
			for s in 0 ..< S {
				sum += res_b[s * H + h]
			}
			m_row[h] = sum * inv_s
		}
	}
	rms_norm_weighted(scratch_norm[:B * H], scratch_mean[:B * H], norm_weight, B, H, cfg.rms_eps)
	linear(backend, logits_out[:B * V], scratch_norm[:B * H], embed_table, B, V, H)
}

// logits_summary computes argmax and log-sum-exp of one logit vector [V] in f64 for accuracy.
logits_summary :: proc(logits: []f32) -> (argmax_id: u32, lse: f32) {
	if len(logits) == 0 {
		return 0, 0
	}
	best_i := 0
	best_v := logits[0]
	for i in 1 ..< len(logits) {
		if logits[i] > best_v {
			best_v = logits[i]
			best_i = i
		}
	}
	sum_exp: f64 = 0
	bv := f64(best_v)
	for v in logits {
		sum_exp += math.exp(f64(v) - bv)
	}
	return u32(best_i), f32(bv + math.ln(sum_exp))
}
