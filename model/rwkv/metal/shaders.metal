#include <metal_stdlib>
#include <metal_simdgroup_matrix>

using namespace metal;

constant float INV_SQRT_E = 0.6065306597126334f;

struct EmbedParams {
    uint B;
    uint C;
};

kernel void embed_tokens(
    device const uint* tokens [[buffer(0)]],
    device const half* embed_f16 [[buffer(1)]],
    device float* hidden [[buffer(2)]],
    constant EmbedParams& p [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint c = gid.x;
    uint b = gid.y;
    if (c >= p.C || b >= p.B) {
        return;
    }
    uint tid = tokens[b];
    hidden[b * p.C + c] = float(embed_f16[tid * p.C + c]);
}

struct LayerNormParams {
    uint row_offset;
    uint B;
    uint C;
    float eps;
};

// One threadgroup (256 threads = 8 simdgroups) per row b. Safe for x == out when row_offset == 0.
kernel void layer_norm_f16(
    device const float* x [[buffer(0)]],
    device const half* weight [[buffer(1)]],
    device const half* bias [[buffer(2)]],
    device float* out [[buffer(3)]],
    constant LayerNormParams& p [[buffer(4)]],
    uint b [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    if (b >= p.B) {
        return;
    }
    device const float* xr = x + (p.row_offset + b) * p.C;
    device float* orow = out + b * p.C;

    threadgroup float tg_sum[8];
    threadgroup float tg_stats[2];

    float sum = 0.0f;
    for (uint i = tid; i < p.C; i += 256) {
        sum += xr[i];
    }
    sum = simd_sum(sum);
    if (lane == 0) {
        tg_sum[sg_id] = sum;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float tot = 0.0f;
        for (uint k = 0; k < 8; ++k) {
            tot += tg_sum[k];
        }
        tg_stats[0] = tot / float(p.C);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float mean = tg_stats[0];
    float var_sum = 0.0f;
    for (uint i = tid; i < p.C; i += 256) {
        float d = xr[i] - mean;
        var_sum += d * d;
    }
    var_sum = simd_sum(var_sum);
    if (lane == 0) {
        tg_sum[sg_id] = var_sum;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float tot = 0.0f;
        for (uint k = 0; k < 8; ++k) {
            tot += tg_sum[k];
        }
        tg_stats[1] = rsqrt(tot / float(p.C) + p.eps);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float inv_std = tg_stats[1];
    for (uint i = tid; i < p.C; i += 256) {
        orow[i] = (xr[i] - mean) * inv_std * float(weight[i]) + float(bias[i]);
    }
}

struct ShiftAttParams {
    uint B;
    uint C;
    uint has_base;
    uint base_layer_off;
};

kernel void token_shift_att(
    device const float* attn_in [[buffer(0)]],
    device const int* parent_row [[buffer(1)]],
    device const float* base_shift [[buffer(2)]],
    device const half* x_r [[buffer(3)]],
    device const half* x_w [[buffer(4)]],
    device const half* x_k [[buffer(5)]],
    device const half* x_v [[buffer(6)]],
    device const half* x_a [[buffer(7)]],
    device const half* x_g [[buffer(8)]],
    device float* out_xr [[buffer(9)]],
    device float* out_xw [[buffer(10)]],
    device float* out_xk [[buffer(11)]],
    device float* out_xv [[buffer(12)]],
    device float* out_xa [[buffer(13)]],
    device float* out_xg [[buffer(14)]],
    constant ShiftAttParams& p [[buffer(15)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint c = gid.x;
    uint b = gid.y;
    if (c >= p.C || b >= p.B) {
        return;
    }
    uint idx = b * p.C + c;
    float xc = attn_in[idx];
    int pr = parent_row[b];
    float pv = 0.0f;
    if (pr >= 0) {
        pv = attn_in[uint(pr) * p.C + c];
    } else if (p.has_base != 0) {
        pv = base_shift[p.base_layer_off + c];
    }
    float d = pv - xc;
    out_xr[idx] = xc + float(x_r[c]) * d;
    out_xw[idx] = xc + float(x_w[c]) * d;
    out_xk[idx] = xc + float(x_k[c]) * d;
    out_xv[idx] = xc + float(x_v[c]) * d;
    out_xa[idx] = xc + float(x_a[c]) * d;
    out_xg[idx] = xc + float(x_g[c]) * d;
}

struct ShiftFfnParams {
    uint B;
    uint C;
    uint has_base;
    uint base_layer_off;
};

kernel void token_shift_ffn(
    device const float* ffn_in [[buffer(0)]],
    device const int* parent_row [[buffer(1)]],
    device const float* base_shift [[buffer(2)]],
    device const half* ffn_x_k [[buffer(3)]],
    device float* out_xk [[buffer(4)]],
    constant ShiftFfnParams& p [[buffer(5)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint c = gid.x;
    uint b = gid.y;
    if (c >= p.C || b >= p.B) {
        return;
    }
    uint idx = b * p.C + c;
    float xc = ffn_in[idx];
    int pr = parent_row[b];
    float pv = 0.0f;
    if (pr >= 0) {
        pv = ffn_in[uint(pr) * p.C + c];
    } else if (p.has_base != 0) {
        pv = base_shift[p.base_layer_off + c];
    }
    out_xk[idx] = xc + float(ffn_x_k[c]) * (pv - xc);
}

struct SaveShiftParams {
    uint C;
    uint layer_off;
    int save_row0;
    int save_row1;
    int save_row2;
};

kernel void save_shifts(
    device const float* normed [[buffer(0)]],
    device float* snap0 [[buffer(1)]],
    device float* snap1 [[buffer(2)]],
    device float* snap2 [[buffer(3)]],
    constant SaveShiftParams& p [[buffer(4)]],
    uint gid [[thread_position_in_grid]])
{
    uint c = gid;
    if (c >= p.C) {
        return;
    }
    if (p.save_row0 >= 0) {
        snap0[p.layer_off + c] = normed[uint(p.save_row0) * p.C + c];
    }
    if (p.save_row1 >= 0) {
        snap1[p.layer_off + c] = normed[uint(p.save_row1) * p.C + c];
    }
    if (p.save_row2 >= 0) {
        snap2[p.layer_off + c] = normed[uint(p.save_row2) * p.C + c];
    }
}

struct LinearParams {
    uint M;
    uint N;
    uint K;
};

// Tiled simdgroup_float8x8 GEMM reading half weights for narrow M (1 <= M <= 8).
// Uses the exact same K-blocking (32) and simdgroup_multiply_accumulate sequence as linear_simdgroup_f16
// so fresh and cached prefix reuse match bit-for-bit on matrix products.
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

    uint sg_m = sg_id >> 1;
    uint sg_n = sg_id & 1;

    threadgroup float tg_a[16][32];
    threadgroup float tg_b[32][32];
    threadgroup float tg_out[16][32];

    simdgroup_float8x8 c0 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c1 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

    for (uint k0 = 0; k0 < p.K; k0 += 32) {
        for (uint idx = tid; idx < 512; idx += 128) {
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

struct ActParams {
    uint total;
    uint C;
    uint mode; // 0=tanh, 1=sigmoid, 2=sq_relu, 3=bias+w_log, 4=bias+sigmoid
};

kernel void elem_act_f16bias(
    device float* x [[buffer(0)]],
    device const half* bias [[buffer(1)]],
    constant ActParams& p [[buffer(2)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid >= p.total) {
        return;
    }
    float v = x[gid];
    if (p.mode == 0) {
        x[gid] = tanh(v);
    } else if (p.mode == 1) {
        x[gid] = 1.0f / (1.0f + exp(-v));
    } else if (p.mode == 2) {
        float r = max(0.0f, v);
        x[gid] = r * r;
    } else if (p.mode == 3) {
        float s = v + float(bias[gid % p.C]);
        x[gid] = -INV_SQRT_E / (1.0f + exp(-s));
    } else if (p.mode == 4) {
        float s = v + float(bias[gid % p.C]);
        x[gid] = 1.0f / (1.0f + exp(-s));
    }
}

struct VFirstParams {
    uint total;
    uint C;
    uint is_layer0;
};

kernel void apply_v_first(
    device float* v [[buffer(0)]],
    device float* v_first [[buffer(1)]],
    device const float* v_gate_raw [[buffer(2)]],
    device const half* v0_bias [[buffer(3)]],
    constant VFirstParams& p [[buffer(4)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid >= p.total) {
        return;
    }
    if (p.is_layer0 != 0) {
        v_first[gid] = v[gid];
    } else {
        float g = 1.0f / (1.0f + exp(-(v_gate_raw[gid] + float(v0_bias[gid % p.C]))));
        float vv = v[gid];
        v[gid] = vv + (v_first[gid] - vv) * g;
    }
}

struct KkParams {
    uint B;
    uint H;
    uint N;
};

// One simdgroup (32 threads) per (h, b). Works for any head_dim N.
kernel void prepare_kk_and_scale_k(
    device float* k [[buffer(0)]],
    device const float* a [[buffer(1)]],
    device const half* k_k [[buffer(2)]],
    device const half* k_a [[buffer(3)]],
    device float* kk [[buffer(4)]],
    constant KkParams& p [[buffer(5)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint lane [[thread_index_in_simdgroup]])
{
    uint h = tgid.x;
    uint b = tgid.y;
    if (h >= p.H || b >= p.B) {
        return;
    }
    uint C = p.H * p.N;
    uint off = b * C + h * p.N;
    uint w_off = h * p.N;

    float sq = 0.0f;
    for (uint j = lane; j < p.N; j += 32) {
        float val = k[off + j] * float(k_k[w_off + j]);
        kk[off + j] = val;
        sq += val * val;
    }
    sq = simd_sum(sq);
    float inv_norm = 1.0f / max(sqrt(sq), 1e-12f);

    for (uint j = lane; j < p.N; j += 32) {
        kk[off + j] *= inv_norm;
        k[off + j] = k[off + j] * (1.0f + (a[off + j] - 1.0f) * float(k_a[w_off + j]));
    }
}

struct WkvPromptParams {
    uint B_prompt;
    uint H;
    uint N;
    uint has_base;
    uint layer_off; // l * H * N * N (in floats)
    int save_row0;
    int save_row1;
    int save_row2;
};

// Keeps per-head [N, N] WKV state in registers across the entire prompt chain B_prompt.
// Grid: (H, 1, 1), threadgroup: (256, 1, 1) = 8 simdgroups. Supports N <= 64.
kernel void wkv_prompt_chain(
    device const float* base_wkv [[buffer(0)]],
    device const float* r_buf [[buffer(1)]],
    device const float* w_log_buf [[buffer(2)]],
    device const float* k_buf [[buffer(3)]],
    device const float* v_buf [[buffer(4)]],
    device const float* kk_buf [[buffer(5)]],
    device const float* a_buf [[buffer(6)]],
    device float* y_out [[buffer(7)]],
    device float* snap0_wkv [[buffer(8)]],
    device float* snap1_wkv [[buffer(9)]],
    device float* snap2_wkv [[buffer(10)]],
    constant WkvPromptParams& p [[buffer(11)]],
    uint h [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    if (h >= p.H || p.B_prompt == 0) {
        return;
    }
    uint N = p.N;
    uint C = p.H * N;
    uint h_off = h * N;
    uint s_off = p.layer_off + h * N * N;

    float s0[8];
    float s1[8];
    uint j0 = lane;
    uint j1 = lane + 32;

    for (uint m = 0; m < 8; ++m) {
        uint i = sg_id + m * 8;
        if (p.has_base != 0 && i < N) {
            uint row_base = s_off + i * N;
            s0[m] = (j0 < N) ? base_wkv[row_base + j0] : 0.0f;
            s1[m] = (j1 < N) ? base_wkv[row_base + j1] : 0.0f;
        } else {
            s0[m] = 0.0f;
            s1[m] = 0.0f;
        }
    }

    threadgroup float tg_r[64];
    threadgroup float tg_d[64];
    threadgroup float tg_k[64];
    threadgroup float tg_v[64];
    threadgroup float tg_kk[64];
    threadgroup float tg_b[64];

    for (uint t = 0; t < p.B_prompt; ++t) {
        uint tok_off = t * C + h_off;
        if (tid < N) {
            float kkv = kk_buf[tok_off + tid];
            tg_r[tid] = r_buf[tok_off + tid];
            tg_d[tid] = exp(w_log_buf[tok_off + tid]);
            tg_k[tid] = k_buf[tok_off + tid];
            tg_v[tid] = v_buf[tok_off + tid];
            tg_kk[tid] = kkv;
            tg_b[tid] = kkv * a_buf[tok_off + tid];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        float r0 = (j0 < N) ? tg_r[j0] : 0.0f;
        float r1 = (j1 < N) ? tg_r[j1] : 0.0f;
        float d0 = (j0 < N) ? tg_d[j0] : 0.0f;
        float d1 = (j1 < N) ? tg_d[j1] : 0.0f;
        float k0 = (j0 < N) ? tg_k[j0] : 0.0f;
        float k1 = (j1 < N) ? tg_k[j1] : 0.0f;
        float kk0 = (j0 < N) ? tg_kk[j0] : 0.0f;
        float kk1 = (j1 < N) ? tg_kk[j1] : 0.0f;
        float b0 = (j0 < N) ? tg_b[j0] : 0.0f;
        float b1 = (j1 < N) ? tg_b[j1] : 0.0f;

        for (uint m = 0; m < 8; ++m) {
            uint i = sg_id + m * 8;
            if (i >= N) {
                break;
            }
            float sa = simd_sum(-(s0[m] * kk0 + s1[m] * kk1));
            float vi = tg_v[i];
            float nv0 = s0[m] * d0 + sa * b0 + vi * k0;
            float nv1 = s1[m] * d1 + sa * b1 + vi * k1;
            s0[m] = (j0 < N) ? nv0 : 0.0f;
            s1[m] = (j1 < N) ? nv1 : 0.0f;
            float out_i = simd_sum(s0[m] * r0 + s1[m] * r1);
            if (lane == 0) {
                y_out[tok_off + i] = out_i;
            }
        }

        if (int(t) == p.save_row0) {
            for (uint m = 0; m < 8; ++m) {
                uint i = sg_id + m * 8;
                if (i >= N) break;
                uint rb = s_off + i * N;
                if (j0 < N) snap0_wkv[rb + j0] = s0[m];
                if (j1 < N) snap0_wkv[rb + j1] = s1[m];
            }
        }
        if (int(t) == p.save_row1) {
            for (uint m = 0; m < 8; ++m) {
                uint i = sg_id + m * 8;
                if (i >= N) break;
                uint rb = s_off + i * N;
                if (j0 < N) snap1_wkv[rb + j0] = s0[m];
                if (j1 < N) snap1_wkv[rb + j1] = s1[m];
            }
        }
        if (int(t) == p.save_row2) {
            for (uint m = 0; m < 8; ++m) {
                uint i = sg_id + m * 8;
                if (i >= N) break;
                uint rb = s_off + i * N;
                if (j0 < N) snap2_wkv[rb + j0] = s0[m];
                if (j1 < N) snap2_wkv[rb + j1] = s1[m];
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
}

struct TrieStepMeta {
    uint node_row;
    uint parent_slot;
    uint dst_slot;
};

struct WkvTrieParams {
    uint step_offset;
    uint count;
    uint H;
    uint N;
    uint src_base_off; // l * H * N * N for depth == 0, else 0
    uint is_depth0;
    uint write_dst;
};

// Runs all trie nodes at one depth in parallel across (head, node).
// Grid: (H, count, 1), threadgroup: (256, 1, 1) = 8 simdgroups. Supports N <= 64.
kernel void wkv_trie_level(
    device const float* src_wkv [[buffer(0)]],
    device float* dst_wkv [[buffer(1)]],
    device const TrieStepMeta* meta [[buffer(2)]],
    device const float* r_buf [[buffer(3)]],
    device const float* w_log_buf [[buffer(4)]],
    device const float* k_buf [[buffer(5)]],
    device const float* v_buf [[buffer(6)]],
    device const float* kk_buf [[buffer(7)]],
    device const float* a_buf [[buffer(8)]],
    device float* y_out [[buffer(9)]],
    constant WkvTrieParams& p [[buffer(10)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    uint h = tgid.x;
    uint k_idx = tgid.y;
    if (h >= p.H || k_idx >= p.count) {
        return;
    }
    uint N = p.N;
    uint C = p.H * N;
    uint wkv_layer = p.H * N * N;

    TrieStepMeta m_info = meta[p.step_offset + k_idx];
    uint tok_off = m_info.node_row * C + h * N;
    uint src_off = (p.is_depth0 != 0)
        ? (p.src_base_off + h * N * N)
        : (m_info.parent_slot * wkv_layer + h * N * N);
    uint dst_off = m_info.dst_slot * wkv_layer + h * N * N;

    threadgroup float tg_r[64];
    threadgroup float tg_d[64];
    threadgroup float tg_k[64];
    threadgroup float tg_v[64];
    threadgroup float tg_kk[64];
    threadgroup float tg_b[64];

    if (tid < N) {
        float kkv = kk_buf[tok_off + tid];
        tg_r[tid] = r_buf[tok_off + tid];
        tg_d[tid] = exp(w_log_buf[tok_off + tid]);
        tg_k[tid] = k_buf[tok_off + tid];
        tg_v[tid] = v_buf[tok_off + tid];
        tg_kk[tid] = kkv;
        tg_b[tid] = kkv * a_buf[tok_off + tid];
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    uint j0 = lane;
    uint j1 = lane + 32;
    float r0 = (j0 < N) ? tg_r[j0] : 0.0f;
    float r1 = (j1 < N) ? tg_r[j1] : 0.0f;
    float d0 = (j0 < N) ? tg_d[j0] : 0.0f;
    float d1 = (j1 < N) ? tg_d[j1] : 0.0f;
    float k0 = (j0 < N) ? tg_k[j0] : 0.0f;
    float k1 = (j1 < N) ? tg_k[j1] : 0.0f;
    float kk0 = (j0 < N) ? tg_kk[j0] : 0.0f;
    float kk1 = (j1 < N) ? tg_kk[j1] : 0.0f;
    float b0 = (j0 < N) ? tg_b[j0] : 0.0f;
    float b1 = (j1 < N) ? tg_b[j1] : 0.0f;

    for (uint m = 0; m < 8; ++m) {
        uint i = sg_id + m * 8;
        if (i >= N) {
            break;
        }
        uint s_rb = src_off + i * N;
        float sv0 = (j0 < N) ? src_wkv[s_rb + j0] : 0.0f;
        float sv1 = (j1 < N) ? src_wkv[s_rb + j1] : 0.0f;
        float sa = simd_sum(-(sv0 * kk0 + sv1 * kk1));
        float vi = tg_v[i];
        float nv0 = (j0 < N) ? (sv0 * d0 + sa * b0 + vi * k0) : 0.0f;
        float nv1 = (j1 < N) ? (sv1 * d1 + sa * b1 + vi * k1) : 0.0f;
        float out_i = simd_sum(nv0 * r0 + nv1 * r1);
        if (lane == 0) {
            y_out[tok_off + i] = out_i;
        }
        if (p.write_dst != 0) {
            uint d_rb = dst_off + i * N;
            if (j0 < N) dst_wkv[d_rb + j0] = nv0;
            if (j1 < N) dst_wkv[d_rb + j1] = nv1;
        }
    }
}

struct GnBonusGateParams {
    uint B;
    uint H;
    uint N;
    float gn_eps;
};

// Fused GroupNorm(H, C, eps = norm_eps * head_dim) + bonus + * g.
// One simdgroup (32 threads) per (h, b).
kernel void group_norm_bonus_gate(
    device float* y [[buffer(0)]],
    device const float* r [[buffer(1)]],
    device const float* k [[buffer(2)]],
    device const float* v [[buffer(3)]],
    device const float* g [[buffer(4)]],
    device const half* ln_x_w [[buffer(5)]],
    device const half* ln_x_b [[buffer(6)]],
    device const half* r_k [[buffer(7)]],
    constant GnBonusGateParams& p [[buffer(8)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint lane [[thread_index_in_simdgroup]])
{
    uint h = tgid.x;
    uint b = tgid.y;
    if (h >= p.H || b >= p.B) {
        return;
    }
    uint C = p.H * p.N;
    uint off = b * C + h * p.N;
    uint w_off = h * p.N;

    float sum = 0.0f;
    float dot_h = 0.0f;
    for (uint j = lane; j < p.N; j += 32) {
        sum += y[off + j];
        dot_h += r[off + j] * k[off + j] * float(r_k[w_off + j]);
    }
    float mean = simd_sum(sum) / float(p.N);
    dot_h = simd_sum(dot_h);

    float var_sum = 0.0f;
    for (uint j = lane; j < p.N; j += 32) {
        float d = y[off + j] - mean;
        var_sum += d * d;
    }
    float inv_std = rsqrt(simd_sum(var_sum) / float(p.N) + p.gn_eps);

    for (uint j = lane; j < p.N; j += 32) {
        float yn = (y[off + j] - mean) * inv_std * float(ln_x_w[w_off + j]) + float(ln_x_b[w_off + j]);
        y[off + j] = (yn + dot_h * v[off + j]) * g[off + j];
    }
}

kernel void add_inplace(
    device float* dst [[buffer(0)]],
    device const float* src [[buffer(1)]],
    constant uint& total [[buffer(2)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid >= total) {
        return;
    }
    dst[gid] += src[gid];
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
    uint B;
    uint V;
    uint row_base;
    uint query_count;
};

// One threadgroup (256 threads = 8 simdgroups) per trie row b in [0..B-1].
kernel void logits_summary_and_gather(
    device const float* logits [[buffer(0)]],
    device LogitSummary* summaries [[buffer(1)]],
    device const GatherQuery* queries [[buffer(2)]],
    device float* gathered [[buffer(3)]],
    constant SummaryParams& p [[buffer(4)]],
    uint b [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    if (b >= p.B) {
        return;
    }
    device const float* row = logits + (p.row_base + b) * p.V;

    threadgroup float tg_max[8];
    threadgroup uint tg_idx[8];
    threadgroup float tg_sum[8];
    threadgroup float tg_row_max[1];

    float local_max = -1e30f;
    uint local_idx = 0;
    for (uint v = tid; v < p.V; v += 256) {
        float val = row[v];
        if (val > local_max) {
            local_max = val;
            local_idx = v;
        }
    }
    float sg_max = simd_max(local_max);
    uint win_idx = (local_max == sg_max) ? local_idx : 0xFFFFFFFFu;
    uint sg_idx = simd_min(win_idx);
    if (lane == 0) {
        tg_max[sg_id] = sg_max;
        tg_idx[sg_id] = sg_idx;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float best_v = tg_max[0];
        uint best_i = tg_idx[0];
        for (uint k = 1; k < 8; ++k) {
            if (tg_max[k] > best_v || (tg_max[k] == best_v && tg_idx[k] < best_i)) {
                best_v = tg_max[k];
                best_i = tg_idx[k];
            }
        }
        tg_row_max[0] = best_v;
        summaries[b].argmax_id = best_i;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float mx = tg_row_max[0];
    float sum_e = 0.0f;
    for (uint v = tid; v < p.V; v += 256) {
        sum_e += exp(row[v] - mx);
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
        summaries[b].lse = mx + log(tot);
    }

    if (b == 0) {
        for (uint q = tid; q < p.query_count; q += 256) {
            GatherQuery gq = queries[q];
            gathered[gq.out_idx] = logits[(p.row_base + gq.row_b) * p.V + gq.token_id];
        }
    }
}
