// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Lock-free C11 atomics, 128-byte cache-line-padded atomic storage,
// SIMD GF(2^8) Reed-Solomon kernels (NEON vqtbl1q_u8 / SSSE3 / AVX2),
// POD C lock-free multichannel audio ring with adaptive PI fractional
// clock-drift resampling (zero Swift ARC / exclusivity inside CoreAudio RT),
// macOS THREAD_TIME_CONSTRAINT_POLICY, SO_NET_SERVICE_TYPE, and recvmsg_x
// batch UDP receive.

#ifndef DISH_ATOMICS_H
#define DISH_ATOMICS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#pragma clang assume_nonnull begin

// MARK: - C11 Atomic Primitives

static inline int64_t dish_atomic_load(const int64_t *word) {
    return __atomic_load_n(word, __ATOMIC_ACQUIRE);
}

static inline int64_t dish_atomic_load_relaxed(const int64_t *word) {
    return __atomic_load_n(word, __ATOMIC_RELAXED);
}

static inline int64_t dish_atomic_load_seq_cst(const int64_t *word) {
    return __atomic_load_n(word, __ATOMIC_SEQ_CST);
}

static inline void dish_atomic_store(int64_t *word, int64_t value) {
    __atomic_store_n(word, value, __ATOMIC_RELEASE);
}

static inline void dish_atomic_store_relaxed(int64_t *word, int64_t value) {
    __atomic_store_n(word, value, __ATOMIC_RELAXED);
}

static inline void dish_atomic_store_seq_cst(int64_t *word, int64_t value) {
    __atomic_store_n(word, value, __ATOMIC_SEQ_CST);
}

/// Adds `delta` and returns the value before it.
static inline int64_t dish_atomic_fetch_add(int64_t *word, int64_t delta) {
    return __atomic_fetch_add(word, delta, __ATOMIC_ACQ_REL);
}

static inline int64_t dish_atomic_fetch_add_relaxed(int64_t *word, int64_t delta) {
    return __atomic_fetch_add(word, delta, __ATOMIC_RELAXED);
}

/// Stores `value` and returns the value before it.
static inline int64_t dish_atomic_exchange(int64_t *word, int64_t value) {
    return __atomic_exchange_n(word, value, __ATOMIC_ACQ_REL);
}

/// Stores `desired` only while the word holds `expected`; true when it did.
static inline bool dish_atomic_compare_exchange(int64_t *word, int64_t expected, int64_t desired) {
    return __atomic_compare_exchange_n(word, &expected, desired, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

/// Sequentially consistent CAS on success, relaxed on failure (Vyukov ring claim).
static inline bool dish_atomic_compare_exchange_seq_cst(int64_t *word, int64_t expected, int64_t desired) {
    return __atomic_compare_exchange_n(word, &expected, desired, false, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED);
}

/// Zeroes `len` bytes at `ptr` in a way the compiler cannot optimize away.
static inline void dish_secure_zero(void *ptr, size_t len) {
    volatile uint8_t *bytes = (volatile uint8_t *)ptr;
    for (size_t i = 0; i < len; i++) {
        bytes[i] = 0U;
    }
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
}

/// The 32-bit flag a gate takes: acquire when it wins, relaxed when it loses.
static inline bool dish_atomic_compare_exchange_i32(int32_t *word, int32_t expected, int32_t desired) {
    return __atomic_compare_exchange_n(word, &expected, desired, false, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED);
}

static inline int32_t dish_atomic_load_i32(const int32_t *word) {
    return __atomic_load_n(word, __ATOMIC_ACQUIRE);
}

static inline int32_t dish_atomic_load_relaxed_i32(const int32_t *word) {
    return __atomic_load_n(word, __ATOMIC_RELAXED);
}

static inline void dish_atomic_store_i32(int32_t *word, int32_t value) {
    __atomic_store_n(word, value, __ATOMIC_RELEASE);
}

/// Adds `delta` and returns the value before it.
static inline int32_t dish_atomic_fetch_add_i32(int32_t *word, int32_t delta) {
    return __atomic_fetch_add(word, delta, __ATOMIC_ACQ_REL);
}

/// Orders the loads before it ahead of every load and store after it.
static inline void dish_atomic_fence_acquire(void) {
    __atomic_thread_fence(__ATOMIC_ACQUIRE);
}

/// Orders the loads and stores before it ahead of every store after it.
static inline void dish_atomic_fence_release(void) {
    __atomic_thread_fence(__ATOMIC_RELEASE);
}

/// Full sequential-consistency barrier (Dekker store-load ordering).
static inline void dish_atomic_fence_seq_cst(void) {
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
}

/// Allocates a 128-byte cache-line-aligned 64-bit atomic word initialized to `initial`
/// to prevent false sharing on Apple Silicon (`hw.cachelinesize == 128`).
int64_t *dish_atomic_alloc_padded(int64_t initial);

/// Frees a word allocated with `dish_atomic_alloc_padded`.
void dish_atomic_free_padded(int64_t *word);

// MARK: - SIMD GF(2^8) Reed-Solomon Kernel (Polynomial 0x11D)

/// Multiply `lhs * rhs` in GF(2^8) over polynomial 0x11D.
uint8_t dish_gf256_mul(uint8_t lhs, uint8_t rhs);

/// Multiplicative inverse in GF(2^8). Precondition: `value != 0`.
uint8_t dish_gf256_inv(uint8_t value);

/// Accumulate `dst[i] ^= gf256_mul(coeff, src[i])` for `i in 0..<length`
/// using NEON `vqtbl1q_u8` on Apple Silicon or SSSE3/AVX2 on x86-64.
void dish_gf256_muladd(uint8_t *dst, const uint8_t *src, size_t length, uint8_t coeff);

/// Scale `dst[i] = gf256_mul(coeff, dst[i])` in place for `i in 0..<length`.
void dish_gf256_scale(uint8_t *dst, size_t length, uint8_t coeff);

/// XOR `dst[i] ^= src[i]` for `i in 0..<length`.
void dish_gf256_xor(uint8_t *dst, const uint8_t *src, size_t length);

/// Rebuilds `missing_count` lost data shards in place inside a contiguous shard
/// matrix using Cauchy RS over GF(2^8) (`0x11D`) with SIMD `dish_gf256_muladd`.
///
/// - `data_shards`: array of `block_size` pointers (each `shard_size` bytes);
///   present shards hold valid data (zero-padded to `shard_size`), missing
///   shards are written in place.
/// - `present_mask`: `block_size` bytes (`1` = present, `0` = missing).
/// - `parity_shards`: array of `parity_count` pointers (each `shard_size` bytes).
/// - `parity_rows`: Cauchy row index for each entry in `parity_shards`.
/// - Returns `true` on recovery, `false` if insufficient shards or singular.
bool dish_rs_rebuild_block(
    uint32_t block_size,
    size_t shard_size,
    uint8_t *_Nonnull const *_Nonnull data_shards,
    const uint8_t *present_mask,
    uint32_t parity_count,
    const uint8_t *_Nonnull const *_Nonnull parity_shards,
    const uint32_t *parity_rows
);

/// Encodes `parity_count` systematic Vandermonde RS parity shards over GF(2^8)
/// (polynomial 0x11D, Luigi Rizzo / Sunshine / Moonlight systematic layout)
/// from `block_size` data shards using SIMD `dish_gf256_muladd`.
bool dish_rs_encode_parity_vandermonde(
    uint32_t block_size,
    size_t shard_size,
    const uint8_t *_Nonnull const *_Nonnull data_shards,
    uint32_t parity_count,
    uint8_t *_Nonnull const *_Nonnull parity_shards
);

/// Rebuilds lost data shards in place using the systematic Vandermonde RS matrix
/// over GF(2^8) (polynomial 0x11D, Luigi Rizzo / Sunshine / Moonlight layout)
/// with SIMD `dish_gf256_muladd` / `dish_gf256_scale`.
///
/// - `parity_rows`: 0-based parity shard index (`0 ..< total_parity`, corresponding
///   to global systematic row `block_size + parity_row`).
bool dish_rs_rebuild_block_vandermonde(
    uint32_t block_size,
    size_t shard_size,
    uint8_t *_Nonnull const *_Nonnull data_shards,
    const uint8_t *present_mask,
    uint32_t parity_count,
    const uint8_t *_Nonnull const *_Nonnull parity_shards,
    const uint32_t *parity_rows
);

// MARK: - POD C Multichannel Audio Ring + Adaptive PI Clock-Drift Resampler

typedef struct DishAudioRing DishAudioRing;

/// Creates a cache-line-padded lock-free SPSC audio ring supporting 2, 6 (5.1),
/// or 8 (7.1) channels of 48 kHz Float32 PCM with adaptive PI fractional clock-
/// drift resampling targeting ~9 ms steady-state cushion (432 frames @ 48 kHz).
DishAudioRing *_Nullable dish_audio_ring_create(uint32_t frame_capacity, uint32_t channels);

/// Destroys a ring created with `dish_audio_ring_create`.
void dish_audio_ring_destroy(DishAudioRing *ring);

/// Producer (decode queue): appends `frame_count` interleaved frames.
/// Returns the number of frames written (drops overflow to bound latency).
uint32_t dish_audio_ring_write(DishAudioRing *ring, const float *samples, uint32_t frame_count);

/// Consumer (CoreAudio RT thread): fills `frame_count` interleaved frames with
/// zero locks, zero heap allocations, zero Swift ARC/exclusivity checks, and
/// continuous PI fractional clock-drift resampling (`0.995..1.005`).
void dish_audio_ring_read_resampled(DishAudioRing *ring, float *dst, uint32_t frame_count);

/// Consumer (non-resampled exact copy for deterministic unit tests).
void dish_audio_ring_read_exact(DishAudioRing *ring, float *dst, uint32_t frame_count);

/// Wait-free discard safe while CoreAudio is pulling from `ring`.
void dish_audio_ring_clear(DishAudioRing *ring);

/// Resets indices and PI state while the audio unit is stopped.
void dish_audio_ring_reset_stopped(DishAudioRing *ring);

/// Enables or disables PI drift resampling (enabled by default).
void dish_audio_ring_set_resampling_enabled(DishAudioRing *ring, bool enabled);

/// Wait-free local mute toggle: ring keeps advancing and tracking PI drift with
/// zero underruns while zeroing the CoreAudio output buffer (`APP-EDGE-14`).
void dish_audio_ring_set_local_muted(DishAudioRing *ring, bool muted);
bool dish_audio_ring_is_local_muted(const DishAudioRing *ring);

uint32_t dish_audio_ring_channels(const DishAudioRing *ring);
uint32_t dish_audio_ring_queued_frames(const DishAudioRing *ring);
int64_t dish_audio_ring_underruns(const DishAudioRing *ring);
int64_t dish_audio_ring_overflows(const DishAudioRing *ring);
double dish_audio_ring_current_rate(const DishAudioRing *ring);

// MARK: - macOS Real-Time Threading & Socket QoS / Batching

typedef enum DishNetServiceClass {
    DISH_NET_SERVICE_VI = 0, // Interactive Video (media lane, WMM AC_VI)
    DISH_NET_SERVICE_VO = 1  // Interactive Voice / Control / Input (WMM AC_VO)
} DishNetServiceClass;

/// Applies `THREAD_TIME_CONSTRAINT_POLICY` to the calling thread for a
/// periodic workload of `period_ns` with computation budget capped at
/// `computation_cap_ns`. Returns true when the kernel accepts the policy.
bool dish_enter_time_constraint(uint64_t period_ns, uint64_t computation_cap_ns);

/// Sets macOS `SO_NET_SERVICE_TYPE` (`NET_SERVICE_TYPE_VI` or `NET_SERVICE_TYPE_VO`)
/// for Wi-Fi WMM AC_VI / AC_VO priority on the given socket fd.
bool dish_socket_set_service_type(int fd, DishNetServiceClass service_class);

/// Receives up to `max_msgs` non-blocking UDP datagrams in a single `recvmsg_x`
/// syscall (falling back cleanly to `recvfrom` if unavailable). Each datagram i
/// is written to `buf + i * stride` and its byte length to `out_lengths[i]`.
/// Returns the number of datagrams received (`0` when `EAGAIN`/`EWOULDBLOCK`).
uint32_t dish_udp_recv_batch(
    int fd,
    uint8_t *buf,
    size_t stride,
    uint32_t max_msgs,
    size_t *out_lengths
);

/// Sends up to `msg_count` non-blocking UDP datagrams to one IPv4 destination
/// in a single `sendmsg_x` syscall (falling back cleanly to `sendto`).
uint32_t dish_udp_send_batch_ipv4(
    int fd,
    const uint8_t *buf,
    size_t stride,
    const size_t *lengths,
    uint32_t msg_count,
    const void *dest_sockaddr_in,
    uint32_t dest_len
);

#pragma clang assume_nonnull end

#endif
