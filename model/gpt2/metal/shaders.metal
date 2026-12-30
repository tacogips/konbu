#include <metal_stdlib>
#include <metal_simdgroup_matrix>

using namespace metal;

constant float SQRT_2_OVER_PI = 0.7978845608028654f;

struct EmbedPosParams {
    uint B;
    uint C;
};

kernel void embed_tokens_pos(
    device const uint* tokens [[buffer(0)]],
    device const uint* positions [[buffer(1)]],
    device const half* wte_f16 [[buffer(2)]],
    device const half* wpe_f16 [[buffer(3)]],
    device float* hidden [[buffer(4)]],
    constant EmbedPosParams& p [[buffer(5)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint c = gid.x;
    uint b = gid.y;
    if (c >= p.C || b >= p.B) {
        return;
    }
    uint tid = tokens[b];
    uint pos = positions[b];
    hidden[b * p.C + c] = float(wte_f16[tid * p.C + c]) + float(wpe_f16[pos * p.C + c]);
}

kernel void embed_tokens_pos_q8(
    device const uint* tokens [[buffer(0)]],
    device const uint* positions [[buffer(1)]],
    device const uchar* wte_q8 [[buffer(2)]],
    device const half* wte_scales [[buffer(3)]],
    device const half* wte_biases [[buffer(4)]],
    device const half* wpe_f16 [[buffer(5)]],
    device float* hidden [[buffer(6)]],
    constant EmbedPosParams& p [[buffer(7)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint c = gid.x;
    uint b = gid.y;
    if (c >= p.C || b >= p.B) {
        return;
    }
    uint tid = tokens[b];
    uint pos = positions[b];
    uint n_groups = p.C >> 6;
    uint g_idx = tid * n_groups + (c >> 6);
    float wte_val = fma(float(wte_q8[tid * p.C + c]), float(wte_scales[g_idx]), float(wte_biases[g_idx]));
    hidden[b * p.C + c] = wte_val + float(wpe_f16[pos * p.C + c]);
}

kernel void embed_tokens_pos_q6(
    device const uint* tokens [[buffer(0)]],
    device const uint* positions [[buffer(1)]],
    device const uchar* wte_q6 [[buffer(2)]],
    device const half* wte_scales [[buffer(3)]],
    device const half* wte_biases [[buffer(4)]],
    device const half* wpe_f16 [[buffer(5)]],
    device float* hidden [[buffer(6)]],
    constant EmbedPosParams& p [[buffer(7)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint c = gid.x;
    uint b = gid.y;
    if (c >= p.C || b >= p.B) {
        return;
    }
    uint tid = tokens[b];
    uint pos = positions[b];
    uint n_groups = p.C >> 6;
    uint g_idx = tid * n_groups + (c >> 6);
    uint in_g = c & 63u;
    uint base = g_idx * 48u;
    uint lo = (uint(wte_q6[base + (in_g >> 1)]) >> ((in_g & 1u) * 4u)) & 0xFu;
    uint hi = (uint(wte_q6[base + 32u + (in_g >> 2)]) >> ((in_g & 3u) * 2u)) & 0x3u;
    float wte_val = fma(float(lo | (hi << 4)), float(wte_scales[g_idx]), float(wte_biases[g_idx]));
    hidden[b * p.C + c] = wte_val + float(wpe_f16[pos * p.C + c]);
}

struct LayerNormParams {
    uint row_offset;
    uint B;
    uint C;
    float eps;
};

// One threadgroup (256 threads = 8 simdgroups) per row b.
// Caches up to 1024 elements in registers (4 per thread) for a single global read pass.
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

    if (p.C <= 1024u) {
        float v0 = 0.0f, v1 = 0.0f, v2 = 0.0f, v3 = 0.0f;
        uint i0 = tid;
        uint i1 = tid + 256u;
        uint i2 = tid + 512u;
        uint i3 = tid + 768u;
        float sum = 0.0f;
        if (i0 < p.C) { v0 = xr[i0]; sum += v0; }
        if (i1 < p.C) { v1 = xr[i1]; sum += v1; }
        if (i2 < p.C) { v2 = xr[i2]; sum += v2; }
        if (i3 < p.C) { v3 = xr[i3]; sum += v3; }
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
        if (i0 < p.C) { float d = v0 - mean; var_sum = fma(d, d, var_sum); }
        if (i1 < p.C) { float d = v1 - mean; var_sum = fma(d, d, var_sum); }
        if (i2 < p.C) { float d = v2 - mean; var_sum = fma(d, d, var_sum); }
        if (i3 < p.C) { float d = v3 - mean; var_sum = fma(d, d, var_sum); }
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
            tg_stats[1] = 1.0f / precise::sqrt(tot / float(p.C) + p.eps);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        float inv_std = tg_stats[1];
        if (i0 < p.C) { orow[i0] = fma((v0 - mean) * inv_std, float(weight[i0]), float(bias[i0])); }
        if (i1 < p.C) { orow[i1] = fma((v1 - mean) * inv_std, float(weight[i1]), float(bias[i1])); }
        if (i2 < p.C) { orow[i2] = fma((v2 - mean) * inv_std, float(weight[i2]), float(bias[i2])); }
        if (i3 < p.C) { orow[i3] = fma((v3 - mean) * inv_std, float(weight[i3]), float(bias[i3])); }
        return;
    }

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
        tg_stats[1] = 1.0f / precise::sqrt(tot / float(p.C) + p.eps);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float inv_std = tg_stats[1];
    for (uint i = tid; i < p.C; i += 256) {
        orow[i] = (xr[i] - mean) * inv_std * float(weight[i]) + float(bias[i]);
    }
}

struct LinearParams {
    uint M;
    uint N;
    uint K;
    uint epilogue; // 0 = store, 1 = out += dot + bias, 2 = out = gelu_tanh(dot + bias)
};

static inline void write_linear_epilogue(
    device float* out,
    uint idx,
    float val,
    device const half* ep_bias,
    uint gn,
    uint epilogue)
{
    if (epilogue == 1u) {
        out[idx] += val + float(ep_bias[gn]);
    } else if (epilogue == 2u) {
        float v = val + float(ep_bias[gn]);
        float inner = clamp(SQRT_2_OVER_PI * (v + 0.044715f * v * v * v), -15.0f, 15.0f);
        out[idx] = 0.5f * v * (1.0f + tanh(inner));
    } else {
        out[idx] = val;
    }
}

// Tiled simdgroup_float8x8 narrow GEMM (BM=8, BN=64, BK=16; 5.8 KB smem) reading half weights for M <= 8.
// Matches AMX/simdgroup_float8x8 accumulation order for < 1e-5 CPU/Metal parity.
kernel void linear_simdgroup_m8_f16(
    device const float* x [[buffer(0)]],
    device const half* w [[buffer(1)]],
    device float* out [[buffer(2)]],
    device const half* ep_bias [[buffer(3)]],
    constant LinearParams& p [[buffer(4)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    constexpr uint PAD = 20;
    uint n0 = tgid.x * 64;

    threadgroup float smem[8 * PAD + 64 * PAD];
    threadgroup float* tg_a = smem;
    threadgroup float* tg_b = smem + 8 * PAD;

    simdgroup_float8x8 c0 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c1 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

    uint r_base = tid >> 2;
    uint lk = (tid & 3) * 4;
    bool k_vec4 = ((p.K & 3u) == 0u);

    for (uint k0 = 0; k0 < p.K; k0 += 16) {
        if (r_base < 8u) {
            threadgroup float* a_dst = tg_a + r_base * PAD + lk;
            if (r_base < p.M && k_vec4 && k0 + lk + 4 <= p.K) {
                *(threadgroup float4*)(a_dst) = *(device const float4*)(x + r_base * p.K + k0 + lk);
            } else {
                for (uint t = 0; t < 4; ++t) {
                    uint gk = k0 + lk + t;
                    a_dst[t] = (r_base < p.M && gk < p.K) ? x[r_base * p.K + gk] : 0.0f;
                }
            }
        }

        for (uint step = 0; step < 2; ++step) {
            uint ln = step * 32 + r_base;
            uint gn = n0 + ln;
            threadgroup float* b_dst = tg_b + ln * PAD + lk;
            if (gn < p.N && k_vec4 && k0 + lk + 4 <= p.K) {
                *(threadgroup float4*)(b_dst) = float4(*(device const half4*)(w + gn * p.K + k0 + lk));
            } else {
                for (uint t = 0; t < 4; ++t) {
                    uint gk = k0 + lk + t;
                    b_dst[t] = (gn < p.N && gk < p.K) ? float(w[gn * p.K + gk]) : 0.0f;
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 16; kk += 8) {
            simdgroup_float8x8 ma, mb0, mb1;
            simdgroup_load(ma, tg_a + kk, PAD);
            simdgroup_load(mb0, tg_b + (sg_id * 16 + 0) * PAD + kk, PAD, ulong2(0, 0), true);
            simdgroup_load(mb1, tg_b + (sg_id * 16 + 8) * PAD + kk, PAD, ulong2(0, 0), true);
            simdgroup_multiply_accumulate(c0, ma, mb0, c0);
            simdgroup_multiply_accumulate(c1, ma, mb1, c1);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (p.epilogue == 0u && p.M == 8u && n0 + 64 <= p.N) {
        simdgroup_store(c0, out + (n0 + sg_id * 16 + 0), p.N);
        simdgroup_store(c1, out + (n0 + sg_id * 16 + 8), p.N);
    } else {
        simdgroup_store(c0, smem + (sg_id * 16 + 0), 64);
        simdgroup_store(c1, smem + (sg_id * 16 + 8), 64);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint idx = tid; idx < 512; idx += 128) {
            uint lm = idx >> 6;
            uint ln = idx & 63;
            uint gn = n0 + ln;
            if (lm < p.M && gn < p.N) {
                write_linear_epilogue(out, lm * p.N + gn, smem[idx], ep_bias, gn, p.epilogue);
            }
        }
    }
}

// Tiled simdgroup_float8x8 GEMM (BM=16, BN=64, BK=16; 6.4 KB smem) reading half weights for 9 <= M <= 16.
kernel void linear_simdgroup_m16_f16(
    device const float* x [[buffer(0)]],
    device const half* w [[buffer(1)]],
    device float* out [[buffer(2)]],
    device const half* ep_bias [[buffer(3)]],
    constant LinearParams& p [[buffer(4)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    constexpr uint PAD = 20;
    uint n0 = tgid.x * 64;
    uint m0 = tgid.y * 16;

    threadgroup float smem[16 * PAD + 64 * PAD];
    threadgroup float* tg_a = smem;
    threadgroup float* tg_b = smem + 16 * PAD;

    simdgroup_float8x8 c00 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c01 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c10 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c11 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

    uint r_base = tid >> 2;
    uint lk = (tid & 3) * 4;
    bool k_vec4 = ((p.K & 3u) == 0u);

    for (uint k0 = 0; k0 < p.K; k0 += 16) {
        if (r_base < 16u) {
            uint gm = m0 + r_base;
            threadgroup float* a_dst = tg_a + r_base * PAD + lk;
            if (gm < p.M && k_vec4 && k0 + lk + 4 <= p.K) {
                *(threadgroup float4*)(a_dst) = *(device const float4*)(x + gm * p.K + k0 + lk);
            } else {
                for (uint t = 0; t < 4; ++t) {
                    uint gk = k0 + lk + t;
                    a_dst[t] = (gm < p.M && gk < p.K) ? x[gm * p.K + gk] : 0.0f;
                }
            }
        }

        for (uint step = 0; step < 2; ++step) {
            uint ln = step * 32 + r_base;
            uint gn = n0 + ln;
            threadgroup float* b_dst = tg_b + ln * PAD + lk;
            if (gn < p.N && k_vec4 && k0 + lk + 4 <= p.K) {
                *(threadgroup float4*)(b_dst) = float4(*(device const half4*)(w + gn * p.K + k0 + lk));
            } else {
                for (uint t = 0; t < 4; ++t) {
                    uint gk = k0 + lk + t;
                    b_dst[t] = (gn < p.N && gk < p.K) ? float(w[gn * p.K + gk]) : 0.0f;
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 16; kk += 8) {
            simdgroup_float8x8 ma0, ma1, mb0, mb1;
            simdgroup_load(ma0, tg_a + 0 * PAD + kk, PAD);
            simdgroup_load(ma1, tg_a + 8 * PAD + kk, PAD);
            simdgroup_load(mb0, tg_b + (sg_id * 16 + 0) * PAD + kk, PAD, ulong2(0, 0), true);
            simdgroup_load(mb1, tg_b + (sg_id * 16 + 8) * PAD + kk, PAD, ulong2(0, 0), true);
            simdgroup_multiply_accumulate(c00, ma0, mb0, c00);
            simdgroup_multiply_accumulate(c01, ma0, mb1, c01);
            simdgroup_multiply_accumulate(c10, ma1, mb0, c10);
            simdgroup_multiply_accumulate(c11, ma1, mb1, c11);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (p.epilogue == 0u && m0 + 16 <= p.M && n0 + 64 <= p.N) {
        simdgroup_store(c00, out + (m0 + 0) * p.N + (n0 + sg_id * 16 + 0), p.N);
        simdgroup_store(c01, out + (m0 + 0) * p.N + (n0 + sg_id * 16 + 8), p.N);
        simdgroup_store(c10, out + (m0 + 8) * p.N + (n0 + sg_id * 16 + 0), p.N);
        simdgroup_store(c11, out + (m0 + 8) * p.N + (n0 + sg_id * 16 + 8), p.N);
    } else {
        simdgroup_store(c00, smem + 0 * 64 + (sg_id * 16 + 0), 64);
        simdgroup_store(c01, smem + 0 * 64 + (sg_id * 16 + 8), 64);
        simdgroup_store(c10, smem + 8 * 64 + (sg_id * 16 + 0), 64);
        simdgroup_store(c11, smem + 8 * 64 + (sg_id * 16 + 8), 64);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint idx = tid; idx < 1024; idx += 128) {
            uint lm = idx >> 6;
            uint ln = idx & 63;
            uint gm = m0 + lm;
            uint gn = n0 + ln;
            if (gm < p.M && gn < p.N) {
                write_linear_epilogue(out, gm * p.N + gn, smem[idx], ep_bias, gn, p.epilogue);
            }
        }
    }
}

// Tiled simdgroup_float8x8 GEMM (BM=32, BN=64, BK=16; 8.2 KB smem) reading half weights for 17 <= M <= 32.
kernel void linear_simdgroup_f16(
    device const float* x [[buffer(0)]],
    device const half* w [[buffer(1)]],
    device float* out [[buffer(2)]],
    device const half* ep_bias [[buffer(3)]],
    constant LinearParams& p [[buffer(4)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    constexpr uint PAD = 20;
    uint n0 = tgid.x * 64;
    uint m0 = tgid.y * 32;

    uint sg_m = sg_id >> 1;
    uint sg_n = sg_id & 1;

    threadgroup float smem[2048]; // >= 32*20 + 64*20 = 1920 and == 32*64
    threadgroup float* tg_a = smem;
    threadgroup float* tg_b = smem + 32 * PAD;

    simdgroup_float8x8 c0[4];
    simdgroup_float8x8 c1[4];
    for (uint j = 0; j < 4; ++j) {
        c0[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c1[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    }

    uint r_base = tid >> 2;
    uint lk = (tid & 3) * 4;
    bool k_vec4 = ((p.K & 3u) == 0u);

    for (uint k0 = 0; k0 < p.K; k0 += 16) {
        uint gm = m0 + r_base;
        threadgroup float* a_dst = tg_a + r_base * PAD + lk;
        if (gm < p.M && k_vec4 && k0 + lk + 4 <= p.K) {
            *(threadgroup float4*)(a_dst) = *(device const float4*)(x + gm * p.K + k0 + lk);
        } else {
            for (uint t = 0; t < 4; ++t) {
                uint gk = k0 + lk + t;
                a_dst[t] = (gm < p.M && gk < p.K) ? x[gm * p.K + gk] : 0.0f;
            }
        }

        for (uint step = 0; step < 2; ++step) {
            uint ln = step * 32 + r_base;
            uint gn = n0 + ln;
            threadgroup float* b_dst = tg_b + ln * PAD + lk;
            if (gn < p.N && k_vec4 && k0 + lk + 4 <= p.K) {
                *(threadgroup float4*)(b_dst) = float4(*(device const half4*)(w + gn * p.K + k0 + lk));
            } else {
                for (uint t = 0; t < 4; ++t) {
                    uint gk = k0 + lk + t;
                    b_dst[t] = (gn < p.N && gk < p.K) ? float(w[gn * p.K + gk]) : 0.0f;
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 16; kk += 8) {
            simdgroup_float8x8 ma0, ma1;
            simdgroup_load(ma0, tg_a + (sg_m * 16 + 0) * PAD + kk, PAD);
            simdgroup_load(ma1, tg_a + (sg_m * 16 + 8) * PAD + kk, PAD);
            for (uint j = 0; j < 4; ++j) {
                simdgroup_float8x8 mb;
                simdgroup_load(mb, tg_b + (sg_n * 32 + j * 8) * PAD + kk, PAD, ulong2(0, 0), true);
                simdgroup_multiply_accumulate(c0[j], ma0, mb, c0[j]);
                simdgroup_multiply_accumulate(c1[j], ma1, mb, c1[j]);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (p.epilogue == 0u && m0 + 32 <= p.M && n0 + 64 <= p.N) {
        for (uint j = 0; j < 4; ++j) {
            simdgroup_store(c0[j], out + (m0 + sg_m * 16 + 0) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c1[j], out + (m0 + sg_m * 16 + 8) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
        }
    } else {
        for (uint j = 0; j < 4; ++j) {
            simdgroup_store(c0[j], smem + (sg_m * 16 + 0) * 64 + (sg_n * 32 + j * 8), 64);
            simdgroup_store(c1[j], smem + (sg_m * 16 + 8) * 64 + (sg_n * 32 + j * 8), 64);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint idx = tid; idx < 2048; idx += 128) {
            uint lm = idx >> 6;
            uint ln = idx & 63;
            uint gm = m0 + lm;
            uint gn = n0 + ln;
            if (gm < p.M && gn < p.N) {
                write_linear_epilogue(out, gm * p.N + gn, smem[idx], ep_bias, gn, p.epilogue);
            }
        }
    }
}

// Tiled simdgroup_float8x8 GEMM (BM=64, BN=64, BK=16; 10.2 KB smem) reading half weights for M > 32.
kernel void linear_simdgroup_m64_f16(
    device const float* x [[buffer(0)]],
    device const half* w [[buffer(1)]],
    device float* out [[buffer(2)]],
    device const half* ep_bias [[buffer(3)]],
    constant LinearParams& p [[buffer(4)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    constexpr uint PAD = 20;
    uint n0 = tgid.x * 64;
    uint m0 = tgid.y * 64;

    uint sg_m = sg_id >> 1;
    uint sg_n = sg_id & 1;

    threadgroup float smem[64 * PAD + 64 * PAD];
    threadgroup float* tg_a = smem;
    threadgroup float* tg_b = smem + 64 * PAD;

    simdgroup_float8x8 c0[4], c1[4], c2[4], c3[4];
    for (uint j = 0; j < 4; ++j) {
        c0[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c1[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c2[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c3[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    }

    uint r_base = tid >> 2;
    uint lk = (tid & 3) * 4;
    bool k_vec4 = ((p.K & 3u) == 0u);

    for (uint k0 = 0; k0 < p.K; k0 += 16) {
        for (uint step = 0; step < 2; ++step) {
            uint lm = step * 32 + r_base;
            uint gm = m0 + lm;
            threadgroup float* a_dst = tg_a + lm * PAD + lk;
            if (gm < p.M && k_vec4 && k0 + lk + 4 <= p.K) {
                *(threadgroup float4*)(a_dst) = *(device const float4*)(x + gm * p.K + k0 + lk);
            } else {
                for (uint t = 0; t < 4; ++t) {
                    uint gk = k0 + lk + t;
                    a_dst[t] = (gm < p.M && gk < p.K) ? x[gm * p.K + gk] : 0.0f;
                }
            }
        }

        for (uint step = 0; step < 2; ++step) {
            uint ln = step * 32 + r_base;
            uint gn = n0 + ln;
            threadgroup float* b_dst = tg_b + ln * PAD + lk;
            if (gn < p.N && k_vec4 && k0 + lk + 4 <= p.K) {
                *(threadgroup float4*)(b_dst) = float4(*(device const half4*)(w + gn * p.K + k0 + lk));
            } else {
                for (uint t = 0; t < 4; ++t) {
                    uint gk = k0 + lk + t;
                    b_dst[t] = (gn < p.N && gk < p.K) ? float(w[gn * p.K + gk]) : 0.0f;
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 16; kk += 8) {
            simdgroup_float8x8 ma0, ma1, ma2, ma3;
            simdgroup_load(ma0, tg_a + (sg_m * 32 + 0) * PAD + kk, PAD);
            simdgroup_load(ma1, tg_a + (sg_m * 32 + 8) * PAD + kk, PAD);
            simdgroup_load(ma2, tg_a + (sg_m * 32 + 16) * PAD + kk, PAD);
            simdgroup_load(ma3, tg_a + (sg_m * 32 + 24) * PAD + kk, PAD);
            for (uint j = 0; j < 4; ++j) {
                simdgroup_float8x8 mb;
                simdgroup_load(mb, tg_b + (sg_n * 32 + j * 8) * PAD + kk, PAD, ulong2(0, 0), true);
                simdgroup_multiply_accumulate(c0[j], ma0, mb, c0[j]);
                simdgroup_multiply_accumulate(c1[j], ma1, mb, c1[j]);
                simdgroup_multiply_accumulate(c2[j], ma2, mb, c2[j]);
                simdgroup_multiply_accumulate(c3[j], ma3, mb, c3[j]);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (p.epilogue == 0u && m0 + 64 <= p.M && n0 + 64 <= p.N) {
        for (uint j = 0; j < 4; ++j) {
            simdgroup_store(c0[j], out + (m0 + sg_m * 32 + 0) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c1[j], out + (m0 + sg_m * 32 + 8) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c2[j], out + (m0 + sg_m * 32 + 16) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c3[j], out + (m0 + sg_m * 32 + 24) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
        }
    } else {
        for (uint half_idx = 0; half_idx < 2; ++half_idx) {
            if (sg_m == half_idx) {
                for (uint j = 0; j < 4; ++j) {
                    simdgroup_store(c0[j], smem + 0 * 64 + (sg_n * 32 + j * 8), 64);
                    simdgroup_store(c1[j], smem + 8 * 64 + (sg_n * 32 + j * 8), 64);
                    simdgroup_store(c2[j], smem + 16 * 64 + (sg_n * 32 + j * 8), 64);
                    simdgroup_store(c3[j], smem + 24 * 64 + (sg_n * 32 + j * 8), 64);
                }
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            uint m_base = m0 + half_idx * 32;
            for (uint idx = tid; idx < 2048; idx += 128) {
                uint lm = idx >> 6;
                uint ln = idx & 63;
                uint gm = m_base + lm;
                uint gn = n0 + ln;
                if (gm < p.M && gn < p.N) {
                    write_linear_epilogue(out, gm * p.N + gn, smem[idx], ep_bias, gn, p.epilogue);
                }
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
    }
}

// Barrier-free direct SIMD-group narrow GEMM for M <= 8 reading Q8_G64 weights [N, K] (K % 64 == 0).
// 4 simdgroups per threadgroup, 2 output rows per simdgroup (8 rows/TG).
kernel void linear_simdgroup_m8_q8(
    device const float* x [[buffer(0)]],
    device const uchar* w_q8 [[buffer(1)]],
    device const half* scales [[buffer(2)]],
    device const half* biases [[buffer(3)]],
    device float* out [[buffer(4)]],
    device const half* ep_bias [[buffer(5)]],
    constant LinearParams& p [[buffer(6)]],
    uint tgid [[threadgroup_position_in_grid]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    uint gn0 = tgid * 8 + sg_id * 2;
    if (gn0 >= p.N) {
        return;
    }
    uint gn1 = gn0 + 1;
    bool has1 = (gn1 < p.N);
    uint n_groups = p.K >> 6;

    float a0_0 = 0.0f, a0_1 = 0.0f, a0_2 = 0.0f, a0_3 = 0.0f;
    float a0_4 = 0.0f, a0_5 = 0.0f, a0_6 = 0.0f, a0_7 = 0.0f;
    float a1_0 = 0.0f, a1_1 = 0.0f, a1_2 = 0.0f, a1_3 = 0.0f;
    float a1_4 = 0.0f, a1_5 = 0.0f, a1_6 = 0.0f, a1_7 = 0.0f;

    device const uchar* w0_row = w_q8 + gn0 * p.K;
    device const uchar* w1_row = has1 ? (w_q8 + gn1 * p.K) : w0_row;
    device const half* s0_row = scales + gn0 * n_groups;
    device const half* b0_row = biases + gn0 * n_groups;
    device const half* s1_row = has1 ? (scales + gn1 * n_groups) : s0_row;
    device const half* b1_row = has1 ? (biases + gn1 * n_groups) : b0_row;

    uint k0 = 0;
    for (; k0 + 128 <= p.K; k0 += 128) {
        uint kl = k0 + lane * 4;
        uint g = kl >> 6;
        float s0 = float(s0_row[g]);
        float b0 = float(b0_row[g]);
        uchar4 w0 = *(device const uchar4*)(w0_row + kl);
        float4 fw0 = fma(float4(w0), s0, b0);
        float4 fw1 = float4(0.0f);
        if (has1) {
            float s1 = float(s1_row[g]);
            float b1 = float(b1_row[g]);
            uchar4 w1 = *(device const uchar4*)(w1_row + kl);
            fw1 = fma(float4(w1), s1, b1);
        }
        #define Q8_ACC4(IDX, A0, A1) \
            if (IDX < p.M) { \
                float4 xv = *(device const float4*)(x + IDX * p.K + kl); \
                A0 = fma(xv.w, fw0.w, fma(xv.z, fw0.z, fma(xv.y, fw0.y, fma(xv.x, fw0.x, A0)))); \
                if (has1) A1 = fma(xv.w, fw1.w, fma(xv.z, fw1.z, fma(xv.y, fw1.y, fma(xv.x, fw1.x, A1)))); \
            }
        Q8_ACC4(0u, a0_0, a1_0)
        Q8_ACC4(1u, a0_1, a1_1)
        Q8_ACC4(2u, a0_2, a1_2)
        Q8_ACC4(3u, a0_3, a1_3)
        Q8_ACC4(4u, a0_4, a1_4)
        Q8_ACC4(5u, a0_5, a1_5)
        Q8_ACC4(6u, a0_6, a1_6)
        Q8_ACC4(7u, a0_7, a1_7)
        #undef Q8_ACC4
    }

    if (k0 < p.K) {
        uint kl = k0 + lane * 2;
        uint g = k0 >> 6;
        float s0 = float(s0_row[g]);
        float b0 = float(b0_row[g]);
        uchar2 w0 = *(device const uchar2*)(w0_row + kl);
        float2 fw0 = fma(float2(w0), s0, b0);
        float2 fw1 = float2(0.0f);
        if (has1) {
            float s1 = float(s1_row[g]);
            float b1 = float(b1_row[g]);
            uchar2 w1 = *(device const uchar2*)(w1_row + kl);
            fw1 = fma(float2(w1), s1, b1);
        }
        #define Q8_ACC2(IDX, A0, A1) \
            if (IDX < p.M) { \
                float2 xv = *(device const float2*)(x + IDX * p.K + kl); \
                A0 = fma(xv.y, fw0.y, fma(xv.x, fw0.x, A0)); \
                if (has1) A1 = fma(xv.y, fw1.y, fma(xv.x, fw1.x, A1)); \
            }
        Q8_ACC2(0u, a0_0, a1_0)
        Q8_ACC2(1u, a0_1, a1_1)
        Q8_ACC2(2u, a0_2, a1_2)
        Q8_ACC2(3u, a0_3, a1_3)
        Q8_ACC2(4u, a0_4, a1_4)
        Q8_ACC2(5u, a0_5, a1_5)
        Q8_ACC2(6u, a0_6, a1_6)
        Q8_ACC2(7u, a0_7, a1_7)
        #undef Q8_ACC2
    }

    #define Q8_OUT(IDX, A0, A1) \
        if (IDX < p.M) { \
            float r0 = simd_sum(A0); \
            if (lane == 0) write_linear_epilogue(out, IDX * p.N + gn0, r0, ep_bias, gn0, p.epilogue); \
            if (has1) { \
                float r1 = simd_sum(A1); \
                if (lane == 0) write_linear_epilogue(out, IDX * p.N + gn1, r1, ep_bias, gn1, p.epilogue); \
            } \
        }
    Q8_OUT(0u, a0_0, a1_0)
    Q8_OUT(1u, a0_1, a1_1)
    Q8_OUT(2u, a0_2, a1_2)
    Q8_OUT(3u, a0_3, a1_3)
    Q8_OUT(4u, a0_4, a1_4)
    Q8_OUT(5u, a0_5, a1_5)
    Q8_OUT(6u, a0_6, a1_6)
    Q8_OUT(7u, a0_7, a1_7)
    #undef Q8_OUT
}

// Tiled simdgroup_float8x8 GEMM (BM=16, BN=64, BK=16; 6.4 KB smem) reading Q8_G64 weights for 9 <= M <= 16.
kernel void linear_simdgroup_m16_q8(
    device const float* x [[buffer(0)]],
    device const uchar* w_q8 [[buffer(1)]],
    device const half* scales [[buffer(2)]],
    device const half* biases [[buffer(3)]],
    device float* out [[buffer(4)]],
    device const half* ep_bias [[buffer(5)]],
    constant LinearParams& p [[buffer(6)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    constexpr uint PAD = 20;
    uint n0 = tgid.x * 64;
    uint m0 = tgid.y * 16;
    uint n_groups = p.K >> 6;

    threadgroup float smem[16 * PAD + 64 * PAD];
    threadgroup float* tg_a = smem;
    threadgroup float* tg_b = smem + 16 * PAD;

    simdgroup_float8x8 c00 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c01 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c10 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c11 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

    uint r_base = tid >> 2;
    uint lk = (tid & 3) * 4;

    for (uint k0 = 0; k0 < p.K; k0 += 16) {
        uint g = k0 >> 6;
        if (r_base < 16u) {
            uint gm = m0 + r_base;
            threadgroup float* a_dst = tg_a + r_base * PAD + lk;
            if (gm < p.M) {
                *(threadgroup float4*)(a_dst) = *(device const float4*)(x + gm * p.K + k0 + lk);
            } else {
                *(threadgroup float4*)(a_dst) = float4(0.0f);
            }
        }

        for (uint step = 0; step < 2; ++step) {
            uint ln = step * 32 + r_base;
            uint gn = n0 + ln;
            threadgroup float* b_dst = tg_b + ln * PAD + lk;
            if (gn < p.N) {
                uint g_idx = gn * n_groups + g;
                float sc = float(scales[g_idx]);
                float bi = float(biases[g_idx]);
                *(threadgroup float4*)(b_dst) = fma(float4(*(device const uchar4*)(w_q8 + gn * p.K + k0 + lk)), sc, bi);
            } else {
                *(threadgroup float4*)(b_dst) = float4(0.0f);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 16; kk += 8) {
            simdgroup_float8x8 ma0, ma1, mb0, mb1;
            simdgroup_load(ma0, tg_a + 0 * PAD + kk, PAD);
            simdgroup_load(ma1, tg_a + 8 * PAD + kk, PAD);
            simdgroup_load(mb0, tg_b + (sg_id * 16 + 0) * PAD + kk, PAD, ulong2(0, 0), true);
            simdgroup_load(mb1, tg_b + (sg_id * 16 + 8) * PAD + kk, PAD, ulong2(0, 0), true);
            simdgroup_multiply_accumulate(c00, ma0, mb0, c00);
            simdgroup_multiply_accumulate(c01, ma0, mb1, c01);
            simdgroup_multiply_accumulate(c10, ma1, mb0, c10);
            simdgroup_multiply_accumulate(c11, ma1, mb1, c11);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (p.epilogue == 0u && m0 + 16 <= p.M && n0 + 64 <= p.N) {
        simdgroup_store(c00, out + (m0 + 0) * p.N + (n0 + sg_id * 16 + 0), p.N);
        simdgroup_store(c01, out + (m0 + 0) * p.N + (n0 + sg_id * 16 + 8), p.N);
        simdgroup_store(c10, out + (m0 + 8) * p.N + (n0 + sg_id * 16 + 0), p.N);
        simdgroup_store(c11, out + (m0 + 8) * p.N + (n0 + sg_id * 16 + 8), p.N);
    } else {
        simdgroup_store(c00, smem + 0 * 64 + (sg_id * 16 + 0), 64);
        simdgroup_store(c01, smem + 0 * 64 + (sg_id * 16 + 8), 64);
        simdgroup_store(c10, smem + 8 * 64 + (sg_id * 16 + 0), 64);
        simdgroup_store(c11, smem + 8 * 64 + (sg_id * 16 + 8), 64);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint idx = tid; idx < 1024; idx += 128) {
            uint lm = idx >> 6;
            uint ln = idx & 63;
            uint gm = m0 + lm;
            uint gn = n0 + ln;
            if (gm < p.M && gn < p.N) {
                write_linear_epilogue(out, gm * p.N + gn, smem[idx], ep_bias, gn, p.epilogue);
            }
        }
    }
}

// Tiled simdgroup_float8x8 GEMM (BM=32, BN=64, BK=16; 8.2 KB smem) reading Q8_G64 weights for 17 <= M <= 32.
kernel void linear_simdgroup_q8(
    device const float* x [[buffer(0)]],
    device const uchar* w_q8 [[buffer(1)]],
    device const half* scales [[buffer(2)]],
    device const half* biases [[buffer(3)]],
    device float* out [[buffer(4)]],
    device const half* ep_bias [[buffer(5)]],
    constant LinearParams& p [[buffer(6)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    constexpr uint PAD = 20;
    uint n0 = tgid.x * 64;
    uint m0 = tgid.y * 32;
    uint n_groups = p.K >> 6;

    uint sg_m = sg_id >> 1;
    uint sg_n = sg_id & 1;

    threadgroup float smem[2048]; // >= 32*20 + 64*20 = 1920 and == 32*64
    threadgroup float* tg_a = smem;
    threadgroup float* tg_b = smem + 32 * PAD;

    simdgroup_float8x8 c0[4];
    simdgroup_float8x8 c1[4];
    for (uint j = 0; j < 4; ++j) {
        c0[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c1[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    }

    uint r_base = tid >> 2;
    uint lk = (tid & 3) * 4;

    for (uint k0 = 0; k0 < p.K; k0 += 16) {
        uint g = k0 >> 6;
        uint gm = m0 + r_base;
        threadgroup float* a_dst = tg_a + r_base * PAD + lk;
        if (gm < p.M) {
            *(threadgroup float4*)(a_dst) = *(device const float4*)(x + gm * p.K + k0 + lk);
        } else {
            *(threadgroup float4*)(a_dst) = float4(0.0f);
        }

        for (uint step = 0; step < 2; ++step) {
            uint ln = step * 32 + r_base;
            uint gn = n0 + ln;
            threadgroup float* b_dst = tg_b + ln * PAD + lk;
            if (gn < p.N) {
                uint g_idx = gn * n_groups + g;
                float sc = float(scales[g_idx]);
                float bi = float(biases[g_idx]);
                *(threadgroup float4*)(b_dst) = fma(float4(*(device const uchar4*)(w_q8 + gn * p.K + k0 + lk)), sc, bi);
            } else {
                *(threadgroup float4*)(b_dst) = float4(0.0f);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 16; kk += 8) {
            simdgroup_float8x8 ma0, ma1;
            simdgroup_load(ma0, tg_a + (sg_m * 16 + 0) * PAD + kk, PAD);
            simdgroup_load(ma1, tg_a + (sg_m * 16 + 8) * PAD + kk, PAD);
            for (uint j = 0; j < 4; ++j) {
                simdgroup_float8x8 mb;
                simdgroup_load(mb, tg_b + (sg_n * 32 + j * 8) * PAD + kk, PAD, ulong2(0, 0), true);
                simdgroup_multiply_accumulate(c0[j], ma0, mb, c0[j]);
                simdgroup_multiply_accumulate(c1[j], ma1, mb, c1[j]);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (p.epilogue == 0u && m0 + 32 <= p.M && n0 + 64 <= p.N) {
        for (uint j = 0; j < 4; ++j) {
            simdgroup_store(c0[j], out + (m0 + sg_m * 16 + 0) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c1[j], out + (m0 + sg_m * 16 + 8) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
        }
    } else {
        for (uint j = 0; j < 4; ++j) {
            simdgroup_store(c0[j], smem + (sg_m * 16 + 0) * 64 + (sg_n * 32 + j * 8), 64);
            simdgroup_store(c1[j], smem + (sg_m * 16 + 8) * 64 + (sg_n * 32 + j * 8), 64);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint idx = tid; idx < 2048; idx += 128) {
            uint lm = idx >> 6;
            uint ln = idx & 63;
            uint gm = m0 + lm;
            uint gn = n0 + ln;
            if (gm < p.M && gn < p.N) {
                write_linear_epilogue(out, gm * p.N + gn, smem[idx], ep_bias, gn, p.epilogue);
            }
        }
    }
}

// Tiled simdgroup_float8x8 GEMM (BM=64, BN=64, BK=16; 10.2 KB smem) reading Q8_G64 weights for M > 32.
kernel void linear_simdgroup_m64_q8(
    device const float* x [[buffer(0)]],
    device const uchar* w_q8 [[buffer(1)]],
    device const half* scales [[buffer(2)]],
    device const half* biases [[buffer(3)]],
    device float* out [[buffer(4)]],
    device const half* ep_bias [[buffer(5)]],
    constant LinearParams& p [[buffer(6)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    constexpr uint PAD = 20;
    uint n0 = tgid.x * 64;
    uint m0 = tgid.y * 64;
    uint n_groups = p.K >> 6;

    uint sg_m = sg_id >> 1;
    uint sg_n = sg_id & 1;

    threadgroup float smem[64 * PAD + 64 * PAD];
    threadgroup float* tg_a = smem;
    threadgroup float* tg_b = smem + 64 * PAD;

    simdgroup_float8x8 c0[4], c1[4], c2[4], c3[4];
    for (uint j = 0; j < 4; ++j) {
        c0[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c1[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c2[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c3[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    }

    uint r_base = tid >> 2;
    uint lk = (tid & 3) * 4;

    for (uint k0 = 0; k0 < p.K; k0 += 16) {
        uint g = k0 >> 6;
        for (uint step = 0; step < 2; ++step) {
            uint lm = step * 32 + r_base;
            uint gm = m0 + lm;
            threadgroup float* a_dst = tg_a + lm * PAD + lk;
            if (gm < p.M) {
                *(threadgroup float4*)(a_dst) = *(device const float4*)(x + gm * p.K + k0 + lk);
            } else {
                *(threadgroup float4*)(a_dst) = float4(0.0f);
            }
        }

        for (uint step = 0; step < 2; ++step) {
            uint ln = step * 32 + r_base;
            uint gn = n0 + ln;
            threadgroup float* b_dst = tg_b + ln * PAD + lk;
            if (gn < p.N) {
                uint g_idx = gn * n_groups + g;
                float sc = float(scales[g_idx]);
                float bi = float(biases[g_idx]);
                *(threadgroup float4*)(b_dst) = fma(float4(*(device const uchar4*)(w_q8 + gn * p.K + k0 + lk)), sc, bi);
            } else {
                *(threadgroup float4*)(b_dst) = float4(0.0f);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 16; kk += 8) {
            simdgroup_float8x8 ma0, ma1, ma2, ma3;
            simdgroup_load(ma0, tg_a + (sg_m * 32 + 0) * PAD + kk, PAD);
            simdgroup_load(ma1, tg_a + (sg_m * 32 + 8) * PAD + kk, PAD);
            simdgroup_load(ma2, tg_a + (sg_m * 32 + 16) * PAD + kk, PAD);
            simdgroup_load(ma3, tg_a + (sg_m * 32 + 24) * PAD + kk, PAD);
            for (uint j = 0; j < 4; ++j) {
                simdgroup_float8x8 mb;
                simdgroup_load(mb, tg_b + (sg_n * 32 + j * 8) * PAD + kk, PAD, ulong2(0, 0), true);
                simdgroup_multiply_accumulate(c0[j], ma0, mb, c0[j]);
                simdgroup_multiply_accumulate(c1[j], ma1, mb, c1[j]);
                simdgroup_multiply_accumulate(c2[j], ma2, mb, c2[j]);
                simdgroup_multiply_accumulate(c3[j], ma3, mb, c3[j]);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (p.epilogue == 0u && m0 + 64 <= p.M && n0 + 64 <= p.N) {
        for (uint j = 0; j < 4; ++j) {
            simdgroup_store(c0[j], out + (m0 + sg_m * 32 + 0) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c1[j], out + (m0 + sg_m * 32 + 8) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c2[j], out + (m0 + sg_m * 32 + 16) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c3[j], out + (m0 + sg_m * 32 + 24) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
        }
    } else {
        for (uint half_idx = 0; half_idx < 2; ++half_idx) {
            if (sg_m == half_idx) {
                for (uint j = 0; j < 4; ++j) {
                    simdgroup_store(c0[j], smem + 0 * 64 + (sg_n * 32 + j * 8), 64);
                    simdgroup_store(c1[j], smem + 8 * 64 + (sg_n * 32 + j * 8), 64);
                    simdgroup_store(c2[j], smem + 16 * 64 + (sg_n * 32 + j * 8), 64);
                    simdgroup_store(c3[j], smem + 24 * 64 + (sg_n * 32 + j * 8), 64);
                }
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            uint m_base = m0 + half_idx * 32;
            for (uint idx = tid; idx < 2048; idx += 128) {
                uint lm = idx >> 6;
                uint ln = idx & 63;
                uint gm = m_base + lm;
                uint gn = n0 + ln;
                if (gm < p.M && gn < p.N) {
                    write_linear_epilogue(out, gm * p.N + gn, smem[idx], ep_bias, gn, p.epilogue);
                }
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
    }
}

// Unpack 4 consecutive Q6_G64 weights at offset `in_g` (multiple of 4 in 0..60) inside group `g_idx`.
// Group layout (48 bytes, 16-byte aligned): ql[32] (low 4 bits, 2/byte) + qh[16] (high 2 bits, 4/byte).
static inline float4 unpack_q6_4(
    device const uchar* w_q6,
    uint g_idx,
    uint in_g,
    float sc,
    float bi)
{
    uint base = g_idx * 48u;
    ushort lo2 = *(device const ushort*)(w_q6 + base + (in_g >> 1));
    uchar hi1 = w_q6[base + 32u + (in_g >> 2)];
    uint q0 = (uint(lo2) & 0xFu) | ((uint(hi1) & 0x3u) << 4);
    uint q1 = ((uint(lo2) >> 4) & 0xFu) | (((uint(hi1) >> 2) & 0x3u) << 4);
    uint q2 = ((uint(lo2) >> 8) & 0xFu) | (((uint(hi1) >> 4) & 0x3u) << 4);
    uint q3 = ((uint(lo2) >> 12) & 0xFu) | (((uint(hi1) >> 6) & 0x3u) << 4);
    return fma(float4(float(q0), float(q1), float(q2), float(q3)), sc, bi);
}

// Unpack 2 consecutive Q6_G64 weights at even offset `in_g` (0, 2, ..., 62) inside group `g_idx`.
static inline float2 unpack_q6_2(
    device const uchar* w_q6,
    uint g_idx,
    uint in_g,
    float sc,
    float bi)
{
    uint base = g_idx * 48u;
    uchar lo1 = w_q6[base + (in_g >> 1)];
    uchar hi1 = w_q6[base + 32u + (in_g >> 2)];
    uint hshift = (in_g & 2u) * 2u; // 0 for in_g%4==0, 4 for in_g%4==2
    uint q0 = (uint(lo1) & 0xFu) | (((uint(hi1) >> hshift) & 0x3u) << 4);
    uint q1 = ((uint(lo1) >> 4) & 0xFu) | (((uint(hi1) >> (hshift + 2u)) & 0x3u) << 4);
    return fma(float2(float(q0), float(q1)), sc, bi);
}

// Barrier-free direct SIMD-group narrow GEMM for M <= 8 reading Q6_G64 weights [N, K] (K % 64 == 0).
// 4 simdgroups per threadgroup, 2 output rows per simdgroup (8 rows/TG).
kernel void linear_simdgroup_m8_q6(
    device const float* x [[buffer(0)]],
    device const uchar* w_q6 [[buffer(1)]],
    device const half* scales [[buffer(2)]],
    device const half* biases [[buffer(3)]],
    device float* out [[buffer(4)]],
    device const half* ep_bias [[buffer(5)]],
    constant LinearParams& p [[buffer(6)]],
    uint tgid [[threadgroup_position_in_grid]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    uint gn0 = tgid * 8 + sg_id * 2;
    if (gn0 >= p.N) {
        return;
    }
    uint gn1 = gn0 + 1;
    bool has1 = (gn1 < p.N);
    uint n_groups = p.K >> 6;

    float a0_0 = 0.0f, a0_1 = 0.0f, a0_2 = 0.0f, a0_3 = 0.0f;
    float a0_4 = 0.0f, a0_5 = 0.0f, a0_6 = 0.0f, a0_7 = 0.0f;
    float a1_0 = 0.0f, a1_1 = 0.0f, a1_2 = 0.0f, a1_3 = 0.0f;
    float a1_4 = 0.0f, a1_5 = 0.0f, a1_6 = 0.0f, a1_7 = 0.0f;

    uint g0_base = gn0 * n_groups;
    uint g1_base = has1 ? (gn1 * n_groups) : g0_base;
    device const half* s0_row = scales + g0_base;
    device const half* b0_row = biases + g0_base;
    device const half* s1_row = scales + g1_base;
    device const half* b1_row = biases + g1_base;

    uint k0 = 0;
    for (; k0 + 128 <= p.K; k0 += 128) {
        uint kl = k0 + lane * 4;
        uint g = kl >> 6;
        uint in_g = kl & 63u;
        float s0 = float(s0_row[g]);
        float b0 = float(b0_row[g]);
        float4 fw0 = unpack_q6_4(w_q6, g0_base + g, in_g, s0, b0);
        float4 fw1 = float4(0.0f);
        if (has1) {
            float s1 = float(s1_row[g]);
            float b1 = float(b1_row[g]);
            fw1 = unpack_q6_4(w_q6, g1_base + g, in_g, s1, b1);
        }
        #define Q6_ACC4(IDX, A0, A1) \
            if (IDX < p.M) { \
                float4 xv = *(device const float4*)(x + IDX * p.K + kl); \
                A0 = fma(xv.w, fw0.w, fma(xv.z, fw0.z, fma(xv.y, fw0.y, fma(xv.x, fw0.x, A0)))); \
                if (has1) A1 = fma(xv.w, fw1.w, fma(xv.z, fw1.z, fma(xv.y, fw1.y, fma(xv.x, fw1.x, A1)))); \
            }
        Q6_ACC4(0u, a0_0, a1_0)
        Q6_ACC4(1u, a0_1, a1_1)
        Q6_ACC4(2u, a0_2, a1_2)
        Q6_ACC4(3u, a0_3, a1_3)
        Q6_ACC4(4u, a0_4, a1_4)
        Q6_ACC4(5u, a0_5, a1_5)
        Q6_ACC4(6u, a0_6, a1_6)
        Q6_ACC4(7u, a0_7, a1_7)
        #undef Q6_ACC4
    }

    if (k0 < p.K) {
        uint in_g = lane * 2;
        uint kl = k0 + in_g;
        uint g = k0 >> 6;
        float s0 = float(s0_row[g]);
        float b0 = float(b0_row[g]);
        float2 fw0 = unpack_q6_2(w_q6, g0_base + g, in_g, s0, b0);
        float2 fw1 = float2(0.0f);
        if (has1) {
            float s1 = float(s1_row[g]);
            float b1 = float(b1_row[g]);
            fw1 = unpack_q6_2(w_q6, g1_base + g, in_g, s1, b1);
        }
        #define Q6_ACC2(IDX, A0, A1) \
            if (IDX < p.M) { \
                float2 xv = *(device const float2*)(x + IDX * p.K + kl); \
                A0 = fma(xv.y, fw0.y, fma(xv.x, fw0.x, A0)); \
                if (has1) A1 = fma(xv.y, fw1.y, fma(xv.x, fw1.x, A1)); \
            }
        Q6_ACC2(0u, a0_0, a1_0)
        Q6_ACC2(1u, a0_1, a1_1)
        Q6_ACC2(2u, a0_2, a1_2)
        Q6_ACC2(3u, a0_3, a1_3)
        Q6_ACC2(4u, a0_4, a1_4)
        Q6_ACC2(5u, a0_5, a1_5)
        Q6_ACC2(6u, a0_6, a1_6)
        Q6_ACC2(7u, a0_7, a1_7)
        #undef Q6_ACC2
    }

    #define Q6_OUT(IDX, A0, A1) \
        if (IDX < p.M) { \
            float r0 = simd_sum(A0); \
            if (lane == 0) write_linear_epilogue(out, IDX * p.N + gn0, r0, ep_bias, gn0, p.epilogue); \
            if (has1) { \
                float r1 = simd_sum(A1); \
                if (lane == 0) write_linear_epilogue(out, IDX * p.N + gn1, r1, ep_bias, gn1, p.epilogue); \
            } \
        }
    Q6_OUT(0u, a0_0, a1_0)
    Q6_OUT(1u, a0_1, a1_1)
    Q6_OUT(2u, a0_2, a1_2)
    Q6_OUT(3u, a0_3, a1_3)
    Q6_OUT(4u, a0_4, a1_4)
    Q6_OUT(5u, a0_5, a1_5)
    Q6_OUT(6u, a0_6, a1_6)
    Q6_OUT(7u, a0_7, a1_7)
    #undef Q6_OUT
}

// Tiled simdgroup_float8x8 GEMM (BM=16, BN=64, BK=16; 6.4 KB smem) reading Q6_G64 weights for 9 <= M <= 16.
kernel void linear_simdgroup_m16_q6(
    device const float* x [[buffer(0)]],
    device const uchar* w_q6 [[buffer(1)]],
    device const half* scales [[buffer(2)]],
    device const half* biases [[buffer(3)]],
    device float* out [[buffer(4)]],
    device const half* ep_bias [[buffer(5)]],
    constant LinearParams& p [[buffer(6)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    constexpr uint PAD = 20;
    uint n0 = tgid.x * 64;
    uint m0 = tgid.y * 16;
    uint n_groups = p.K >> 6;

    threadgroup float smem[16 * PAD + 64 * PAD];
    threadgroup float* tg_a = smem;
    threadgroup float* tg_b = smem + 16 * PAD;

    simdgroup_float8x8 c00 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c01 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c10 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 c11 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

    uint r_base = tid >> 2;
    uint lk = (tid & 3) * 4;

    for (uint k0 = 0; k0 < p.K; k0 += 16) {
        uint g = k0 >> 6;
        uint in_g = (k0 & 63u) + lk;
        if (r_base < 16u) {
            uint gm = m0 + r_base;
            threadgroup float* a_dst = tg_a + r_base * PAD + lk;
            if (gm < p.M) {
                *(threadgroup float4*)(a_dst) = *(device const float4*)(x + gm * p.K + k0 + lk);
            } else {
                *(threadgroup float4*)(a_dst) = float4(0.0f);
            }
        }

        for (uint step = 0; step < 2; ++step) {
            uint ln = step * 32 + r_base;
            uint gn = n0 + ln;
            threadgroup float* b_dst = tg_b + ln * PAD + lk;
            if (gn < p.N) {
                uint g_idx = gn * n_groups + g;
                float sc = float(scales[g_idx]);
                float bi = float(biases[g_idx]);
                *(threadgroup float4*)(b_dst) = unpack_q6_4(w_q6, g_idx, in_g, sc, bi);
            } else {
                *(threadgroup float4*)(b_dst) = float4(0.0f);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 16; kk += 8) {
            simdgroup_float8x8 ma0, ma1, mb0, mb1;
            simdgroup_load(ma0, tg_a + 0 * PAD + kk, PAD);
            simdgroup_load(ma1, tg_a + 8 * PAD + kk, PAD);
            simdgroup_load(mb0, tg_b + (sg_id * 16 + 0) * PAD + kk, PAD, ulong2(0, 0), true);
            simdgroup_load(mb1, tg_b + (sg_id * 16 + 8) * PAD + kk, PAD, ulong2(0, 0), true);
            simdgroup_multiply_accumulate(c00, ma0, mb0, c00);
            simdgroup_multiply_accumulate(c01, ma0, mb1, c01);
            simdgroup_multiply_accumulate(c10, ma1, mb0, c10);
            simdgroup_multiply_accumulate(c11, ma1, mb1, c11);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (p.epilogue == 0u && m0 + 16 <= p.M && n0 + 64 <= p.N) {
        simdgroup_store(c00, out + (m0 + 0) * p.N + (n0 + sg_id * 16 + 0), p.N);
        simdgroup_store(c01, out + (m0 + 0) * p.N + (n0 + sg_id * 16 + 8), p.N);
        simdgroup_store(c10, out + (m0 + 8) * p.N + (n0 + sg_id * 16 + 0), p.N);
        simdgroup_store(c11, out + (m0 + 8) * p.N + (n0 + sg_id * 16 + 8), p.N);
    } else {
        simdgroup_store(c00, smem + 0 * 64 + (sg_id * 16 + 0), 64);
        simdgroup_store(c01, smem + 0 * 64 + (sg_id * 16 + 8), 64);
        simdgroup_store(c10, smem + 8 * 64 + (sg_id * 16 + 0), 64);
        simdgroup_store(c11, smem + 8 * 64 + (sg_id * 16 + 8), 64);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint idx = tid; idx < 1024; idx += 128) {
            uint lm = idx >> 6;
            uint ln = idx & 63;
            uint gm = m0 + lm;
            uint gn = n0 + ln;
            if (gm < p.M && gn < p.N) {
                write_linear_epilogue(out, gm * p.N + gn, smem[idx], ep_bias, gn, p.epilogue);
            }
        }
    }
}

// Tiled simdgroup_float8x8 GEMM (BM=32, BN=64, BK=16; 8.2 KB smem) reading Q6_G64 weights for 17 <= M <= 32.
kernel void linear_simdgroup_q6(
    device const float* x [[buffer(0)]],
    device const uchar* w_q6 [[buffer(1)]],
    device const half* scales [[buffer(2)]],
    device const half* biases [[buffer(3)]],
    device float* out [[buffer(4)]],
    device const half* ep_bias [[buffer(5)]],
    constant LinearParams& p [[buffer(6)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    constexpr uint PAD = 20;
    uint n0 = tgid.x * 64;
    uint m0 = tgid.y * 32;
    uint n_groups = p.K >> 6;

    uint sg_m = sg_id >> 1;
    uint sg_n = sg_id & 1;

    threadgroup float smem[2048];
    threadgroup float* tg_a = smem;
    threadgroup float* tg_b = smem + 32 * PAD;

    simdgroup_float8x8 c0[4];
    simdgroup_float8x8 c1[4];
    for (uint j = 0; j < 4; ++j) {
        c0[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c1[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    }

    uint r_base = tid >> 2;
    uint lk = (tid & 3) * 4;

    for (uint k0 = 0; k0 < p.K; k0 += 16) {
        uint g = k0 >> 6;
        uint in_g = (k0 & 63u) + lk;
        uint gm = m0 + r_base;
        threadgroup float* a_dst = tg_a + r_base * PAD + lk;
        if (gm < p.M) {
            *(threadgroup float4*)(a_dst) = *(device const float4*)(x + gm * p.K + k0 + lk);
        } else {
            *(threadgroup float4*)(a_dst) = float4(0.0f);
        }

        for (uint step = 0; step < 2; ++step) {
            uint ln = step * 32 + r_base;
            uint gn = n0 + ln;
            threadgroup float* b_dst = tg_b + ln * PAD + lk;
            if (gn < p.N) {
                uint g_idx = gn * n_groups + g;
                float sc = float(scales[g_idx]);
                float bi = float(biases[g_idx]);
                *(threadgroup float4*)(b_dst) = unpack_q6_4(w_q6, g_idx, in_g, sc, bi);
            } else {
                *(threadgroup float4*)(b_dst) = float4(0.0f);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 16; kk += 8) {
            simdgroup_float8x8 ma0, ma1;
            simdgroup_load(ma0, tg_a + (sg_m * 16 + 0) * PAD + kk, PAD);
            simdgroup_load(ma1, tg_a + (sg_m * 16 + 8) * PAD + kk, PAD);
            for (uint j = 0; j < 4; ++j) {
                simdgroup_float8x8 mb;
                simdgroup_load(mb, tg_b + (sg_n * 32 + j * 8) * PAD + kk, PAD, ulong2(0, 0), true);
                simdgroup_multiply_accumulate(c0[j], ma0, mb, c0[j]);
                simdgroup_multiply_accumulate(c1[j], ma1, mb, c1[j]);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (p.epilogue == 0u && m0 + 32 <= p.M && n0 + 64 <= p.N) {
        for (uint j = 0; j < 4; ++j) {
            simdgroup_store(c0[j], out + (m0 + sg_m * 16 + 0) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c1[j], out + (m0 + sg_m * 16 + 8) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
        }
    } else {
        for (uint j = 0; j < 4; ++j) {
            simdgroup_store(c0[j], smem + (sg_m * 16 + 0) * 64 + (sg_n * 32 + j * 8), 64);
            simdgroup_store(c1[j], smem + (sg_m * 16 + 8) * 64 + (sg_n * 32 + j * 8), 64);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint idx = tid; idx < 2048; idx += 128) {
            uint lm = idx >> 6;
            uint ln = idx & 63;
            uint gm = m0 + lm;
            uint gn = n0 + ln;
            if (gm < p.M && gn < p.N) {
                write_linear_epilogue(out, gm * p.N + gn, smem[idx], ep_bias, gn, p.epilogue);
            }
        }
    }
}

// Tiled simdgroup_float8x8 GEMM (BM=64, BN=64, BK=16; 10.2 KB smem) reading Q6_G64 weights for M > 32.
kernel void linear_simdgroup_m64_q6(
    device const float* x [[buffer(0)]],
    device const uchar* w_q6 [[buffer(1)]],
    device const half* scales [[buffer(2)]],
    device const half* biases [[buffer(3)]],
    device float* out [[buffer(4)]],
    device const half* ep_bias [[buffer(5)]],
    constant LinearParams& p [[buffer(6)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]])
{
    constexpr uint PAD = 20;
    uint n0 = tgid.x * 64;
    uint m0 = tgid.y * 64;
    uint n_groups = p.K >> 6;

    uint sg_m = sg_id >> 1;
    uint sg_n = sg_id & 1;

    threadgroup float smem[64 * PAD + 64 * PAD];
    threadgroup float* tg_a = smem;
    threadgroup float* tg_b = smem + 64 * PAD;

    simdgroup_float8x8 c0[4], c1[4], c2[4], c3[4];
    for (uint j = 0; j < 4; ++j) {
        c0[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c1[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c2[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        c3[j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    }

    uint r_base = tid >> 2;
    uint lk = (tid & 3) * 4;

    for (uint k0 = 0; k0 < p.K; k0 += 16) {
        uint g = k0 >> 6;
        uint in_g = (k0 & 63u) + lk;
        for (uint step = 0; step < 2; ++step) {
            uint lm = step * 32 + r_base;
            uint gm = m0 + lm;
            threadgroup float* a_dst = tg_a + lm * PAD + lk;
            if (gm < p.M) {
                *(threadgroup float4*)(a_dst) = *(device const float4*)(x + gm * p.K + k0 + lk);
            } else {
                *(threadgroup float4*)(a_dst) = float4(0.0f);
            }
        }

        for (uint step = 0; step < 2; ++step) {
            uint ln = step * 32 + r_base;
            uint gn = n0 + ln;
            threadgroup float* b_dst = tg_b + ln * PAD + lk;
            if (gn < p.N) {
                uint g_idx = gn * n_groups + g;
                float sc = float(scales[g_idx]);
                float bi = float(biases[g_idx]);
                *(threadgroup float4*)(b_dst) = unpack_q6_4(w_q6, g_idx, in_g, sc, bi);
            } else {
                *(threadgroup float4*)(b_dst) = float4(0.0f);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint kk = 0; kk < 16; kk += 8) {
            simdgroup_float8x8 ma0, ma1, ma2, ma3;
            simdgroup_load(ma0, tg_a + (sg_m * 32 + 0) * PAD + kk, PAD);
            simdgroup_load(ma1, tg_a + (sg_m * 32 + 8) * PAD + kk, PAD);
            simdgroup_load(ma2, tg_a + (sg_m * 32 + 16) * PAD + kk, PAD);
            simdgroup_load(ma3, tg_a + (sg_m * 32 + 24) * PAD + kk, PAD);
            for (uint j = 0; j < 4; ++j) {
                simdgroup_float8x8 mb;
                simdgroup_load(mb, tg_b + (sg_n * 32 + j * 8) * PAD + kk, PAD, ulong2(0, 0), true);
                simdgroup_multiply_accumulate(c0[j], ma0, mb, c0[j]);
                simdgroup_multiply_accumulate(c1[j], ma1, mb, c1[j]);
                simdgroup_multiply_accumulate(c2[j], ma2, mb, c2[j]);
                simdgroup_multiply_accumulate(c3[j], ma3, mb, c3[j]);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (p.epilogue == 0u && m0 + 64 <= p.M && n0 + 64 <= p.N) {
        for (uint j = 0; j < 4; ++j) {
            simdgroup_store(c0[j], out + (m0 + sg_m * 32 + 0) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c1[j], out + (m0 + sg_m * 32 + 8) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c2[j], out + (m0 + sg_m * 32 + 16) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
            simdgroup_store(c3[j], out + (m0 + sg_m * 32 + 24) * p.N + (n0 + sg_n * 32 + j * 8), p.N);
        }
    } else {
        for (uint half_idx = 0; half_idx < 2; ++half_idx) {
            if (sg_m == half_idx) {
                for (uint j = 0; j < 4; ++j) {
                    simdgroup_store(c0[j], smem + 0 * 64 + (sg_n * 32 + j * 8), 64);
                    simdgroup_store(c1[j], smem + 8 * 64 + (sg_n * 32 + j * 8), 64);
                    simdgroup_store(c2[j], smem + 16 * 64 + (sg_n * 32 + j * 8), 64);
                    simdgroup_store(c3[j], smem + 24 * 64 + (sg_n * 32 + j * 8), 64);
                }
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            uint m_base = m0 + half_idx * 32;
            for (uint idx = tid; idx < 2048; idx += 128) {
                uint lm = idx >> 6;
                uint ln = idx & 63;
                uint gm = m_base + lm;
                uint gn = n0 + ln;
                if (gm < p.M && gn < p.N) {
                    write_linear_epilogue(out, gm * p.N + gn, smem[idx], ep_bias, gn, p.epilogue);
                }
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
    }
}

struct QkvStoreParams {
    uint B;
    uint nh;
    uint hd;
    uint b_prompt;
    uint start_pos;
    uint prompt_cap;
    uint trie_cap;
    uint prompt_layer_off;
    uint prompt_scale_layer_off;
    uint trie_layer_off;
    uint trie_scale_layer_off;
    uint trie_node_offset;
};

static inline bool is_nonfinite_bits(float v) {
    return (as_type<uint>(v) & 0x7F800000u) == 0x7F800000u;
}

// One simdgroup (32 threads) per (qh, b), supporting hd <= 64 (2 elements per lane).
// Adds c_attn bias in-place to Q and stores per-head asymmetric 16-bit U16 K/V + float4(k_min, k_sc, v_min, v_sc).
kernel void store_qkv_bias(
    device float* qkv [[buffer(0)]],
    device const half* bias [[buffer(1)]],
    device ushort* prompt_k [[buffer(2)]],
    device ushort* prompt_v [[buffer(3)]],
    device float4* prompt_scales [[buffer(4)]],
    device ushort* trie_k [[buffer(5)]],
    device ushort* trie_v [[buffer(6)]],
    device float4* trie_scales [[buffer(7)]],
    constant QkvStoreParams& p [[buffer(8)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint lane [[thread_index_in_simdgroup]])
{
    uint qh = tgid.x;
    uint b = tgid.y;
    if (qh >= p.nh || b >= p.B) {
        return;
    }
    uint C = p.nh * p.hd;
    uint d0 = lane * 2;
    uint d1 = d0 + 1;
    bool has0 = (d0 < p.hd);
    bool has1 = (d1 < p.hd);
    uint c0 = qh * p.hd + d0;
    uint c1 = qh * p.hd + d1;
    uint row_off = b * 3 * C;

    if (has0) { qkv[row_off + c0] += float(bias[c0]); }
    if (has1) { qkv[row_off + c1] += float(bias[c1]); }

    float k0 = has0 ? (qkv[row_off + C + c0] + float(bias[C + c0])) : 0.0f;
    float k1 = has1 ? (qkv[row_off + C + c1] + float(bias[C + c1])) : 0.0f;
    float v0 = has0 ? (qkv[row_off + 2 * C + c0] + float(bias[2 * C + c0])) : 0.0f;
    float v1 = has1 ? (qkv[row_off + 2 * C + c1] + float(bias[2 * C + c1])) : 0.0f;

    bool k_bad = simd_any((has0 && is_nonfinite_bits(k0)) || (has1 && is_nonfinite_bits(k1)));
    bool v_bad = simd_any((has0 && is_nonfinite_bits(v0)) || (has1 && is_nonfinite_bits(v1)));

    float k_min = simd_min(min(has0 ? k0 : 3.4e38f, has1 ? k1 : 3.4e38f));
    float k_max = simd_max(max(has0 ? k0 : -3.4e38f, has1 ? k1 : -3.4e38f));
    float v_min = simd_min(min(has0 ? v0 : 3.4e38f, has1 ? v1 : 3.4e38f));
    float v_max = simd_max(max(has0 ? v0 : -3.4e38f, has1 ? v1 : -3.4e38f));

    float k_span = k_max - k_min;
    float v_span = v_max - v_min;
    float inv_k = (!k_bad && k_span > 0.0f) ? (65535.0f / k_span) : 0.0f;
    float inv_v = (!v_bad && v_span > 0.0f) ? (65535.0f / v_span) : 0.0f;
    float k_sc = k_bad ? as_type<float>(0x7FC00000u) : (k_span / 65535.0f);
    float v_sc = v_bad ? as_type<float>(0x7FC00000u) : (v_span / 65535.0f);
    float k_mn = k_bad ? as_type<float>(0x7FC00000u) : k_min;
    float v_mn = v_bad ? as_type<float>(0x7FC00000u) : v_min;

    ushort qk0 = k_bad ? ushort(0) : ushort(round(clamp((k0 - k_min) * inv_k, 0.0f, 65535.0f)));
    ushort qk1 = k_bad ? ushort(0) : ushort(round(clamp((k1 - k_min) * inv_k, 0.0f, 65535.0f)));
    ushort qv0 = v_bad ? ushort(0) : ushort(round(clamp((v0 - v_min) * inv_v, 0.0f, 65535.0f)));
    ushort qv1 = v_bad ? ushort(0) : ushort(round(clamp((v1 - v_min) * inv_v, 0.0f, 65535.0f)));

    if (b < p.b_prompt) {
        uint slot = p.start_pos + b;
        uint base = p.prompt_layer_off + slot * C;
        if (p.hd == 64u) {
            *(device ushort2*)(prompt_k + base + c0) = ushort2(qk0, qk1);
            *(device ushort2*)(prompt_v + base + c0) = ushort2(qv0, qv1);
        } else {
            if (has0) { prompt_k[base + c0] = qk0; prompt_v[base + c0] = qv0; }
            if (has1) { prompt_k[base + c1] = qk1; prompt_v[base + c1] = qv1; }
        }
        if (lane == 0) {
            prompt_scales[p.prompt_scale_layer_off + qh * p.prompt_cap + slot] = float4(k_mn, k_sc, v_mn, v_sc);
        }
    } else {
        uint nid = p.trie_node_offset + (b - p.b_prompt);
        uint base = p.trie_layer_off + nid * C;
        if (p.hd == 64u) {
            *(device ushort2*)(trie_k + base + c0) = ushort2(qk0, qk1);
            *(device ushort2*)(trie_v + base + c0) = ushort2(qv0, qv1);
        } else {
            if (has0) { trie_k[base + c0] = qk0; trie_v[base + c0] = qv0; }
            if (has1) { trie_k[base + c1] = qk1; trie_v[base + c1] = qv1; }
        }
        if (lane == 0) {
            trie_scales[p.trie_scale_layer_off + qh * p.trie_cap + nid] = float4(k_mn, k_sc, v_mn, v_sc);
        }
    }
}

struct AttnParams {
    uint B;
    uint nh;
    uint hd;
    uint b_prompt;
    uint start_pos;
    uint prompt_len;
    uint prompt_cap;
    uint trie_cap;
    uint prompt_layer_off;
    uint prompt_scale_layer_off;
    uint trie_layer_off;
    uint trie_scale_layer_off;
    uint trie_node_offset;
    float scale;
};

// One simdgroup (32 threads) per (qh, b). Supports hd <= 64 directly in 2 registers per lane.
// Reads per-head 16-bit asymmetric U16 KV caches (coalesced ushort2 for hd == 64, head-major scales) in FP32.
kernel void attention_mha(
    device const float* qkv [[buffer(0)]],
    device const ushort* prompt_k [[buffer(1)]],
    device const ushort* prompt_v [[buffer(2)]],
    device const float4* prompt_scales [[buffer(3)]],
    device const ushort* trie_k [[buffer(4)]],
    device const ushort* trie_v [[buffer(5)]],
    device const float4* trie_scales [[buffer(6)]],
    device const uint* ancestors [[buffer(7)]],
    device const uint* anc_offsets [[buffer(8)]],
    device const uint* node_depths [[buffer(9)]],
    device float* attn_out [[buffer(10)]],
    constant AttnParams& p [[buffer(11)]],
    uint2 tgid [[threadgroup_position_in_grid]],
    uint lane [[thread_index_in_simdgroup]])
{
    uint qh = tgid.x;
    uint b = tgid.y;
    if (qh >= p.nh || b >= p.B) {
        return;
    }
    uint C = p.nh * p.hd;
    uint d0 = lane * 2;
    uint d1 = d0 + 1;
    bool has0 = (d0 < p.hd);
    bool has1 = (d1 < p.hd);

    device const float* q_ptr = qkv + b * 3 * C + qh * p.hd;
    float q0 = has0 ? (q_ptr[d0] * p.scale) : 0.0f;
    float q1 = has1 ? (q_ptr[d1] * p.scale) : 0.0f;
    float q_sum = simd_sum(q0 + q1);

    float m = -1e30f;
    float l = 0.0f;
    float acc_vb = 0.0f;
    float acc0 = 0.0f;
    float acc1 = 0.0f;

    bool is_prompt = (b < p.b_prompt);
    uint p_len = is_prompt ? (p.start_pos + b + 1) : p.prompt_len;
    device const ushort* pk_layer = prompt_k + p.prompt_layer_off + qh * p.hd;
    device const ushort* pv_layer = prompt_v + p.prompt_layer_off + qh * p.hd;
    device const float4* ps_layer = prompt_scales + p.prompt_scale_layer_off + qh * p.prompt_cap;

    if (p.hd == 64u) {
        device const ushort2* pk2 = (device const ushort2*)pk_layer + lane;
        device const ushort2* pv2 = (device const ushort2*)pv_layer + lane;
        uint stride2 = C >> 1;
        for (uint t = 0; t < p_len; ++t) {
            ushort2 ku = pk2[t * stride2];
            float4 sv = ps_layer[t];
            float sc = fma(simd_sum(fma(q0, float(ku.x), q1 * float(ku.y))), sv.y, sv.x * q_sum);
            float m_new = max(m, sc);
            float alpha = exp(m - m_new);
            float prob = exp(sc - m_new);
            l = fma(l, alpha, prob);
            acc_vb = fma(acc_vb, alpha, prob * sv.z);
            ushort2 vu = pv2[t * stride2];
            float pv_s = prob * sv.w;
            acc0 = fma(acc0, alpha, pv_s * float(vu.x));
            acc1 = fma(acc1, alpha, pv_s * float(vu.y));
            m = m_new;
        }
    } else {
        for (uint t = 0; t < p_len; ++t) {
            uint toff = t * C;
            float k0 = has0 ? float(pk_layer[toff + d0]) : 0.0f;
            float k1 = has1 ? float(pk_layer[toff + d1]) : 0.0f;
            float4 sv = ps_layer[t];
            float sc = fma(simd_sum(fma(q0, k0, q1 * k1)), sv.y, sv.x * q_sum);
            float m_new = max(m, sc);
            float alpha = exp(m - m_new);
            float prob = exp(sc - m_new);
            l = fma(l, alpha, prob);
            acc_vb = fma(acc_vb, alpha, prob * sv.z);
            float v0 = has0 ? float(pv_layer[toff + d0]) : 0.0f;
            float v1 = has1 ? float(pv_layer[toff + d1]) : 0.0f;
            float pv_s = prob * sv.w;
            acc0 = fma(acc0, alpha, pv_s * v0);
            acc1 = fma(acc1, alpha, pv_s * v1);
            m = m_new;
        }
    }

    if (!is_prompt) {
        uint nid = p.trie_node_offset + (b - p.b_prompt);
        uint anc_len = node_depths[nid] + 1;
        device const uint* anc_b = ancestors + anc_offsets[nid];
        device const ushort* tk_layer = trie_k + p.trie_layer_off + qh * p.hd;
        device const ushort* tv_layer = trie_v + p.trie_layer_off + qh * p.hd;
        device const float4* ts_layer = trie_scales + p.trie_scale_layer_off + qh * p.trie_cap;
        if (p.hd == 64u) {
            device const ushort2* tk2 = (device const ushort2*)tk_layer + lane;
            device const ushort2* tv2 = (device const ushort2*)tv_layer + lane;
            uint stride2 = C >> 1;
            for (uint j = 0; j < anc_len; ++j) {
                uint an = anc_b[j];
                ushort2 ku = tk2[an * stride2];
                float4 sv = ts_layer[an];
                float sc = fma(simd_sum(fma(q0, float(ku.x), q1 * float(ku.y))), sv.y, sv.x * q_sum);
                float m_new = max(m, sc);
                float alpha = exp(m - m_new);
                float prob = exp(sc - m_new);
                l = fma(l, alpha, prob);
                acc_vb = fma(acc_vb, alpha, prob * sv.z);
                ushort2 vu = tv2[an * stride2];
                float pv_s = prob * sv.w;
                acc0 = fma(acc0, alpha, pv_s * float(vu.x));
                acc1 = fma(acc1, alpha, pv_s * float(vu.y));
                m = m_new;
            }
        } else {
            for (uint j = 0; j < anc_len; ++j) {
                uint an = anc_b[j];
                uint toff = an * C;
                float k0 = has0 ? float(tk_layer[toff + d0]) : 0.0f;
                float k1 = has1 ? float(tk_layer[toff + d1]) : 0.0f;
                float4 sv = ts_layer[an];
                float sc = fma(simd_sum(fma(q0, k0, q1 * k1)), sv.y, sv.x * q_sum);
                float m_new = max(m, sc);
                float alpha = exp(m - m_new);
                float prob = exp(sc - m_new);
                l = fma(l, alpha, prob);
                acc_vb = fma(acc_vb, alpha, prob * sv.z);
                float v0 = has0 ? float(tv_layer[toff + d0]) : 0.0f;
                float v1 = has1 ? float(tv_layer[toff + d1]) : 0.0f;
                float pv_s = prob * sv.w;
                acc0 = fma(acc0, alpha, pv_s * v0);
                acc1 = fma(acc1, alpha, pv_s * v1);
                m = m_new;
            }
        }
    }

    float inv_l = 1.0f / l;
    device float* out_ptr = attn_out + b * C + qh * p.hd;
    if (p.hd == 64u) {
        *(device float2*)(out_ptr + d0) = float2((acc0 + acc_vb) * inv_l, (acc1 + acc_vb) * inv_l);
    } else {
        if (has0) {
            out_ptr[d0] = (acc0 + acc_vb) * inv_l;
        }
        if (has1) {
            out_ptr[d1] = (acc1 + acc_vb) * inv_l;
        }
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
    uint B;
    uint V;
    uint row_base;
    uint summary_base;
    uint query_start;
    uint query_count;
};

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
        summaries[p.summary_base + b].argmax_id = best_i;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float mx = tg_row_max[0];
    float sum_e = 0.0f;
    for (uint v = tid; v < p.V; v += 256) {
        sum_e += precise::exp(row[v] - mx);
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
        summaries[p.summary_base + b].lse = mx + precise::log(tot);
    }

    if (b == 0) {
        for (uint q = tid; q < p.query_count; q += 256) {
            GatherQuery gq = queries[p.query_start + q];
            gathered[gq.out_idx] = logits[(p.row_base + gq.row_b) * p.V + gq.token_id];
        }
    }
}

struct BeamTopKParams {
    uint B;
    uint V;
    uint top_k;
    uint unk_id;
    uint pad_id;
    uint bos_id;
};

struct BeamTopKRow {
    float lse;
    uint count;
    uint has_error;
    uint _pad;
    uint ids[10];
    float logits[10];
};

// One threadgroup (256 threads = 8 simdgroups) per batch row b in [0, B).
// Computes exact log-sum-exp over all V tokens, checks non-finite logits on non-forbidden
// tokens, and extracts deterministic lower-tid tie-broken top-k (<= 10) non-forbidden tokens.
kernel void beam_topk_and_lse(
    device const float* logits [[buffer(0)]],
    device BeamTopKRow* out_rows [[buffer(1)]],
    constant BeamTopKParams& p [[buffer(2)]],
    uint b [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint sg_id [[simdgroup_index_in_threadgroup]],
    uint lane [[thread_index_in_simdgroup]])
{
    if (b >= p.B) {
        return;
    }
    device const float* row = logits + b * p.V;

    threadgroup float tg_max[8];
    threadgroup uint tg_idx[8];
    threadgroup float tg_sum[8];
    threadgroup uint tg_err[8];
    threadgroup float tg_row_max[1];
    threadgroup uint tg_picked[10];

    float local_max = -INFINITY;
    uint local_err = 0u;
    for (uint v = tid; v < p.V; v += 256u) {
        float val = row[v];
        bool forb = (v == p.unk_id || v == p.pad_id || v == p.bos_id);
        if (is_nonfinite_bits(val)) {
            if (!forb) {
                local_err = 1u;
            }
        } else if (val > local_max) {
            local_max = val;
        }
    }
    float sg_max = simd_max(local_max);
    uint sg_err = simd_max(local_err);
    if (lane == 0) {
        tg_max[sg_id] = sg_max;
        tg_err[sg_id] = sg_err;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float best_v = tg_max[0];
        uint any_e = tg_err[0];
        for (uint k = 1u; k < 8u; ++k) {
            if (tg_max[k] > best_v) {
                best_v = tg_max[k];
            }
            any_e |= tg_err[k];
        }
        tg_row_max[0] = best_v;
        tg_err[0] = any_e;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float mx = tg_row_max[0];
    float sum_e = 0.0f;
    for (uint v = tid; v < p.V; v += 256u) {
        sum_e += precise::exp(row[v] - mx);
    }
    sum_e = simd_sum(sum_e);
    if (lane == 0) {
        tg_sum[sg_id] = sum_e;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (tid == 0) {
        float tot = 0.0f;
        for (uint k = 0u; k < 8u; ++k) {
            tot += tg_sum[k];
        }
        float lse = mx + precise::log(tot);
        uint err = tg_err[0] | (is_nonfinite_bits(lse) ? 1u : 0u);
        out_rows[b].lse = lse;
        out_rows[b].has_error = err;
        out_rows[b].count = 0u;
        out_rows[b]._pad = 0u;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    uint tk = min(p.top_k, 10u);
    for (uint k = 0u; k < tk; ++k) {
        float best_l = -INFINITY;
        uint best_i = 0xFFFFFFFFu;
        for (uint v = tid; v < p.V; v += 256u) {
            if (v == p.unk_id || v == p.pad_id || v == p.bos_id) {
                continue;
            }
            bool already = false;
            for (uint j = 0u; j < k; ++j) {
                if (v == tg_picked[j]) {
                    already = true;
                    break;
                }
            }
            if (already) {
                continue;
            }
            float val = row[v];
            if (is_nonfinite_bits(val)) {
                continue;
            }
            if (best_i == 0xFFFFFFFFu || val > best_l) {
                best_l = val;
                best_i = v;
            }
        }
        float sm = simd_max(best_l);
        uint cand_i = (best_i != 0xFFFFFFFFu && best_l == sm) ? best_i : 0xFFFFFFFFu;
        uint si = simd_min(cand_i);
        if (lane == 0) {
            tg_max[sg_id] = sm;
            tg_idx[sg_id] = si;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        if (tid == 0) {
            float g_val = -INFINITY;
            uint g_idx = 0xFFFFFFFFu;
            for (uint s = 0u; s < 8u; ++s) {
                if (tg_idx[s] == 0xFFFFFFFFu) {
                    continue;
                }
                if (g_idx == 0xFFFFFFFFu || tg_max[s] > g_val || (tg_max[s] == g_val && tg_idx[s] < g_idx)) {
                    g_val = tg_max[s];
                    g_idx = tg_idx[s];
                }
            }
            tg_picked[k] = g_idx;
            if (g_idx != 0xFFFFFFFFu) {
                uint c = out_rows[b].count;
                out_rows[b].ids[c] = g_idx;
                out_rows[b].logits[c] = g_val;
                out_rows[b].count = c + 1u;
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
}
