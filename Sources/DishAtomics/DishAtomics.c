// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#include "DishAtomics.h"

#include <errno.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/uio.h>

#if defined(__ARM_NEON)
#include <arm_neon.h>
#elif defined(__AVX2__)
#include <immintrin.h>
#elif defined(__SSSE3__)
#include <tmmintrin.h>
#endif

// MARK: - 128-byte Cache-Line-Padded Atomic Allocation

int64_t *dish_atomic_alloc_padded(int64_t initial) {
    void *ptr = NULL;
    if (posix_memalign(&ptr, 128, 128) != 0 || ptr == NULL) {
        ptr = calloc(1, 128);
    } else {
        memset(ptr, 0, 128);
    }
    int64_t *word = (int64_t *)ptr;
    if (word != NULL) {
        __atomic_store_n(word, initial, __ATOMIC_RELAXED);
    }
    return word;
}

void dish_atomic_free_padded(int64_t *word) {
    free(word);
}

// MARK: - GF(2^8) Tables (Primitive Polynomial 0x11D) & SIMD Kernels

typedef struct {
    uint8_t exp[512];
    uint8_t log[256];
    uint8_t lo[256][16];
    uint8_t hi[256][16];
} DishGf256Tables;

static DishGf256Tables g_gf_tables;
static pthread_once_t g_gf_once = PTHREAD_ONCE_INIT;

static uint8_t gf256_mul_slow(uint8_t a, uint8_t b) {
    uint8_t result = 0;
    uint8_t aa = a;
    uint8_t bb = b;
    for (int bit = 0; bit < 8; bit++) {
        if ((bb & 1U) != 0U) {
            result ^= aa;
        }
        uint8_t carry = (uint8_t)(aa & 0x80U);
        aa = (uint8_t)(aa << 1U);
        if (carry != 0U) {
            aa ^= 0x1DU;
        }
        bb = (uint8_t)(bb >> 1U);
    }
    return result;
}

static void dish_gf256_init_tables(void) {
    uint32_t value = 1;
    for (uint32_t power = 0; power < 255; power++) {
        g_gf_tables.exp[power] = (uint8_t)value;
        g_gf_tables.log[value] = (uint8_t)power;
        value <<= 1U;
        if ((value & 0x100U) != 0U) {
            value ^= 0x11DU;
        }
    }
    for (uint32_t power = 255; power < 512; power++) {
        g_gf_tables.exp[power] = g_gf_tables.exp[power - 255];
    }
    g_gf_tables.log[0] = 0;
    for (uint32_t coeff = 0; coeff < 256; coeff++) {
        for (uint32_t nibble = 0; nibble < 16; nibble++) {
            g_gf_tables.lo[coeff][nibble] = gf256_mul_slow((uint8_t)coeff, (uint8_t)nibble);
            g_gf_tables.hi[coeff][nibble] = gf256_mul_slow((uint8_t)coeff, (uint8_t)(nibble << 4U));
        }
    }
}

static inline void dish_gf256_ensure_init(void) {
    pthread_once(&g_gf_once, dish_gf256_init_tables);
}

uint8_t dish_gf256_mul(uint8_t lhs, uint8_t rhs) {
    if (lhs == 0U || rhs == 0U) {
        return 0U;
    }
    dish_gf256_ensure_init();
    return g_gf_tables.exp[(uint32_t)g_gf_tables.log[lhs] + (uint32_t)g_gf_tables.log[rhs]];
}

uint8_t dish_gf256_inv(uint8_t value) {
    if (value == 0U) {
        return 0U;
    }
    dish_gf256_ensure_init();
    return g_gf_tables.exp[255U - (uint32_t)g_gf_tables.log[value]];
}

void dish_gf256_xor(uint8_t *dst, const uint8_t *src, size_t length) {
    size_t i = 0;
#if defined(__ARM_NEON)
    for (; i + 32 <= length; i += 32) {
        uint8x16_t d0 = vld1q_u8(dst + i);
        uint8x16_t s0 = vld1q_u8(src + i);
        uint8x16_t d1 = vld1q_u8(dst + i + 16);
        uint8x16_t s1 = vld1q_u8(src + i + 16);
        vst1q_u8(dst + i, veorq_u8(d0, s0));
        vst1q_u8(dst + i + 16, veorq_u8(d1, s1));
    }
    for (; i + 16 <= length; i += 16) {
        vst1q_u8(dst + i, veorq_u8(vld1q_u8(dst + i), vld1q_u8(src + i)));
    }
#elif defined(__AVX2__)
    for (; i + 32 <= length; i += 32) {
        __m256i d = _mm256_loadu_si256((const __m256i *)(dst + i));
        __m256i s = _mm256_loadu_si256((const __m256i *)(src + i));
        _mm256_storeu_si256((__m256i *)(dst + i), _mm256_xor_si256(d, s));
    }
#elif defined(__SSSE3__)
    for (; i + 16 <= length; i += 16) {
        __m128i d = _mm_loadu_si128((const __m128i *)(dst + i));
        __m128i s = _mm_loadu_si128((const __m128i *)(src + i));
        _mm_storeu_si128((__m128i *)(dst + i), _mm_xor_si128(d, s));
    }
#endif
    for (; i < length; i++) {
        dst[i] ^= src[i];
    }
}

void dish_gf256_muladd(uint8_t *dst, const uint8_t *src, size_t length, uint8_t coeff) {
    if (coeff == 0U || length == 0U) {
        return;
    }
    if (coeff == 1U) {
        dish_gf256_xor(dst, src, length);
        return;
    }
    dish_gf256_ensure_init();
    const uint8_t *lo = g_gf_tables.lo[coeff];
    const uint8_t *hi = g_gf_tables.hi[coeff];
    size_t i = 0;

#if defined(__ARM_NEON)
    const uint8x16_t lo_tbl = vld1q_u8(lo);
    const uint8x16_t hi_tbl = vld1q_u8(hi);
    const uint8x16_t mask = vdupq_n_u8(0x0FU);
    for (; i + 32 <= length; i += 32) {
        uint8x16_t s0 = vld1q_u8(src + i);
        uint8x16_t s1 = vld1q_u8(src + i + 16);
        uint8x16_t d0 = vld1q_u8(dst + i);
        uint8x16_t d1 = vld1q_u8(dst + i + 16);
        uint8x16_t p0 = veorq_u8(vqtbl1q_u8(lo_tbl, vandq_u8(s0, mask)), vqtbl1q_u8(hi_tbl, vshrq_n_u8(s0, 4)));
        uint8x16_t p1 = veorq_u8(vqtbl1q_u8(lo_tbl, vandq_u8(s1, mask)), vqtbl1q_u8(hi_tbl, vshrq_n_u8(s1, 4)));
        vst1q_u8(dst + i, veorq_u8(d0, p0));
        vst1q_u8(dst + i + 16, veorq_u8(d1, p1));
    }
    for (; i + 16 <= length; i += 16) {
        uint8x16_t s0 = vld1q_u8(src + i);
        uint8x16_t d0 = vld1q_u8(dst + i);
        uint8x16_t p0 = veorq_u8(vqtbl1q_u8(lo_tbl, vandq_u8(s0, mask)), vqtbl1q_u8(hi_tbl, vshrq_n_u8(s0, 4)));
        vst1q_u8(dst + i, veorq_u8(d0, p0));
    }
#elif defined(__AVX2__)
    const __m128i lo128 = _mm_loadu_si128((const __m128i *)lo);
    const __m128i hi128 = _mm_loadu_si128((const __m128i *)hi);
    const __m256i lo_tbl = _mm256_broadcastsi128_si256(lo128);
    const __m256i hi_tbl = _mm256_broadcastsi128_si256(hi128);
    const __m256i mask = _mm256_set1_epi8(0x0F);
    for (; i + 32 <= length; i += 32) {
        __m256i s = _mm256_loadu_si256((const __m256i *)(src + i));
        __m256i d = _mm256_loadu_si256((const __m256i *)(dst + i));
        __m256i s_lo = _mm256_and_si256(s, mask);
        __m256i s_hi = _mm256_and_si256(_mm256_srli_epi16(s, 4), mask);
        __m256i prod = _mm256_xor_si256(_mm256_shuffle_epi8(lo_tbl, s_lo), _mm256_shuffle_epi8(hi_tbl, s_hi));
        _mm256_storeu_si256((__m256i *)(dst + i), _mm256_xor_si256(d, prod));
    }
#elif defined(__SSSE3__)
    const __m128i lo_tbl = _mm_loadu_si128((const __m128i *)lo);
    const __m128i hi_tbl = _mm_loadu_si128((const __m128i *)hi);
    const __m128i mask = _mm_set1_epi8(0x0F);
    for (; i + 16 <= length; i += 16) {
        __m128i s = _mm_loadu_si128((const __m128i *)(src + i));
        __m128i d = _mm_loadu_si128((const __m128i *)(dst + i));
        __m128i s_lo = _mm_and_si128(s, mask);
        __m128i s_hi = _mm_and_si128(_mm_srli_epi16(s, 4), mask);
        __m128i prod = _mm_xor_si128(_mm_shuffle_epi8(lo_tbl, s_lo), _mm_shuffle_epi8(hi_tbl, s_hi));
        _mm_storeu_si128((__m128i *)(dst + i), _mm_xor_si128(d, prod));
    }
#endif
    for (; i < length; i++) {
        uint8_t byte = src[i];
        dst[i] ^= (uint8_t)(lo[byte & 0x0FU] ^ hi[byte >> 4U]);
    }
}

void dish_gf256_scale(uint8_t *dst, size_t length, uint8_t coeff) {
    if (coeff == 1U || length == 0U) {
        return;
    }
    if (coeff == 0U) {
        memset(dst, 0, length);
        return;
    }
    dish_gf256_ensure_init();
    const uint8_t *lo = g_gf_tables.lo[coeff];
    const uint8_t *hi = g_gf_tables.hi[coeff];
    size_t i = 0;

#if defined(__ARM_NEON)
    const uint8x16_t lo_tbl = vld1q_u8(lo);
    const uint8x16_t hi_tbl = vld1q_u8(hi);
    const uint8x16_t mask = vdupq_n_u8(0x0FU);
    for (; i + 32 <= length; i += 32) {
        uint8x16_t d0 = vld1q_u8(dst + i);
        uint8x16_t d1 = vld1q_u8(dst + i + 16);
        vst1q_u8(dst + i, veorq_u8(vqtbl1q_u8(lo_tbl, vandq_u8(d0, mask)), vqtbl1q_u8(hi_tbl, vshrq_n_u8(d0, 4))));
        vst1q_u8(dst + i + 16, veorq_u8(vqtbl1q_u8(lo_tbl, vandq_u8(d1, mask)), vqtbl1q_u8(hi_tbl, vshrq_n_u8(d1, 4))));
    }
    for (; i + 16 <= length; i += 16) {
        uint8x16_t d0 = vld1q_u8(dst + i);
        vst1q_u8(dst + i, veorq_u8(vqtbl1q_u8(lo_tbl, vandq_u8(d0, mask)), vqtbl1q_u8(hi_tbl, vshrq_n_u8(d0, 4))));
    }
#elif defined(__AVX2__)
    const __m128i lo128 = _mm_loadu_si128((const __m128i *)lo);
    const __m128i hi128 = _mm_loadu_si128((const __m128i *)hi);
    const __m256i lo_tbl = _mm256_broadcastsi128_si256(lo128);
    const __m256i hi_tbl = _mm256_broadcastsi128_si256(hi128);
    const __m256i mask = _mm256_set1_epi8(0x0F);
    for (; i + 32 <= length; i += 32) {
        __m256i d = _mm256_loadu_si256((const __m256i *)(dst + i));
        __m256i d_lo = _mm256_and_si256(d, mask);
        __m256i d_hi = _mm256_and_si256(_mm256_srli_epi16(d, 4), mask);
        __m256i prod = _mm256_xor_si256(_mm256_shuffle_epi8(lo_tbl, d_lo), _mm256_shuffle_epi8(hi_tbl, d_hi));
        _mm256_storeu_si256((__m256i *)(dst + i), prod);
    }
#elif defined(__SSSE3__)
    const __m128i lo_tbl = _mm_loadu_si128((const __m128i *)lo);
    const __m128i hi_tbl = _mm_loadu_si128((const __m128i *)hi);
    const __m128i mask = _mm_set1_epi8(0x0F);
    for (; i + 16 <= length; i += 16) {
        __m128i d = _mm_loadu_si128((const __m128i *)(dst + i));
        __m128i d_lo = _mm_and_si128(d, mask);
        __m128i d_hi = _mm_and_si128(_mm_srli_epi16(d, 4), mask);
        __m128i prod = _mm_xor_si128(_mm_shuffle_epi8(lo_tbl, d_lo), _mm_shuffle_epi8(hi_tbl, d_hi));
        _mm_storeu_si128((__m128i *)(dst + i), prod);
    }
#endif
    for (; i < length; i++) {
        uint8_t byte = dst[i];
        dst[i] = (uint8_t)(lo[byte & 0x0FU] ^ hi[byte >> 4U]);
    }
}

static inline uint8_t dish_cauchy_coeff(uint32_t row, uint32_t position) {
    uint8_t denom = (uint8_t)((255U - row) ^ position);
    return dish_gf256_inv(denom);
}

static bool dish_rs_gauss_jordan(
    uint8_t *matrix,
    const uint32_t *missing,
    uint32_t missing_count,
    uint8_t *_Nonnull const *_Nonnull data_shards,
    size_t shard_size
);

bool dish_rs_rebuild_block(
    uint32_t block_size,
    size_t shard_size,
    uint8_t *_Nonnull const *_Nonnull data_shards,
    const uint8_t *present_mask,
    uint32_t parity_count,
    const uint8_t *_Nonnull const *_Nonnull parity_shards,
    const uint32_t *parity_rows
) {
    if (block_size == 0U || block_size > 255U || shard_size == 0U) {
        return false;
    }
    dish_gf256_ensure_init();

    uint32_t missing[255];
    uint32_t missing_count = 0;
    for (uint32_t pos = 0; pos < block_size; pos++) {
        if (present_mask[pos] == 0U) {
            missing[missing_count++] = pos;
        }
    }
    if (missing_count == 0U) {
        return true;
    }
    if (parity_count < missing_count) {
        return false;
    }

    // Use the first `missing_count` parity rows directly into the missing data shard buffers!
    uint8_t matrix[255 * 255];
    for (uint32_t r = 0; r < missing_count; r++) {
        uint32_t parity_row = parity_rows[r];
        if (parity_row > 255U - block_size) {
            return false;
        }
        uint8_t *dst = data_shards[missing[r]];
        memcpy(dst, parity_shards[r], shard_size);
        for (uint32_t pos = 0; pos < block_size; pos++) {
            if (present_mask[pos] != 0U) {
                uint8_t coeff = dish_cauchy_coeff(parity_row, pos);
                dish_gf256_muladd(dst, data_shards[pos], shard_size, coeff);
            }
        }
        for (uint32_t c = 0; c < missing_count; c++) {
            matrix[r * missing_count + c] = dish_cauchy_coeff(parity_row, missing[c]);
        }
    }

    // Gauss-Jordan elimination over the missing_count x missing_count Cauchy submatrix.
    return dish_rs_gauss_jordan(matrix, missing, missing_count, data_shards, shard_size);
}

static bool dish_rs_gauss_jordan(
    uint8_t *matrix,
    const uint32_t *missing,
    uint32_t missing_count,
    uint8_t *_Nonnull const *_Nonnull data_shards,
    size_t shard_size
) {
    for (uint32_t col = 0; col < missing_count; col++) {
        uint32_t pivot = col;
        while (pivot < missing_count && matrix[pivot * missing_count + col] == 0U) {
            pivot++;
        }
        if (pivot == missing_count) {
            return false;
        }
        if (pivot != col) {
            for (uint32_t k = col; k < missing_count; k++) {
                uint8_t tmp = matrix[col * missing_count + k];
                matrix[col * missing_count + k] = matrix[pivot * missing_count + k];
                matrix[pivot * missing_count + k] = tmp;
            }
            uint8_t *a = data_shards[missing[col]];
            uint8_t *b = data_shards[missing[pivot]];
            for (size_t i = 0; i < shard_size; i++) {
                uint8_t tmp = a[i];
                a[i] = b[i];
                b[i] = tmp;
            }
        }
        uint8_t scale = dish_gf256_inv(matrix[col * missing_count + col]);
        for (uint32_t k = col; k < missing_count; k++) {
            matrix[col * missing_count + k] = dish_gf256_mul(scale, matrix[col * missing_count + k]);
        }
        dish_gf256_scale(data_shards[missing[col]], shard_size, scale);
        for (uint32_t row = 0; row < missing_count; row++) {
            if (row == col) {
                continue;
            }
            uint8_t factor = matrix[row * missing_count + col];
            if (factor == 0U) {
                continue;
            }
            for (uint32_t k = col; k < missing_count; k++) {
                matrix[row * missing_count + k] ^= dish_gf256_mul(factor, matrix[col * missing_count + k]);
            }
            dish_gf256_muladd(data_shards[missing[row]], data_shards[missing[col]], shard_size, factor);
        }
    }
    return true;
}

/// Computes `inv_top = (V[0..<k, 0..<k])^-1` for Luigi Rizzo's systematic
/// Vandermonde matrix over GF(2^8) (poly 0x11D, alpha = 2):
///   V[0, 0] = 1, V[0, c>0] = 0;
///   V[r>=1, c] = alpha^(((r - 1) * c) mod 255).
static bool dish_vandermonde_invert_top(uint32_t k, uint8_t *inv_top) {
    uint8_t mat[255 * 255];
    memset(mat, 0, (size_t)k * (size_t)k);
    memset(inv_top, 0, (size_t)k * (size_t)k);
    mat[0] = 1U;
    inv_top[0] = 1U;
    for (uint32_t r = 1U; r < k; r++) {
        inv_top[r * k + r] = 1U;
        for (uint32_t c = 0U; c < k; c++) {
            uint32_t exp_idx = ((r - 1U) * c) % 255U;
            mat[r * k + c] = g_gf_tables.exp[exp_idx];
        }
    }
    for (uint32_t col = 0U; col < k; col++) {
        uint32_t pivot = col;
        while (pivot < k && mat[pivot * k + col] == 0U) {
            pivot++;
        }
        if (pivot == k) {
            return false;
        }
        if (pivot != col) {
            for (uint32_t c = 0U; c < k; c++) {
                uint8_t tmp = mat[col * k + c];
                mat[col * k + c] = mat[pivot * k + c];
                mat[pivot * k + c] = tmp;
                tmp = inv_top[col * k + c];
                inv_top[col * k + c] = inv_top[pivot * k + c];
                inv_top[pivot * k + c] = tmp;
            }
        }
        uint8_t scale = dish_gf256_inv(mat[col * k + col]);
        for (uint32_t c = 0U; c < k; c++) {
            mat[col * k + c] = dish_gf256_mul(scale, mat[col * k + c]);
            inv_top[col * k + c] = dish_gf256_mul(scale, inv_top[col * k + c]);
        }
        for (uint32_t row = 0U; row < k; row++) {
            if (row == col) {
                continue;
            }
            uint8_t factor = mat[row * k + col];
            if (factor == 0U) {
                continue;
            }
            for (uint32_t c = 0U; c < k; c++) {
                mat[row * k + c] ^= dish_gf256_mul(factor, mat[col * k + c]);
                inv_top[row * k + c] ^= dish_gf256_mul(factor, inv_top[col * k + c]);
            }
        }
    }
    return true;
}

static void dish_vandermonde_parity_row(
    uint32_t k,
    uint32_t parity_row,
    const uint8_t *inv_top,
    uint8_t *out_coeffs
) {
    uint32_t global_row = k + parity_row;
    uint8_t v_row[255];
    for (uint32_t j = 0U; j < k; j++) {
        uint32_t exp_idx = ((global_row - 1U) * j) % 255U;
        v_row[j] = g_gf_tables.exp[exp_idx];
    }
    for (uint32_t c = 0U; c < k; c++) {
        uint8_t acc = 0U;
        for (uint32_t j = 0U; j < k; j++) {
            acc ^= dish_gf256_mul(v_row[j], inv_top[j * k + c]);
        }
        out_coeffs[c] = acc;
    }
}

bool dish_rs_encode_parity_vandermonde(
    uint32_t block_size,
    size_t shard_size,
    const uint8_t *_Nonnull const *_Nonnull data_shards,
    uint32_t parity_count,
    uint8_t *_Nonnull const *_Nonnull parity_shards
) {
    if (block_size == 0U || block_size > 255U || parity_count == 0U || block_size + parity_count > 255U || shard_size == 0U) {
        return false;
    }
    dish_gf256_ensure_init();
    uint8_t inv_top[255 * 255];
    if (!dish_vandermonde_invert_top(block_size, inv_top)) {
        return false;
    }
    uint8_t coeffs[255];
    for (uint32_t p = 0U; p < parity_count; p++) {
        dish_vandermonde_parity_row(block_size, p, inv_top, coeffs);
        uint8_t *dst = parity_shards[p];
        memset(dst, 0, shard_size);
        for (uint32_t pos = 0U; pos < block_size; pos++) {
            dish_gf256_muladd(dst, data_shards[pos], shard_size, coeffs[pos]);
        }
    }
    return true;
}

bool dish_rs_rebuild_block_vandermonde(
    uint32_t block_size,
    size_t shard_size,
    uint8_t *_Nonnull const *_Nonnull data_shards,
    const uint8_t *present_mask,
    uint32_t parity_count,
    const uint8_t *_Nonnull const *_Nonnull parity_shards,
    const uint32_t *parity_rows
) {
    if (block_size == 0U || block_size > 255U || shard_size == 0U) {
        return false;
    }
    dish_gf256_ensure_init();

    uint32_t missing[255];
    uint32_t missing_count = 0U;
    for (uint32_t pos = 0U; pos < block_size; pos++) {
        if (present_mask[pos] == 0U) {
            missing[missing_count++] = pos;
        }
    }
    if (missing_count == 0U) {
        return true;
    }
    if (parity_count < missing_count) {
        return false;
    }

    uint8_t inv_top[255 * 255];
    if (!dish_vandermonde_invert_top(block_size, inv_top)) {
        return false;
    }

    uint8_t matrix[255 * 255];
    uint8_t coeffs[255];
    for (uint32_t r = 0U; r < missing_count; r++) {
        uint32_t parity_row = parity_rows[r];
        if (block_size + parity_row >= 255U) {
            return false;
        }
        dish_vandermonde_parity_row(block_size, parity_row, inv_top, coeffs);
        uint8_t *dst = data_shards[missing[r]];
        memcpy(dst, parity_shards[r], shard_size);
        for (uint32_t pos = 0U; pos < block_size; pos++) {
            if (present_mask[pos] != 0U) {
                dish_gf256_muladd(dst, data_shards[pos], shard_size, coeffs[pos]);
            }
        }
        for (uint32_t c = 0U; c < missing_count; c++) {
            matrix[r * missing_count + c] = coeffs[missing[c]];
        }
    }
    return dish_rs_gauss_jordan(matrix, missing, missing_count, data_shards, shard_size);
}

// MARK: - POD C Multichannel Audio Ring + Adaptive PI Clock-Drift Resampler

// 9 ms steady-state target at 48 kHz (432 frames); start playing once 10 ms (480 frames) queued.
#define DISH_AUDIO_TARGET_FRAMES 432.0
#define DISH_AUDIO_START_FRAMES 480
#define DISH_AUDIO_MAX_CHANNELS 8
#define DISH_AUDIO_RATE_MIN 0.995
#define DISH_AUDIO_RATE_MAX 1.005
#define DISH_AUDIO_PI_KP 0.000018
#define DISH_AUDIO_PI_KI 0.00000035
#define DISH_AUDIO_INTEGRAL_CLAMP 2400.0

struct DishAudioRing {
    // Immutable after creation.
    float *samples;
    uint32_t frame_capacity;
    uint32_t frame_mask;
    uint32_t channels;

    // Cache line 1: producer-owned write cursor + stats.
    __attribute__((aligned(128))) int64_t write_frame;
    int64_t overflow_count;

    // Cache line 2: wait-free discard boundary + resampling / local-mute toggles.
    __attribute__((aligned(128))) int64_t discard_before;
    int32_t resampling_enabled;
    int32_t local_muted;

    // Cache line 3: consumer-owned read cursor, PI servo state, and 4-tap history.
    __attribute__((aligned(128))) int64_t read_frame;
    int64_t underrun_count;
    bool playing;
    double frac_pos;
    double pi_integral;
    uint64_t current_rate_bits;
    float history[4 * DISH_AUDIO_MAX_CHANNELS];
    bool history_primed;
};

static inline uint64_t dish_double_to_u64(double value) {
    uint64_t bits = 0U;
    memcpy(&bits, &value, sizeof(bits));
    return bits;
}

static inline double dish_u64_to_double(uint64_t bits) {
    double value = 0.0;
    memcpy(&value, &bits, sizeof(value));
    return value;
}

static uint32_t next_power_of_two_u32(uint32_t value) {
    uint32_t p = 1U;
    while (p < value && p < (1U << 30U)) {
        p <<= 1U;
    }
    return p;
}

DishAudioRing *_Nullable dish_audio_ring_create(uint32_t frame_capacity, uint32_t channels) {
    if (channels != 2U && channels != 6U && channels != 8U) {
        channels = 2U;
    }
    uint32_t cap = next_power_of_two_u32(frame_capacity < 1024U ? 1024U : frame_capacity);
    void *ring_mem = NULL;
    if (posix_memalign(&ring_mem, 128, sizeof(DishAudioRing)) != 0 || ring_mem == NULL) {
        return NULL;
    }
    memset(ring_mem, 0, sizeof(DishAudioRing));
    DishAudioRing *ring = (DishAudioRing *)ring_mem;

    size_t sample_count = (size_t)cap * (size_t)channels;
    float *samples = (float *)calloc(sample_count, sizeof(float));
    if (samples == NULL) {
        free(ring);
        return NULL;
    }

    ring->samples = samples;
    ring->frame_capacity = cap;
    ring->frame_mask = cap - 1U;
    ring->channels = channels;
    __atomic_store_n(&ring->resampling_enabled, 1, __ATOMIC_RELAXED);
    __atomic_store_n(&ring->current_rate_bits, dish_double_to_u64(1.0), __ATOMIC_RELAXED);
    return ring;
}

void dish_audio_ring_destroy(DishAudioRing *ring) {
    free(ring->samples);
    free(ring);
}

uint32_t dish_audio_ring_write(DishAudioRing *ring, const float *samples, uint32_t frame_count) {
    if (frame_count == 0U) {
        return 0U;
    }
    int64_t written = __atomic_load_n(&ring->write_frame, __ATOMIC_RELAXED);
    int64_t read = __atomic_load_n(&ring->read_frame, __ATOMIC_ACQUIRE);
    int64_t used = written - read;
    if (used < 0) {
        used = 0;
    }
    if (used + (int64_t)frame_count > (int64_t)ring->frame_capacity) {
        __atomic_fetch_add(&ring->overflow_count, 1, __ATOMIC_RELAXED);
        return 0U;
    }

    uint32_t ch = ring->channels;
    uint32_t start = (uint32_t)((uint64_t)written & (uint64_t)ring->frame_mask);
    uint32_t first = ring->frame_capacity - start;
    if (first > frame_count) {
        first = frame_count;
    }
    memcpy(ring->samples + (size_t)start * ch, samples, (size_t)first * ch * sizeof(float));
    if (first < frame_count) {
        memcpy(ring->samples, samples + (size_t)first * ch, (size_t)(frame_count - first) * ch * sizeof(float));
    }
    __atomic_store_n(&ring->write_frame, written + (int64_t)frame_count, __ATOMIC_RELEASE);
    return frame_count;
}

static inline void ring_pop_one_frame(DishAudioRing *ring, int64_t *read_ptr, float *out_frame) {
    uint32_t ch = ring->channels;
    uint32_t idx = (uint32_t)((uint64_t)(*read_ptr) & (uint64_t)ring->frame_mask);
    memcpy(out_frame, ring->samples + (size_t)idx * ch, (size_t)ch * sizeof(float));
    (*read_ptr)++;
}

static inline void ring_shift_history(DishAudioRing *ring, const float *new_frame) {
    uint32_t ch = ring->channels;
    memmove(ring->history, ring->history + ch, (size_t)(3U * ch) * sizeof(float));
    memcpy(ring->history + (size_t)(3U * ch), new_frame, (size_t)ch * sizeof(float));
}

static inline float hermite4(float ym1, float y0, float y1, float y2, float t) {
    float c0 = y0;
    float c1 = 0.5f * (y1 - ym1);
    float c2 = ym1 - 2.5f * y0 + 2.0f * y1 - 0.5f * y2;
    float c3 = 0.5f * (y2 - ym1) + 1.5f * (y0 - y1);
    return ((c3 * t + c2) * t + c1) * t + c0;
}

static inline void ring_reset_consumer_state(DishAudioRing *ring) {
    ring->playing = false;
    ring->frac_pos = 0.0;
    ring->pi_integral = 0.0;
    __atomic_store_n(&ring->current_rate_bits, dish_double_to_u64(1.0), __ATOMIC_RELAXED);
    ring->history_primed = false;
    memset(ring->history, 0, sizeof(ring->history));
}

void dish_audio_ring_read_exact(DishAudioRing *ring, float *dst, uint32_t frame_count) {
    if (frame_count == 0U) {
        return;
    }
    uint32_t ch = ring->channels;
    size_t total_samples = (size_t)frame_count * ch;
    int64_t read = __atomic_load_n(&ring->read_frame, __ATOMIC_RELAXED);
    int64_t discard = __atomic_load_n(&ring->discard_before, __ATOMIC_ACQUIRE);
    if (read < discard) {
        read = discard;
        __atomic_store_n(&ring->read_frame, read, __ATOMIC_RELEASE);
        ring_reset_consumer_state(ring);
    }
    int64_t written = __atomic_load_n(&ring->write_frame, __ATOMIC_ACQUIRE);
    int64_t available = written - read;
    if (!ring->playing) {
        if (available < DISH_AUDIO_START_FRAMES || available < (int64_t)frame_count) {
            memset(dst, 0, total_samples * sizeof(float));
            return;
        }
        ring->playing = true;
    }
    if (available < (int64_t)frame_count) {
        if (available > 0) {
            uint32_t avail_u = (uint32_t)available;
            uint32_t start = (uint32_t)((uint64_t)read & (uint64_t)ring->frame_mask);
            uint32_t first = ring->frame_capacity - start;
            if (first > avail_u) {
                first = avail_u;
            }
            memcpy(dst, ring->samples + (size_t)start * ch, (size_t)first * ch * sizeof(float));
            if (first < avail_u) {
                memcpy(dst + (size_t)first * ch, ring->samples, (size_t)(avail_u - first) * ch * sizeof(float));
            }
            memset(dst + (size_t)avail_u * ch, 0, (size_t)(frame_count - avail_u) * ch * sizeof(float));
            __atomic_store_n(&ring->read_frame, read + available, __ATOMIC_RELEASE);
        } else {
            memset(dst, 0, total_samples * sizeof(float));
        }
        ring_reset_consumer_state(ring);
        __atomic_fetch_add(&ring->underrun_count, 1, __ATOMIC_RELAXED);
        if (__atomic_load_n(&ring->local_muted, __ATOMIC_RELAXED) != 0) {
            memset(dst, 0, total_samples * sizeof(float));
        }
        return;
    }

    uint32_t start = (uint32_t)((uint64_t)read & (uint64_t)ring->frame_mask);
    uint32_t first = ring->frame_capacity - start;
    if (first > frame_count) {
        first = frame_count;
    }
    memcpy(dst, ring->samples + (size_t)start * ch, (size_t)first * ch * sizeof(float));
    if (first < frame_count) {
        memcpy(dst + (size_t)first * ch, ring->samples, (size_t)(frame_count - first) * ch * sizeof(float));
    }
    __atomic_store_n(&ring->read_frame, read + (int64_t)frame_count, __ATOMIC_RELEASE);
    if (__atomic_load_n(&ring->local_muted, __ATOMIC_RELAXED) != 0) {
        memset(dst, 0, total_samples * sizeof(float));
    }
}

void dish_audio_ring_read_resampled(DishAudioRing *ring, float *dst, uint32_t frame_count) {
    if (__atomic_load_n(&ring->resampling_enabled, __ATOMIC_RELAXED) == 0) {
        dish_audio_ring_read_exact(ring, dst, frame_count);
        return;
    }
    if (frame_count == 0U) {
        return;
    }
    uint32_t ch = ring->channels;
    size_t total_samples = (size_t)frame_count * ch;
    int64_t read = __atomic_load_n(&ring->read_frame, __ATOMIC_RELAXED);
    int64_t discard = __atomic_load_n(&ring->discard_before, __ATOMIC_ACQUIRE);
    if (read < discard) {
        read = discard;
        __atomic_store_n(&ring->read_frame, read, __ATOMIC_RELEASE);
        ring_reset_consumer_state(ring);
    }
    int64_t written = __atomic_load_n(&ring->write_frame, __ATOMIC_ACQUIRE);
    int64_t available = written - read;
    if (!ring->playing) {
        if (available < DISH_AUDIO_START_FRAMES || available < (int64_t)frame_count + 4) {
            memset(dst, 0, total_samples * sizeof(float));
            return;
        }
        ring->playing = true;
    }

    // Emergency catch-up if extreme network stall queued > 40 ms (1920 frames):
    // jump cleanly to ~10 ms cushion so latency never silently creeps to 160 ms.
    if (available > 1920) {
        int64_t target_read = written - DISH_AUDIO_START_FRAMES;
        if (target_read > read) {
            read = target_read;
            available = written - read;
            ring->history_primed = false;
            ring->frac_pos = 0.0;
        }
    }

    // Update continuous PI clock-drift servo once per CoreAudio render quantum.
    double error = (double)available - DISH_AUDIO_TARGET_FRAMES;
    ring->pi_integral += error;
    if (ring->pi_integral > DISH_AUDIO_INTEGRAL_CLAMP) {
        ring->pi_integral = DISH_AUDIO_INTEGRAL_CLAMP;
    } else if (ring->pi_integral < -DISH_AUDIO_INTEGRAL_CLAMP) {
        ring->pi_integral = -DISH_AUDIO_INTEGRAL_CLAMP;
    }
    double rate = 1.0 + DISH_AUDIO_PI_KP * error + DISH_AUDIO_PI_KI * ring->pi_integral;
    if (rate < DISH_AUDIO_RATE_MIN) {
        rate = DISH_AUDIO_RATE_MIN;
    } else if (rate > DISH_AUDIO_RATE_MAX) {
        rate = DISH_AUDIO_RATE_MAX;
    }
    __atomic_store_n(&ring->current_rate_bits, dish_double_to_u64(rate), __ATOMIC_RELAXED);

    float temp_frame[DISH_AUDIO_MAX_CHANNELS];
    if (!ring->history_primed) {
        if (written - read < 4) {
            memset(dst, 0, total_samples * sizeof(float));
            ring_reset_consumer_state(ring);
            __atomic_fetch_add(&ring->underrun_count, 1, __ATOMIC_RELAXED);
            return;
        }
        for (int k = 0; k < 4; k++) {
            ring_pop_one_frame(ring, &read, ring->history + (size_t)k * ch);
        }
        ring->history_primed = true;
        ring->frac_pos = 0.0;
    }

    for (uint32_t out_i = 0; out_i < frame_count; out_i++) {
        while (ring->frac_pos >= 1.0) {
            if (read >= written) {
                memset(dst + (size_t)out_i * ch, 0, (size_t)(frame_count - out_i) * ch * sizeof(float));
                __atomic_store_n(&ring->read_frame, read, __ATOMIC_RELEASE);
                ring_reset_consumer_state(ring);
                __atomic_fetch_add(&ring->underrun_count, 1, __ATOMIC_RELAXED);
                if (__atomic_load_n(&ring->local_muted, __ATOMIC_RELAXED) != 0) {
                    memset(dst, 0, total_samples * sizeof(float));
                }
                return;
            }
            ring_pop_one_frame(ring, &read, temp_frame);
            ring_shift_history(ring, temp_frame);
            ring->frac_pos -= 1.0;
        }
        float t = (float)ring->frac_pos;
        float *out_row = dst + (size_t)out_i * ch;
        const float *h0 = ring->history;
        const float *h1 = ring->history + ch;
        const float *h2 = ring->history + (size_t)(2U * ch);
        const float *h3 = ring->history + (size_t)(3U * ch);
        for (uint32_t c = 0; c < ch; c++) {
            out_row[c] = hermite4(h0[c], h1[c], h2[c], h3[c], t);
        }
        ring->frac_pos += rate;
    }
    __atomic_store_n(&ring->read_frame, read, __ATOMIC_RELEASE);
    if (__atomic_load_n(&ring->local_muted, __ATOMIC_RELAXED) != 0) {
        memset(dst, 0, total_samples * sizeof(float));
    }
}

void dish_audio_ring_clear(DishAudioRing *ring) {
    int64_t target = __atomic_load_n(&ring->write_frame, __ATOMIC_ACQUIRE);
    int64_t current = __atomic_load_n(&ring->discard_before, __ATOMIC_ACQUIRE);
    while (current < target) {
        if (__atomic_compare_exchange_n(
                &ring->discard_before,
                &current,
                target,
                false,
                __ATOMIC_ACQ_REL,
                __ATOMIC_ACQUIRE
            )) {
            break;
        }
    }
}

void dish_audio_ring_reset_stopped(DishAudioRing *ring) {
    __atomic_store_n(&ring->read_frame, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&ring->write_frame, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&ring->discard_before, 0, __ATOMIC_RELEASE);
    ring_reset_consumer_state(ring);
}

void dish_audio_ring_set_resampling_enabled(DishAudioRing *ring, bool enabled) {
    __atomic_store_n(&ring->resampling_enabled, enabled ? 1 : 0, __ATOMIC_RELEASE);
}

void dish_audio_ring_set_local_muted(DishAudioRing *ring, bool muted) {
    __atomic_store_n(&ring->local_muted, muted ? 1 : 0, __ATOMIC_RELEASE);
}

bool dish_audio_ring_is_local_muted(const DishAudioRing *ring) {
    return __atomic_load_n(&ring->local_muted, __ATOMIC_ACQUIRE) != 0;
}

uint32_t dish_audio_ring_channels(const DishAudioRing *ring) {
    return ring->channels;
}

uint32_t dish_audio_ring_queued_frames(const DishAudioRing *ring) {
    int64_t read = __atomic_load_n(&ring->read_frame, __ATOMIC_ACQUIRE);
    int64_t discard = __atomic_load_n(&ring->discard_before, __ATOMIC_ACQUIRE);
    if (discard > read) {
        read = discard;
    }
    int64_t written = __atomic_load_n(&ring->write_frame, __ATOMIC_ACQUIRE);
    return written > read ? (uint32_t)(written - read) : 0U;
}

int64_t dish_audio_ring_underruns(const DishAudioRing *ring) {
    return __atomic_load_n(&ring->underrun_count, __ATOMIC_ACQUIRE);
}

int64_t dish_audio_ring_overflows(const DishAudioRing *ring) {
    return __atomic_load_n(&ring->overflow_count, __ATOMIC_ACQUIRE);
}

double dish_audio_ring_current_rate(const DishAudioRing *ring) {
    return dish_u64_to_double(__atomic_load_n(&ring->current_rate_bits, __ATOMIC_RELAXED));
}

// MARK: - macOS Real-Time Threading & Socket QoS / Batching

static mach_timebase_info_data_t g_timebase = {1, 1};
static pthread_once_t g_timebase_once = PTHREAD_ONCE_INIT;

static void init_timebase(void) {
    mach_timebase_info_data_t info;
    if (mach_timebase_info(&info) == KERN_SUCCESS && info.numer > 0 && info.denom > 0) {
        g_timebase = info;
    }
}

static uint32_t ns_to_mach_ticks_clamped(uint64_t ns) {
    pthread_once(&g_timebase_once, init_timebase);
    uint64_t ticks = (ns / g_timebase.numer) * g_timebase.denom
        + ((ns % g_timebase.numer) * g_timebase.denom) / g_timebase.numer;
    return ticks > UINT32_MAX ? UINT32_MAX : (uint32_t)ticks;
}

bool dish_enter_time_constraint(uint64_t period_ns, uint64_t computation_cap_ns) {
    if (period_ns == 0U) {
        return false;
    }
    uint64_t comp = period_ns / 2U;
    if (computation_cap_ns > 0U && comp > computation_cap_ns) {
        comp = computation_cap_ns;
    }
    thread_time_constraint_policy_data_t policy;
    policy.period = ns_to_mach_ticks_clamped(period_ns);
    policy.computation = ns_to_mach_ticks_clamped(comp);
    policy.constraint = ns_to_mach_ticks_clamped(period_ns);
    policy.preemptible = 1;
    mach_msg_type_number_t count =
        (mach_msg_type_number_t)(sizeof(thread_time_constraint_policy_data_t) / sizeof(integer_t));
    kern_return_t rc = thread_policy_set(
        pthread_mach_thread_np(pthread_self()),
        THREAD_TIME_CONSTRAINT_POLICY,
        (thread_policy_t)&policy,
        count
    );
    return rc == KERN_SUCCESS;
}

bool dish_socket_set_service_type(int fd, DishNetServiceClass service_class) {
    if (fd < 0) {
        return false;
    }
#if defined(SO_NET_SERVICE_TYPE) && defined(NET_SERVICE_TYPE_VI) && defined(NET_SERVICE_TYPE_VO)
    int val = (service_class == DISH_NET_SERVICE_VO) ? NET_SERVICE_TYPE_VO : NET_SERVICE_TYPE_VI;
    return setsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &val, (socklen_t)sizeof(val)) == 0;
#else
    (void)service_class;
    return false;
#endif
}

// macOS private-but-stable BSD batch UDP API (`<sys/socket.h>` on Darwin).
#define DISH_UDP_BATCH_MAX 32

#if defined(__APPLE__)
struct dish_msghdr_x {
    void *msg_name;
    socklen_t msg_namelen;
    struct iovec *msg_iov;
    int msg_iovlen;
    void *msg_control;
    socklen_t msg_controllen;
    int msg_flags;
    size_t msg_datalen;
};

extern ssize_t recvmsg_x(int s, struct dish_msghdr_x *msgp, u_int cnt, int flags) __attribute__((weak_import));
extern ssize_t sendmsg_x(int s, const struct dish_msghdr_x *msgp, u_int cnt, int flags) __attribute__((weak_import));
#endif

uint32_t dish_udp_recv_batch(
    int fd,
    uint8_t *buf,
    size_t stride,
    uint32_t max_msgs,
    size_t *out_lengths
) {
    if (fd < 0 || max_msgs == 0U || stride == 0U) {
        return 0U;
    }
    uint32_t count = max_msgs > DISH_UDP_BATCH_MAX ? DISH_UDP_BATCH_MAX : max_msgs;

#if defined(__APPLE__)
    if (recvmsg_x != NULL) {
        struct iovec iovs[DISH_UDP_BATCH_MAX];
        struct dish_msghdr_x hdrs[DISH_UDP_BATCH_MAX];
        for (uint32_t i = 0; i < count; i++) {
            iovs[i].iov_base = buf + (size_t)i * stride;
            iovs[i].iov_len = stride;
            memset(&hdrs[i], 0, sizeof(hdrs[i]));
            hdrs[i].msg_iov = &iovs[i];
            hdrs[i].msg_iovlen = 1;
        }
        ssize_t received = recvmsg_x(fd, hdrs, count, MSG_DONTWAIT);
        if (received > 0) {
            uint32_t n = (uint32_t)received;
            for (uint32_t i = 0; i < n; i++) {
                out_lengths[i] = hdrs[i].msg_datalen;
            }
            return n;
        }
        if (received == 0 || errno == EAGAIN || errno == EWOULDBLOCK) {
            return 0U;
        }
        // Any other error (e.g., ENOSYS): fall through to single recvfrom loop.
    }
#endif

    uint32_t received_count = 0U;
    for (uint32_t i = 0; i < count; i++) {
        ssize_t n = recvfrom(fd, buf + (size_t)i * stride, stride, MSG_DONTWAIT, NULL, NULL);
        if (n <= 0) {
            break;
        }
        out_lengths[i] = (size_t)n;
        received_count++;
    }
    return received_count;
}

uint32_t dish_udp_send_batch_ipv4(
    int fd,
    const uint8_t *buf,
    size_t stride,
    const size_t *lengths,
    uint32_t msg_count,
    const void *dest_sockaddr_in,
    uint32_t dest_len
) {
    if (fd < 0 || msg_count == 0U || stride == 0U) {
        return 0U;
    }
    uint32_t count = msg_count > DISH_UDP_BATCH_MAX ? DISH_UDP_BATCH_MAX : msg_count;

#if defined(__APPLE__)
    if (sendmsg_x != NULL) {
        struct iovec iovs[DISH_UDP_BATCH_MAX];
        struct dish_msghdr_x hdrs[DISH_UDP_BATCH_MAX];
        for (uint32_t i = 0; i < count; i++) {
            iovs[i].iov_base = (void *)(buf + (size_t)i * stride);
            iovs[i].iov_len = lengths[i];
            memset(&hdrs[i], 0, sizeof(hdrs[i]));
            hdrs[i].msg_name = (void *)dest_sockaddr_in;
            hdrs[i].msg_namelen = (socklen_t)dest_len;
            hdrs[i].msg_iov = &iovs[i];
            hdrs[i].msg_iovlen = 1;
            hdrs[i].msg_datalen = lengths[i];
        }
        ssize_t sent = sendmsg_x(fd, hdrs, count, MSG_DONTWAIT);
        if (sent > 0) {
            return (uint32_t)sent;
        }
        if (sent == 0 || (sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))) {
            return 0U;
        }
    }
#endif

    uint32_t sent_count = 0U;
    for (uint32_t i = 0; i < count; i++) {
        ssize_t n = sendto(
            fd,
            buf + (size_t)i * stride,
            lengths[i],
            MSG_DONTWAIT,
            (const struct sockaddr *)dest_sockaddr_in,
            (socklen_t)dest_len
        );
        if (n < 0) {
            break;
        }
        sent_count++;
    }
    return sent_count;
}
