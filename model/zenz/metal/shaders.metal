#include <metal_stdlib>
#include <metal_simdgroup_matrix>

using namespace metal;

struct EmbedParams {
    uint B;
    uint S;
    uint H;
};

kernel void embed_to_streams(
    device const uint* tokens [[buffer(0)]],
    device const half* embed_f16 [[buffer(1)]],
    device float* residual [[buffer(2)]],
    constant EmbedParams& p [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint h = gid.x;
    uint b = gid.y;
    if (h >= p.H || b >= p.B) {
        return;
    }
    uint tid = tokens[b];
    float v = float(embed_f16[tid * p.H + h]);
    uint base = b * p.S * p.H + h;
    for (uint s = 0; s < p.S; ++s) {
        residual[base + s * p.H] = v;
    }
}

struct RouterReadParams {
    uint B;
    uint S;
    uint H;
    float eps;
};

// One threadgroup (256 threads = 8 simdgroups) per batch row b.
kernel void stream_router_read(
    device const float* residual [[buffer(0)]],
    device const half* router_w [[buffer(1)]],
    device const half* router_b [[buffer(2)]],
    device float* hidden_out [[buffer(3)]],
    device float* write_out [[buffer(4)]],
    constant RouterReadParams& p [[buffer(5)]],
    uint b [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    if (b >= p.B) {
        return;
    }
    uint joined = p.S * p.H;
    uint two_s = 2 * p.S;
    device const float* res = residual + b * joined;

    threadgroup float tg_sq[8];
    threadgroup float tg_inv_rms[1];
    threadgroup float tg_partial[16][8];
    threadgroup float tg_read_w[8];

    float sum_sq = 0.0f;
    for (uint i = tid; i < joined; i += 256) {
        float v = res[i];
        sum_sq += v * v;
    }
    sum_sq = simd_sum(sum_sq);
    if (lane == 0) {
        tg_sq[sg_id] = sum_sq;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float tot = 0.0f;
        for (uint k = 0; k < 8; ++k) {
            tot += tg_sq[k];
        }
        tg_inv_rms[0] = rsqrt(tot / float(joined) + p.eps);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float inv_rms = tg_inv_rms[0];
    float gacc[16];
    for (uint g = 0; g < two_s; ++g) {
        gacc[g] = 0.0f;
    }
    for (uint i = tid; i < joined; i += 256) {
        float xn = res[i] * inv_rms;
        for (uint g = 0; g < two_s; ++g) {
            gacc[g] += xn * float(router_w[g * joined + i]);
        }
    }
    for (uint g = 0; g < two_s; ++g) {
        float s = simd_sum(gacc[g]);
        if (lane == 0) {
            tg_partial[g][sg_id] = s;
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float gates[16];
        for (uint g = 0; g < two_s; ++g) {
            float tot = 0.0f;
            for (uint k = 0; k < 8; ++k) {
                tot += tg_partial[g][k];
            }
            gates[g] = tot + float(router_b[g]);
        }
        float mx = gates[0];
        for (uint s = 1; s < p.S; ++s) {
            mx = max(mx, gates[s]);
        }
        float sum_e = 0.0f;
        for (uint s = 0; s < p.S; ++s) {
            float e = exp(gates[s] - mx);
            tg_read_w[s] = e;
            sum_e += e;
        }
        float inv_e = 1.0f / sum_e;
        for (uint s = 0; s < p.S; ++s) {
            tg_read_w[s] *= inv_e;
            write_out[b * p.S + s] = 2.0f / (1.0f + exp(-gates[p.S + s]));
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    device float* h_out = hidden_out + b * p.H;
    for (uint h = tid; h < p.H; h += 256) {
        float acc = 0.0f;
        for (uint s = 0; s < p.S; ++s) {
            acc += res[s * p.H + h] * tg_read_w[s];
        }
        h_out[h] = acc;
    }
}

struct EngramParams {
    uint B;
    uint H;
    uint d0;
    uint d1;
    uint d2;
    uint gw;
    float eps;
};

// One threadgroup (256 threads = 8 simdgroups) per batch row b.
kernel void apply_engram(
    device float* hidden [[buffer(0)]],
    device const uint* slots [[buffer(1)]], // [B, 3]
    device const half* table2 [[buffer(2)]],
    device const half* table3 [[buffer(3)]],
    device const half* table4 [[buffer(4)]],
    device const half* w_val [[buffer(5)]],  // [H, EW]
    device const half* w_q [[buffer(6)]],    // [GW, H]
    device const half* w_k [[buffer(7)]],    // [GW, EW]
    constant EngramParams& p [[buffer(8)]],
    uint b [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    if (b >= p.B) {
        return;
    }
    uint ew = p.d0 + p.d1 + p.d2;
    device float* h_row = hidden + b * p.H;

    threadgroup float tg_mem[128];
    threadgroup float tg_q[64];
    threadgroup float tg_k[64];
    threadgroup float tg_gain[1];

    uint s0 = slots[b * 3 + 0];
    uint s1 = slots[b * 3 + 1];
    uint s2 = slots[b * 3 + 2];

    for (uint i = tid; i < ew; i += 256) {
        if (i < p.d0) {
            tg_mem[i] = float(table2[s0 * p.d0 + i]);
        } else if (i < p.d0 + p.d1) {
            tg_mem[i] = float(table3[s1 * p.d1 + (i - p.d0)]);
        } else {
            tg_mem[i] = float(table4[s2 * p.d2 + (i - p.d0 - p.d1)]);
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Project query [GW, H] and key [GW, EW] using 8 simdgroups across g = 0..GW-1.
    for (uint g = sg_id; g < p.gw; g += 8) {
        float acc_q = 0.0f;
        device const half* wq_row = w_q + g * p.H;
        for (uint i = lane; i < p.H; i += 32) {
            acc_q += h_row[i] * float(wq_row[i]);
        }
        acc_q = simd_sum(acc_q);

        float acc_k = 0.0f;
        device const half* wk_row = w_k + g * ew;
        for (uint i = lane; i < ew; i += 32) {
            acc_k += tg_mem[i] * float(wk_row[i]);
        }
        acc_k = simd_sum(acc_k);

        if (lane == 0) {
            tg_q[g] = acc_q;
            tg_k[g] = acc_k;
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float sq_q = 0.0f;
        float sq_k = 0.0f;
        for (uint g = 0; g < p.gw; ++g) {
            sq_q += tg_q[g] * tg_q[g];
            sq_k += tg_k[g] * tg_k[g];
        }
        float inv_q = rsqrt(sq_q / float(p.gw) + p.eps);
        float inv_k = rsqrt(sq_k / float(p.gw) + p.eps);
        float dot = 0.0f;
        for (uint g = 0; g < p.gw; ++g) {
            dot += (tg_q[g] * inv_q) * (tg_k[g] * inv_k);
        }
        float sc = dot * rsqrt(float(p.gw));
        tg_gain[0] = 2.0f / (1.0f + exp(-sc));
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float gain = tg_gain[0];
    for (uint h = tid; h < p.H; h += 256) {
        device const half* wv_row = w_val + h * ew;
        float acc = 0.0f;
        for (uint j = 0; j < ew; ++j) {
            acc += tg_mem[j] * float(wv_row[j]);
        }
        h_row[h] += acc * gain;
    }
}

struct RmsNormParams {
    uint B;
    uint H;
    float eps;
};

kernel void rms_norm_weighted(
    device const float* x [[buffer(0)]],
    device const half* weight [[buffer(1)]],
    device float* out [[buffer(2)]],
    constant RmsNormParams& p [[buffer(3)]],
    uint b [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    if (b >= p.B) {
        return;
    }
    device const float* xr = x + b * p.H;
    device float* orow = out + b * p.H;

    threadgroup float tg_sq[8];
    threadgroup float tg_inv_rms[1];

    float sum_sq = 0.0f;
    for (uint i = tid; i < p.H; i += 256) {
        float v = xr[i];
        sum_sq += v * v;
    }
    sum_sq = simd_sum(sum_sq);
    if (lane == 0) {
        tg_sq[sg_id] = sum_sq;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float tot = 0.0f;
        for (uint k = 0; k < 8; ++k) {
            tot += tg_sq[k];
        }
        tg_inv_rms[0] = rsqrt(tot / float(p.H) + p.eps);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float inv_rms = tg_inv_rms[0];
    for (uint i = tid; i < p.H; i += 256) {
        orow[i] = xr[i] * inv_rms * float(weight[i]);
    }
}

struct LinearParams {
    uint M;
    uint N;
    uint K;
};

// Tiled simdgroup_float8x8 GEMM reading half weights for narrow M (1 <= M <= 8).
// Tile: BM = 8, BN = 32, BK = 32. Threadgroup: 128 threads (4 simdgroups arranged 1x4 along N).
// Executes the exact same K-blocking and simdgroup_multiply_accumulate sequence as linear_simdgroup_f16,
// guaranteeing bit-identical outputs across batch sizes (fresh vs cached prefix reuse).
kernel void linear_simdgroup_m8_f16(
    device const float* x [[buffer(0)]],
    device const half* w [[buffer(1)]],
    device float* out [[buffer(2)]],
    constant LinearParams& p [[buffer(3)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    uint n0 = tgid.x * 32;
    uint m0 = tgid.y * 8;

    threadgroup float tg_a[8][32];
    threadgroup float tg_b[32][32];
    threadgroup float tg_out[8][32];

    simdgroup_float8x8 c = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

    for (uint k0 = 0; k0 < p.K; k0 += 32) {
        for (uint idx = tid; idx < 256; idx += 128) {
            uint lm = idx >> 5;
            uint lk = idx & 31;
            uint gm = m0 + lm;
            uint gk = k0 + lk;
            tg_a[lm][lk] = (gm < p.M && gk < p.K) ? x[gm * p.K + gk] : 0.0f;
        }
        for (uint idx = tid; idx < 1024; idx += 128) {
            uint ln = idx >> 5;
            uint lk = idx & 31;
            uint gn = n0 + ln;
            uint gk = k0 + lk;
            tg_b[ln][lk] = (gn < p.N && gk < p.K) ? float(w[gn * p.K + gk]) : 0.0f;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 32; kk += 8) {
            simdgroup_float8x8 ma;
            simdgroup_float8x8 mb;
            simdgroup_load(ma, &tg_a[0][kk], 32);
            simdgroup_load(mb, &tg_b[sg_id * 8][kk], 32, ulong2(0, 0), true);
            simdgroup_multiply_accumulate(c, ma, mb, c);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    simdgroup_store(c, &tg_out[0][sg_id * 8], 32);
    threadgroup_barrier(mem_flags::mem_threadgroup);

    for (uint idx = tid; idx < 256; idx += 128) {
        uint lm = idx >> 5;
        uint ln = idx & 31;
        uint gm = m0 + lm;
        uint gn = n0 + ln;
        if (gm < p.M && gn < p.N) {
            out[gm * p.N + gn] = tg_out[lm][ln];
        }
    }
}

// Tiled simdgroup_float8x8 GEMM reading half weights for M >= 9.
// Tile: BM = 16, BN = 32, BK = 32. Threadgroup: 128 threads (4 simdgroups arranged 2x2).
kernel void linear_simdgroup_f16(
    device const float* x [[buffer(0)]],
    device const half* w [[buffer(1)]],
    device float* out [[buffer(2)]],
    constant LinearParams& p [[buffer(3)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    uint n0 = tgid.x * 32;
    uint m0 = tgid.y * 16;

    uint sg_m = sg_id >> 1; // 0 or 1 (rows 0..7 or 8..15)
    uint sg_n = sg_id & 1;  // 0 or 1 (cols 0..15 or 16..31)

    threadgroup float tg_a[16][32];
    threadgroup float tg_b[32][32];
    threadgroup float tg_out[16][32];

    simdgroup_float8x8 c0 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c1 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

    for (uint k0 = 0; k0 < p.K; k0 += 32) {
        // Cooperatively load tg_a[16][32] = 512 elements (4 per thread).
        for (uint idx = tid; idx < 512; idx += 128) {
            uint lm = idx >> 5;
            uint lk = idx & 31;
            uint gm = m0 + lm;
            uint gk = k0 + lk;
            tg_a[lm][lk] = (gm < p.M && gk < p.K) ? x[gm * p.K + gk] : 0.0f;
        }
        // Cooperatively load tg_b[32][32] = 1024 elements (8 per thread).
        for (uint idx = tid; idx < 1024; idx += 128) {
            uint ln = idx >> 5;
            uint lk = idx & 31;
            uint gn = n0 + ln;
            uint gk = k0 + lk;
            tg_b[ln][lk] = (gn < p.N && gk < p.K) ? float(w[gn * p.K + gk]) : 0.0f;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 32; kk += 8) {
            simdgroup_float8x8 ma;
            simdgroup_float8x8 mb0;
            simdgroup_float8x8 mb1;
            simdgroup_load(ma, &tg_a[sg_m * 8][kk], 32);
            simdgroup_load(mb0, &tg_b[sg_n * 16 + 0][kk], 32, ulong2(0, 0), true);
            simdgroup_load(mb1, &tg_b[sg_n * 16 + 8][kk], 32, ulong2(0, 0), true);
            simdgroup_multiply_accumulate(c0, ma, mb0, c0);
            simdgroup_multiply_accumulate(c1, ma, mb1, c1);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    simdgroup_store(c0, &tg_out[sg_m * 8][sg_n * 16 + 0], 32);
    simdgroup_store(c1, &tg_out[sg_m * 8][sg_n * 16 + 8], 32);
    threadgroup_barrier(mem_flags::mem_threadgroup);

    for (uint idx = tid; idx < 512; idx += 128) {
        uint lm = idx >> 5;
        uint ln = idx & 31;
        uint gm = m0 + lm;
        uint gn = n0 + ln;
        if (gm < p.M && gn < p.N) {
            out[gm * p.N + gn] = tg_out[lm][ln];
        }
    }
}

struct RopeStoreParams {
    uint B;
    uint nh;
    uint nkv;
    uint hd;
    uint b_prompt;       // rows [0..b_prompt-1] are prompt tokens, [b_prompt..B-1] are trie nodes
    uint start_pos;      // prompt start position
    uint prompt_len;     // total prompt length (for trie position = prompt_len + node_depth)
    uint prompt_layer_off;
    uint trie_layer_off;
};

// One threadgroup (256 threads) per batch row b.
// Supports unified prompt + flat candidate trie batching in a single forward pass.
kernel void rope_and_store_kv(
    device float* q [[buffer(0)]],
    device float* k [[buffer(1)]],
    device const float* v [[buffer(2)]],
    device const float* cos_tbl [[buffer(3)]],
    device const float* sin_tbl [[buffer(4)]],
    device float* prompt_k [[buffer(5)]],
    device float* prompt_v [[buffer(6)]],
    device float* trie_k [[buffer(7)]],
    device float* trie_v [[buffer(8)]],
    device const uint* node_depths [[buffer(9)]],
    constant RopeStoreParams& p [[buffer(10)]],
    uint b [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]])
{
    if (b >= p.B) {
        return;
    }
    uint half_hd = p.hd >> 1;
    uint H = p.nh * p.hd;
    uint kv_dim = p.nkv * p.hd;
    bool is_prompt = (b < p.b_prompt);
    uint pos = is_prompt ? (p.start_pos + b) : (p.prompt_len + node_depths[b - p.b_prompt]);
    uint dst_slot = is_prompt ? (p.start_pos + b) : (b - p.b_prompt);

    device const float* c_row = cos_tbl + pos * half_hd;
    device const float* s_row = sin_tbl + pos * half_hd;
    device float* dst_k = is_prompt ? (prompt_k + p.prompt_layer_off + dst_slot * kv_dim)
                                    : (trie_k + p.trie_layer_off + dst_slot * kv_dim);
    device float* dst_v = is_prompt ? (prompt_v + p.prompt_layer_off + dst_slot * kv_dim)
                                    : (trie_v + p.trie_layer_off + dst_slot * kv_dim);

    uint q_pairs = p.nh * half_hd;
    for (uint idx = tid; idx < q_pairs; idx += 256) {
        uint h = idx / half_hd;
        uint j = idx % half_hd;
        uint off = b * H + h * p.hd;
        float x0 = q[off + j];
        float x1 = q[off + j + half_hd];
        float c = c_row[j];
        float s = s_row[j];
        q[off + j] = x0 * c - x1 * s;
        q[off + j + half_hd] = x1 * c + x0 * s;
    }

    uint k_pairs = p.nkv * half_hd;
    for (uint idx = tid; idx < k_pairs; idx += 256) {
        uint h = idx / half_hd;
        uint j = idx % half_hd;
        uint off = b * kv_dim + h * p.hd;
        float x0 = k[off + j];
        float x1 = k[off + j + half_hd];
        float c = c_row[j];
        float s = s_row[j];
        dst_k[h * p.hd + j] = x0 * c - x1 * s;
        dst_k[h * p.hd + j + half_hd] = x1 * c + x0 * s;
    }

    for (uint i = tid; i < kv_dim; i += 256) {
        dst_v[i] = v[b * kv_dim + i];
    }
}

struct AttnParams {
    uint B;
    uint nh;
    uint nkv;
    uint hd;
    uint b_prompt;
    uint start_pos;
    uint prompt_len;
    uint prompt_layer_off;
    uint trie_layer_off;
    float scale;
};

// One simdgroup (32 threads) per (qh, b). Supports hd <= 32 directly in registers.
// Handles prompt causal rows [0..b_prompt-1] and flat trie rows [b_prompt..B-1] in one dispatch.
kernel void attention_gqa(
    device const float* q [[buffer(0)]],
    device const float* prompt_k [[buffer(1)]],
    device const float* prompt_v [[buffer(2)]],
    device const float* trie_k [[buffer(3)]],
    device const float* trie_v [[buffer(4)]],
    device const uint* ancestors [[buffer(5)]],
    device const uint* anc_offsets [[buffer(6)]],
    device const uint* node_depths [[buffer(7)]],
    device float* attn_out [[buffer(8)]],
    constant AttnParams& p [[buffer(9)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint lane [[thread_index_in_simdgroup]])
{
    uint qh = tgid.x;
    uint b = tgid.y;
    if (qh >= p.nh || b >= p.B) {
        return;
    }
    uint H = p.nh * p.hd;
    uint kv_dim = p.nkv * p.hd;
    uint group = p.nh / p.nkv;
    uint kh = qh / group;

    float q_val = (lane < p.hd) ? q[b * H + qh * p.hd + lane] : 0.0f;
    float m = -1e30f;
    float l = 0.0f;
    float acc = 0.0f;

    bool is_prompt = (b < p.b_prompt);
    uint p_len = is_prompt ? (p.start_pos + b + 1) : p.prompt_len;
    device const float* pk_layer = prompt_k + p.prompt_layer_off + kh * p.hd;
    device const float* pv_layer = prompt_v + p.prompt_layer_off + kh * p.hd;

    for (uint t = 0; t < p_len; ++t) {
        float k_val = (lane < p.hd) ? pk_layer[t * kv_dim + lane] : 0.0f;
        float v_val = (lane < p.hd) ? pv_layer[t * kv_dim + lane] : 0.0f;
        float sc = simd_sum(q_val * k_val) * p.scale;
        float m_new = max(m, sc);
        float alpha = exp(m - m_new);
        float prob = exp(sc - m_new);
        l = l * alpha + prob;
        acc = acc * alpha + prob * v_val;
        m = m_new;
    }

    if (!is_prompt) {
        uint nid = b - p.b_prompt;
        uint anc_len = node_depths[nid] + 1;
        device const uint* anc_b = ancestors + anc_offsets[nid];
        device const float* tk_layer = trie_k + p.trie_layer_off + kh * p.hd;
        device const float* tv_layer = trie_v + p.trie_layer_off + kh * p.hd;
        for (uint j = 0; j < anc_len; ++j) {
            uint anc_nid = anc_b[j];
            float k_val = (lane < p.hd) ? tk_layer[anc_nid * kv_dim + lane] : 0.0f;
            float v_val = (lane < p.hd) ? tv_layer[anc_nid * kv_dim + lane] : 0.0f;
            float sc = simd_sum(q_val * k_val) * p.scale;
            float m_new = max(m, sc);
            float alpha = exp(m - m_new);
            float prob = exp(sc - m_new);
            l = l * alpha + prob;
            acc = acc * alpha + prob * v_val;
            m = m_new;
        }
    }

    if (lane < p.hd) {
        attn_out[b * H + qh * p.hd + lane] = acc / l;
    }
}

struct RouterWriteParams {
    uint B;
    uint S;
    uint H;
};

kernel void stream_router_write(
    device float* residual [[buffer(0)]],
    device const float* branch [[buffer(1)]],
    device const float* write_gates [[buffer(2)]],
    constant RouterWriteParams& p [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint h = gid.x;
    uint b = gid.y;
    if (h >= p.H || b >= p.B) {
        return;
    }
    float bv = branch[b * p.H + h];
    uint res_base = b * p.S * p.H + h;
    uint g_base = b * p.S;
    for (uint s = 0; s < p.S; ++s) {
        residual[res_base + s * p.H] += write_gates[g_base + s] * bv;
    }
}

kernel void swiglu_in_place(
    device float* gate [[buffer(0)]],
    device const float* up [[buffer(1)]],
    constant uint& total [[buffer(2)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid >= total) {
        return;
    }
    float g = gate[gid];
    gate[gid] = (g / (1.0f + exp(-g))) * up[gid];
}

struct MoeRouterParams {
    uint B;
    uint E;
    uint H;
};

// One threadgroup (256 threads = 8 simdgroups) per batch row b.
kernel void moe_router_argmax(
    device const float* x_norm [[buffer(0)]],
    device const half* w_router [[buffer(1)]],
    device uint* routes [[buffer(2)]],
    constant MoeRouterParams& p [[buffer(3)]],
    uint b [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    if (b >= p.B) {
        return;
    }
    device const float* xr = x_norm + b * p.H;
    threadgroup float tg_scores[8];

    if (sg_id < p.E) {
        device const half* wr = w_router + sg_id * p.H;
        float acc = 0.0f;
        for (uint i = lane; i < p.H; i += 32) {
            acc += xr[i] * float(wr[i]);
        }
        acc = simd_sum(acc);
        if (lane == 0) {
            tg_scores[sg_id] = acc;
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        uint best_e = 0;
        float best_v = tg_scores[0];
        for (uint e = 1; e < p.E; ++e) {
            if (tg_scores[e] > best_v) {
                best_v = tg_scores[e];
                best_e = e;
            }
        }
        routes[b] = best_e;
    }
}

struct MoeFfnParams {
    uint B;
    uint H;
    uint I;
    uint gate_offs[8]; // half-element offset from matrices_f16 base
    uint up_offs[8];
    uint down_offs[8];
};

// Grid: (ceil(I / 4), B, 1), threadgroup: (32, 4, 1)
kernel void moe_gate_up_swiglu(
    device const float* x_norm [[buffer(0)]],
    device const half* weights_base [[buffer(1)]],
    device const uint* routes [[buffer(2)]],
    device float* ffn_gate [[buffer(3)]],
    constant MoeFfnParams& p [[buffer(4)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint2 lid [[thread_position_in_threadgroup]])
{
    uint n = tgid.x * 4 + lid.y;
    uint b = tgid.y;
    if (n >= p.I || b >= p.B) {
        return;
    }
    uint lane = lid.x;
    uint e = routes[b];
    device const float* xr = x_norm + b * p.H;
    device const half* wg_row = weights_base + p.gate_offs[e] + n * p.H;
    device const half* wu_row = weights_base + p.up_offs[e] + n * p.H;

    float g = 0.0f;
    float u = 0.0f;
    if ((p.H & 3u) == 0) {
        for (uint k = lane * 4; k < p.H; k += 128) {
            float4 xv = *(device const float4*)(xr + k);
            g += dot(xv, float4(*(device const half4*)(wg_row + k)));
            u += dot(xv, float4(*(device const half4*)(wu_row + k)));
        }
    } else {
        for (uint k = lane; k < p.H; k += 32) {
            float xv = xr[k];
            g += xv * float(wg_row[k]);
            u += xv * float(wu_row[k]);
        }
    }
    float sgv = simd_sum(g);
    float suv = simd_sum(u);
    if (lane == 0) {
        ffn_gate[b * p.I + n] = (sgv / (1.0f + exp(-sgv))) * suv;
    }
}

// Grid: (ceil(H / 4), B, 1), threadgroup: (32, 4, 1)
kernel void moe_down(
    device const float* ffn_gate [[buffer(0)]],
    device const half* weights_base [[buffer(1)]],
    device const uint* routes [[buffer(2)]],
    device float* branch_out [[buffer(3)]],
    constant MoeFfnParams& p [[buffer(4)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint2 lid [[thread_position_in_threadgroup]])
{
    uint n = tgid.x * 4 + lid.y;
    uint b = tgid.y;
    if (n >= p.H || b >= p.B) {
        return;
    }
    uint lane = lid.x;
    uint e = routes[b];
    device const float* gr = ffn_gate + b * p.I;
    device const half* wd_row = weights_base + p.down_offs[e] + n * p.I;

    float acc = 0.0f;
    if ((p.I & 3u) == 0) {
        for (uint k = lane * 4; k < p.I; k += 128) {
            acc += dot(*(device const float4*)(gr + k), float4(*(device const half4*)(wd_row + k)));
        }
    } else {
        for (uint k = lane; k < p.I; k += 32) {
            acc += gr[k] * float(wd_row[k]);
        }
    }
    float s = simd_sum(acc);
    if (lane == 0) {
        branch_out[b * p.H + n] = s;
    }
}

struct FinalNormParams {
    uint row_offset;
    uint B_out;
    uint S;
    uint H;
    float eps;
};

// Averages S streams and applies final weighted RMSNorm for B_out rows starting at row_offset.
// Grid: (B_out, 1, 1), threadgroup: (256, 1, 1)
kernel void final_mean_and_norm(
    device const float* residual [[buffer(0)]],
    device const half* norm_w [[buffer(1)]],
    device float* head_norm [[buffer(2)]],
    constant FinalNormParams& p [[buffer(3)]],
    uint b [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    if (b >= p.B_out) {
        return;
    }
    uint joined = p.S * p.H;
    device const float* res = residual + (p.row_offset + b) * joined;
    device float* dst = head_norm + b * p.H;
    float inv_s = 1.0f / float(p.S);

    threadgroup float tg_sq[8];
    threadgroup float tg_inv_rms[1];

    float sum_sq = 0.0f;
    for (uint h = tid; h < p.H; h += 256) {
        float m = 0.0f;
        for (uint s = 0; s < p.S; ++s) {
            m += res[s * p.H + h];
        }
        m *= inv_s;
        dst[h] = m;
        sum_sq += m * m;
    }
    sum_sq = simd_sum(sum_sq);
    if (lane == 0) {
        tg_sq[sg_id] = sum_sq;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float tot = 0.0f;
        for (uint k = 0; k < 8; ++k) {
            tot += tg_sq[k];
        }
        tg_inv_rms[0] = rsqrt(tot / float(p.H) + p.eps);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float inv_rms = tg_inv_rms[0];
    for (uint h = tid; h < p.H; h += 256) {
        dst[h] = dst[h] * inv_rms * float(norm_w[h]);
    }
}

struct LogitSummary {
    uint argmax_id;
    float lse;
};

struct GatherQuery {
    uint row_b;
    uint token_id;
    uint out_idx;
};

struct SummaryParams {
    uint B;           // number of trie nodes to summarize (rows [row_base .. row_base+B-1])
    uint V;
    uint row_base;    // 1 if row 0 is cached_last_logits, 0 otherwise
    uint query_count;
};

// Computes exact argmax (lowest index on tie) and log-sum-exp for each trie node nid in [0..B-1],
// stores to summaries_out[nid], and gathers candidate next-token logits.
// Grid: (B, 1, 1), threadgroup: (256, 1, 1)
kernel void logits_summary_and_gather(
    device const float* logits [[buffer(0)]],
    device LogitSummary* summaries_out [[buffer(1)]],
    device const GatherQuery* queries [[buffer(2)]],
    device float* query_out [[buffer(3)]],
    constant SummaryParams& p [[buffer(4)]],
    uint nid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    if (nid >= p.B) {
        return;
    }
    device const float* row = logits + (p.row_base + nid) * p.V;

    threadgroup float tg_max[8];
    threadgroup uint tg_idx[8];
    threadgroup float tg_sum[8];
    threadgroup float tg_best_val[1];

    float best_v = -1e30f;
    uint best_i = 0xFFFFFFFFu;
    for (uint i = tid; i < p.V; i += 256) {
        float v = row[i];
        if (v > best_v || (v == best_v && i < best_i)) {
            best_v = v;
            best_i = i;
        }
    }
    // Reduce within simdgroup.
    for (uint offset = 16; offset > 0; offset >>= 1) {
        float ov = simd_shuffle_down(best_v, offset);
        uint oi = simd_shuffle_down(best_i, offset);
        if (ov > best_v || (ov == best_v && oi < best_i)) {
            best_v = ov;
            best_i = oi;
        }
    }
    if (lane == 0) {
        tg_max[sg_id] = best_v;
        tg_idx[sg_id] = best_i;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float bv = tg_max[0];
        uint bi = tg_idx[0];
        for (uint k = 1; k < 8; ++k) {
            if (tg_max[k] > bv || (tg_max[k] == bv && tg_idx[k] < bi)) {
                bv = tg_max[k];
                bi = tg_idx[k];
            }
        }
        tg_best_val[0] = bv;
        tg_idx[0] = bi;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float bv = tg_best_val[0];
    float sum_e = 0.0f;
    for (uint i = tid; i < p.V; i += 256) {
        sum_e += exp(row[i] - bv);
    }
    sum_e = simd_sum(sum_e);
    if (lane == 0) {
        tg_sum[sg_id] = sum_e;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float tot = 0.0f;
        for (uint k = 0; k < 8; ++k) {
            tot += tg_sum[k];
        }
        summaries_out[nid].argmax_id = tg_idx[0];
        summaries_out[nid].lse = bv + log(tot);
    }

    for (uint q = tid; q < p.query_count; q += 256) {
        GatherQuery gq = queries[q];
        if (gq.row_b == nid) {
            query_out[gq.out_idx] = row[gq.token_id];
        }
    }
}
