// ============================================================================
// Micro-benchmark: single-pair sorted multiset intersection with HIP on an AMD GPU.
//
// Native baseline for the AMD RX 9070 XT. It is a line-by-line port of our CUDA port
// (cuda_2phase_optimized/main.cu with the 512 x 15 kernels of tile_ablation_kernels.cuh),
// which is itself the CUDA counterpart of the WGSL kernels the library runs in Chrome:
//   DPI       256 threads per block, every wavefront searches one merge-path diagonal
//             (balanced_path_biased.wgsl)
//   Lookback  512 threads x 15 values per block (7,680 keys), keys and sentinels in shared
//             memory, wavefront-shuffle scan, Decoupled Lookback by wavefront 0, results
//             compacted in shared memory and written contiguously
//             (set_availability_decoupled_lookback.wgsl)
// The only changes from the CUDA port: HIP runtime calls, the wavefront operations of
// wave_ops.h, and the wavefront size as a template parameter (32 on RDNA, 64 on CDNA)
// where the CUDA port assumes 32-lane warps. __launch_bounds__ gives the compiler the real
// block size, since hip-clang otherwise compiles every kernel for 1,024 threads.
//
// Protocol, the same as the CUDA port and the Chrome micro-benchmark:
//   --preheat-ms of unrelated GPU work (the workload of src/gpu_preheat.wgsl), then
//   --warmup runs, then --iters timed runs. The lookback state and the count are zeroed
//   before every run. GPU kernel time per run = DPI + Lookback, each between two hipEvents.
//   span_ms is the time from the first to the last of these events (it includes the gap between the kernels).
// Every timed run is printed in a [micro-result] JSON line.
//
// Build (Windows, AMD HIP SDK):  powershell -ExecutionPolicy Bypass -File hip_port\build_hip_win.ps1
// Build (Linux, ROCm):           bash hip_port/build_hip_linux.sh
// Run:  set_intersection_hip --fileA public/data/A_128e6.bin --fileB public/data/B_128e6.bin --preheat-ms 1000
// ============================================================================

#include <hip/hip_runtime.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <cmath>
#include <chrono>
#include <vector>
#include <algorithm>
#include <string>

#include "wave_ops.h"
#include "bench_common.h"

#define HIP_CHECK(call) do { \
    hipError_t err_ = (call); \
    if (err_ != hipSuccess) { \
        fprintf(stderr, "HIP error at %s:%d: %s\n", __FILE__, __LINE__, hipGetErrorString(err_)); \
        exit(1); \
    } \
} while (0)

// ============================================================================
// Constants (compute_diagonals_vt12.cuh, multiset_intersection_sentinel_lookback.cuh)
// ============================================================================
constexpr uint32_t VT        = 15;     // values per thread of the Lookback kernel
constexpr uint32_t DPI_NT    = 256;    // threads per DPI block
constexpr uint32_t STAR_MASK  = 0x80000000u;
constexpr uint32_t INDEX_MASK = 0x7FFFFFFFu;

constexpr uint32_t NEG_INF = 0x00000000u;
constexpr uint32_t POS_INF = 0xFFFFFFFFu;

constexpr uint32_t STATUS_NOT_READY = 0u;
constexpr uint32_t STATUS_PARTIAL   = 1u;
constexpr uint32_t STATUS_INCLUSIVE = 2u;
constexpr uint32_t STATUS_SHIFT     = 30u;
constexpr uint32_t VALUE_MASK_LB    = 0x3FFFFFFFu;

__device__ __forceinline__ int i32min(int a, int b) { return a < b ? a : b; }
__device__ __forceinline__ int i32max(int a, int b) { return a > b ? a : b; }
__device__ __forceinline__ uint32_t u32min(uint32_t a, uint32_t b) { return a < b ? a : b; }
__device__ __forceinline__ uint32_t u32max(uint32_t a, uint32_t b) { return a > b ? a : b; }

__device__ __forceinline__ uint32_t pack_a(uint32_t a_idx, bool star) { return star ? (a_idx | STAR_MASK) : a_idx; }
__device__ __forceinline__ uint32_t pack_state(uint32_t flag, uint32_t value) { return (flag << STATUS_SHIFT) | (value & VALUE_MASK_LB); }
__device__ __forceinline__ uint32_t unpack_flag(uint32_t packed) { return packed >> STATUS_SHIFT; }
__device__ __forceinline__ uint32_t unpack_value(uint32_t packed) { return packed & VALUE_MASK_LB; }

// ============================================================================
// Biased binary search and balanced-path adjustment in global memory (DPI kernel)
// ============================================================================
__device__ __forceinline__
uint32_t get_biased_search_levels(uint32_t partition_size) {
    if (partition_size >= 512) return 4;
    if (partition_size >= 128) return 3;
    if (partition_size >= 32)  return 2;
    if (partition_size >= 16)  return 1;
    return 0;
}

__device__ __forceinline__
void binary_search_step(const uint32_t* __restrict__ X, uint32_t& lo, uint32_t& hi, uint32_t key, uint32_t shift) {
    if (lo >= hi) return;
    uint32_t scale = (1u << shift) - 1u;
    uint32_t mid = (lo + scale * hi) >> shift;
    if (X[mid] < key) lo = mid + 1; else hi = mid;
}

// Biased lower_bound in [0, end_exclusive)
__device__ __forceinline__
uint32_t biased_lower_bound(const uint32_t* __restrict__ X, uint32_t end_exclusive, uint32_t key, uint32_t levels) {
    uint32_t lo = 0, hi = end_exclusive;
    if (levels >= 4 && lo < hi) binary_search_step(X, lo, hi, key, 9);
    if (levels >= 3 && lo < hi) binary_search_step(X, lo, hi, key, 7);
    if (levels >= 2 && lo < hi) binary_search_step(X, lo, hi, key, 5);
    if (levels >= 1 && lo < hi) binary_search_step(X, lo, hi, key, 4);
    while (lo < hi) { binary_search_step(X, lo, hi, key, 1); }
    return lo;
}

__device__ __forceinline__
uint32_t upper_bound_b(const uint32_t* __restrict__ B, uint32_t range_begin, uint32_t range_end, uint32_t key) {
    uint32_t lo = range_begin, hi = range_end;
    while (lo < hi) {
        uint32_t mid = (lo + hi) >> 1;
        if (B[mid] <= key) lo = mid + 1; else hi = mid;
    }
    return lo;
}

__device__
void balanced_adjust(const uint32_t* __restrict__ A, const uint32_t* __restrict__ B,
                     uint32_t a_count, uint32_t b_count, uint32_t diag, uint32_t p_in,
                     uint32_t partition_size, uint32_t& out_packed_a, uint32_t& out_b_index) {
    uint32_t p = u32min(p_in, diag);
    uint32_t a_index = p;
    uint32_t b_index = diag - p;
    bool star = false;

    if (b_index < b_count) {
        uint32_t x = B[b_index];
        uint32_t levels = get_biased_search_levels(partition_size);
        uint32_t a_start = biased_lower_bound(A, a_index, x, levels);
        uint32_t b_start = biased_lower_bound(B, b_index, x, levels);

        uint32_t a_run = a_index - a_start;
        uint32_t b_run = b_index - b_start;
        uint32_t x_count = a_run + b_run;

        uint32_t b_advance = u32max(x_count >> 1, x_count - a_run);

        uint32_t b_end_hint = u32min(b_count, b_start + b_advance + 1);
        b_end_hint = u32max(b_end_hint, u32min(b_count, b_index + 1));

        uint32_t b_run_end = upper_bound_b(B, b_index, b_end_hint, x);
        uint32_t actual_b_run = b_run_end - b_start;

        b_advance = u32min(b_advance, actual_b_run);
        uint32_t a_advance = x_count - b_advance;

        bool round_up = (a_advance == b_advance + 1) && (b_advance < actual_b_run);

        a_index = a_start + a_advance;
        b_index = diag - a_index;
        star = round_up;
    }

    out_packed_a = pack_a(a_index, star);
    out_b_index = b_index;
}

// ============================================================================
// Kernel 1: DPI. Every wavefront of a 256-thread block searches one diagonal of spacing NV
// with shuffles and a ballot; lane 0 then applies the balanced-path adjustment.
// Launch: <<<ceil(num_wg / (256 / WS)), 256>>>
// ============================================================================
template <uint32_t NV, int WS>
__global__ __launch_bounds__(DPI_NT)
void dpi_kernel(const uint32_t* __restrict__ A,
                const uint32_t* __restrict__ B,
                uint32_t* __restrict__ dpi,
                uint32_t a_length,
                uint32_t b_length,
                uint32_t num_wg) {
    constexpr uint32_t WAVES = DPI_NT / WS;
    const uint32_t wave = threadIdx.x / WS;
    const uint32_t lane = threadIdx.x % WS;
    const uint32_t k = blockIdx.x * WAVES + wave;

    if (k == 0 && lane == 0) {
        dpi[0] = pack_a(0, false);
        dpi[num_wg + 1] = 0;
        dpi[num_wg] = pack_a(a_length, false);
        dpi[num_wg + num_wg + 1] = b_length;
    }

    if (k == 0 || k >= num_wg) return;

    uint32_t diag_u = NV * k;
    int combined_index = (int)diag_u;
    int n_a = (int)a_length;
    int n_b = (int)b_length;

    int x_top = 0, y_top = 0, x_bottom = 0, y_bottom = 0;
    if (lane == 0) {
        x_top    = i32min(combined_index, n_a);
        y_top    = i32max(0, combined_index - n_a);
        x_bottom = i32max(0, combined_index - n_b);
        y_bottom = i32min(combined_index, n_b);
    }
    x_top    = wave_shfl(x_top, 0, WS);
    y_top    = wave_shfl(y_top, 0, WS);
    x_bottom = wave_shfl(x_bottom, 0, WS);
    y_bottom = wave_shfl(y_bottom, 0, WS);

    int thread_offset = (int)lane - WS / 2;
    uint32_t found_x = 0;
    bool found = false;

    while (!found) {
        int current_x = x_top - ((x_top - x_bottom) >> 1) - thread_offset;
        int current_y = y_top + ((y_bottom - y_top) >> 1) + thread_offset;

        uint32_t r;
        if (current_x > n_a || current_y < 0) {
            r = 0;
        } else if (current_y >= n_b || current_x < 1) {
            r = 1;
        } else {
            r = (A[(uint32_t)(current_x - 1)] <= B[(uint32_t)current_y]) ? 1u : 0u;
        }

        uint32_t prev_r = wave_shfl_up(r, 1, WS);
        bool is_boundary = (lane > 0) && (r != prev_r);
        lanemask_t boundary_ballot = wave_ballot(is_boundary);

        if (boundary_ballot != 0) {
            int boundary_lane = wave_first_lane(boundary_ballot);
            found_x = wave_shfl((uint32_t)current_x, boundary_lane, WS);
            found = true;
        } else {
            uint32_t r_last = wave_shfl(r, WS - 1, WS);
            int mid_x = wave_shfl(current_x, WS / 2, WS);
            int mid_y = wave_shfl(current_y, WS / 2, WS);
            if (r_last != 0) {
                x_bottom = mid_x;
                y_bottom = mid_y;
            } else {
                x_top = mid_x;
                y_top = mid_y;
            }
        }
    }

    if (lane == 0) {
        uint32_t out_packed_a, out_b_index;
        balanced_adjust(A, B, a_length, b_length, diag_u, found_x, NV, out_packed_a, out_b_index);
        dpi[k] = out_packed_a;
        dpi[k + num_wg + 1] = out_b_index;
    }
}

// ============================================================================
// Local searches in shared memory, with the +1 offset of the leading sentinel
// ============================================================================
__device__ __forceinline__
uint32_t lower_bound_local_a(const uint32_t* keys_shared, uint32_t end_exclusive, uint32_t key) {
    uint32_t lo = 0, hi = end_exclusive;
    while (lo < hi) {
        uint32_t mid = (lo + hi) >> 1;
        if (keys_shared[mid + 1] < key) lo = mid + 1; else hi = mid;
    }
    return lo;
}

__device__ __forceinline__
uint32_t lower_bound_local_b(const uint32_t* keys_shared, uint32_t b_start, uint32_t end_exclusive, uint32_t key) {
    uint32_t lo = 0, hi = end_exclusive;
    while (lo < hi) {
        uint32_t mid = (lo + hi) >> 1;
        if (keys_shared[b_start + mid + 1] < key) lo = mid + 1; else hi = mid;
    }
    return lo;
}

__device__ __forceinline__
uint32_t upper_bound_local_b(const uint32_t* keys_shared, uint32_t b_start, uint32_t range_begin,
                             uint32_t range_end, uint32_t key) {
    uint32_t lo = range_begin, hi = range_end;
    while (lo < hi) {
        uint32_t mid = (lo + hi) >> 1;
        if (keys_shared[b_start + mid + 1] <= key) lo = mid + 1; else hi = mid;
    }
    return lo;
}

__device__ __forceinline__
uint32_t merge_path_local(const uint32_t* keys_shared, uint32_t a_count, uint32_t b_start,
                          uint32_t b_count, uint32_t diag) {
    uint32_t lo = (diag > b_count) ? (diag - b_count) : 0;
    uint32_t hi = u32min(diag, a_count);
    while (lo < hi) {
        uint32_t mid = (lo + hi) >> 1;
        uint32_t a_key = keys_shared[mid + 1];
        uint32_t b_key = keys_shared[b_start + diag - mid];
        if (a_key <= b_key) lo = mid + 1; else hi = mid;
    }
    return lo;
}

__device__
void balanced_path_local_sentinel(const uint32_t* keys_shared, uint32_t a_count, uint32_t b_start,
                                  uint32_t b_count, int diag, uint32_t& out_a_index, uint32_t& out_star) {
    uint32_t diag_u = (uint32_t)i32max(0, diag);

    if (diag_u == 0) { out_a_index = 0; out_star = 0; return; }
    if (diag_u >= a_count + b_count) { out_a_index = a_count; out_star = 0; return; }

    uint32_t p = merge_path_local(keys_shared, a_count, b_start, b_count, diag_u);

    uint32_t a_index = p;
    uint32_t b_index = diag_u - p;
    uint32_t star = 0;

    if (b_index < b_count) {
        uint32_t x = keys_shared[b_start + b_index + 1];
        uint32_t a_start_pos = lower_bound_local_a(keys_shared, a_index, x);
        uint32_t b_start_pos = lower_bound_local_b(keys_shared, b_start, b_index, x);

        uint32_t a_run = a_index - a_start_pos;
        uint32_t b_run = b_index - b_start_pos;
        uint32_t x_count = a_run + b_run;
        uint32_t b_advance = u32max(x_count >> 1, x_count - a_run);
        uint32_t b_end_hint = u32min(b_count, b_start_pos + b_advance + 1);
        b_end_hint = u32max(b_end_hint, u32min(b_count, b_index + 1));
        uint32_t b_run_end = upper_bound_local_b(keys_shared, b_start, b_index, b_end_hint, x);
        uint32_t actual_b_run = b_run_end - b_start_pos;
        b_advance = u32min(b_advance, actual_b_run);
        uint32_t a_advance = x_count - b_advance;

        bool round_up = (a_advance == b_advance + 1) && (b_advance < actual_b_run);
        star = round_up ? 1u : 0u;
        a_index = a_start_pos + a_advance;
    }

    out_a_index = a_index;
    out_star = star;
}

// Serial intersection of one thread's VT merge steps (ModernGPU style)
__device__
uint32_t serial_intersection(const uint32_t* keys_shared, uint32_t a_begin, uint32_t a_end,
                             uint32_t b_begin, uint32_t b_end, uint32_t star, uint32_t b_adjust,
                             bool extended, uint32_t results[VT]) {
    uint32_t commit = 0;
    uint32_t a_idx = a_begin;
    uint32_t b_idx = b_begin;

    int end_diag = (int)a_begin + (int)b_begin + (int)VT - (int)star - (int)b_adjust;
    if (!extended) {
        end_diag = i32min(end_diag, (int)a_end + (int)b_end);
    }

    const uint32_t min_iterations = VT / 2;

    uint32_t a_key = keys_shared[a_idx + 1];
    uint32_t b_key = keys_shared[b_idx + 1];

    #pragma unroll
    for (uint32_t i = 0; i < VT; i++) {
        bool test;
        if (extended) {
            test = (i < min_iterations) || ((int)a_idx + (int)b_idx < end_diag);
        } else {
            test = ((int)a_idx + (int)b_idx < end_diag) && (a_idx < a_end) && (b_idx < b_end);
        }

        if (!test) break;

        results[i] = a_key;

        bool pA = a_key < b_key;
        bool pB = b_key < a_key;

        if (pA == pB) {
            commit |= (1u << i);
        }

        a_idx += pB ? 0u : 1u;
        b_idx += pA ? 0u : 1u;

        a_key = keys_shared[a_idx + 1];
        b_key = keys_shared[b_idx + 1];
    }

    return commit;
}

// Decoupled Lookback by wavefront 0: each lane reads one of the WS nearest predecessors, the
// nearest inclusive one ends the window, and the wavefront sums the values up to it.
// Returns the exclusive prefix to every lane.
template <int WS>
__device__
uint32_t wave_lookback(uint32_t* __restrict__ state, uint32_t wg_id, uint32_t local_total, uint32_t lane) {
    if (wg_id == 0) {
        if (lane == 0) atomicExch(&state[0], pack_state(STATUS_INCLUSIVE, local_total));
        return 0;
    }

    if (lane == 0) {
        __threadfence();
        atomicExch(&state[wg_id], pack_state(STATUS_PARTIAL, local_total));
    }

    uint32_t running_sum = 0;
    int window = (int)wg_id - 1;

    while (true) {
        int idx = window - (int)lane;
        uint32_t pred = pack_state(STATUS_INCLUSIVE, 0);
        if (idx >= 0) {
            do {
                pred = atomicAdd(&state[(uint32_t)idx], 0u);
            } while (unpack_flag(pred) == STATUS_NOT_READY);
        }

        lanemask_t inclusive = wave_ballot(unpack_flag(pred) == STATUS_INCLUSIVE);
        uint32_t stop = inclusive ? (uint32_t)wave_first_lane(inclusive) : (uint32_t)(WS - 1);
        uint32_t value = (lane <= stop) ? unpack_value(pred) : 0u;

        #pragma unroll
        for (int offset = WS / 2; offset > 0; offset >>= 1)
            value += wave_shfl_xor(value, offset, WS);

        running_sum += value;
        if (inclusive) break;
        window -= WS;
    }

    if (lane == 0) {
        __threadfence();
        atomicExch(&state[wg_id], pack_state(STATUS_INCLUSIVE, running_sum + local_total));
    }
    return running_sum;
}

// ============================================================================
// Kernel 2: intersection with Decoupled Lookback (NT threads x VT values per block)
// Launch: <<<num_wg, NT>>>
// ============================================================================
template <uint32_t NT, int WS>
__global__ __launch_bounds__(NT)
void lookback_kernel(const uint32_t* __restrict__ A,
                     const uint32_t* __restrict__ B,
                     const uint32_t* __restrict__ dpi,
                     uint32_t* __restrict__ state,
                     uint32_t* __restrict__ output,
                     uint32_t* __restrict__ total_count,
                     uint32_t a_length,
                     uint32_t b_length,
                     uint32_t num_wg_total) {
    constexpr uint32_t NV = NT * VT;
    constexpr uint32_t NWAVES = NT / WS;
    static_assert(NWAVES <= (uint32_t)WS, "the wavefront totals must fit in one wavefront");

    // Keys with four sentinels and the slack the serial merge may read past them.
    __shared__ uint32_t keys_shared[NV + VT + 6];
    __shared__ uint32_t shared_scan[NWAVES];
    __shared__ uint32_t s_a0, s_b0;
    __shared__ uint32_t s_a_count, s_b_count, s_b_start;
    __shared__ uint32_t s_extended, s_bit0;
    __shared__ uint32_t s_exclusive_prefix;

    const uint32_t tid = threadIdx.x;
    const uint32_t block = blockIdx.x;

    if (block >= num_wg_total) return;

    // Step 1: Read partition boundaries from DPI
    if (tid == 0) {
        uint32_t bp0 = dpi[block];
        uint32_t bp1 = dpi[block + 1];

        uint32_t a0 = bp0 & INDEX_MASK;
        uint32_t a1 = bp1 & INDEX_MASK;

        uint32_t bit0 = (bp0 & STAR_MASK) ? 1u : 0u;
        uint32_t bit1 = (bp1 & STAR_MASK) ? 1u : 0u;

        uint32_t b0 = dpi[num_wg_total + 1 + block] + bit0;
        uint32_t b1 = dpi[num_wg_total + 1 + block + 1] + bit1;

        uint32_t a_count2 = a1 - a0;
        uint32_t b_count2 = b1 - b0;
        uint32_t ext = (a1 < a_length && b1 < b_length) ? 1u : 0u;

        s_a0 = a0;
        s_b0 = b0;
        s_a_count = a_count2;
        s_b_count = b_count2;
        s_b_start = a_count2 + 2u + ext;
        s_extended = ext;
        s_bit0 = bit0;
    }
    __syncthreads();

    const uint32_t a0 = s_a0;
    const uint32_t b0 = s_b0;
    const uint32_t a_count2 = s_a_count;
    const uint32_t b_count2 = s_b_count;
    const uint32_t b_start = s_b_start;
    const bool extended = (s_extended != 0);
    const uint32_t bit0 = s_bit0;

    // Step 2: Load data into shared memory with sentinels
    const uint32_t a_load_count = a_count2 + (extended ? 1u : 0u);
    const uint32_t b_load_count = b_count2 + (extended ? 1u : 0u);

    if (tid == 0) {
        keys_shared[0] = NEG_INF;
        keys_shared[a_load_count + 1] = POS_INF;
        keys_shared[b_start] = NEG_INF;
        keys_shared[b_start + b_load_count + 1] = POS_INF;
    }

    for (uint32_t i = tid; i < a_load_count; i += NT)
        keys_shared[i + 1] = A[a0 + i];
    for (uint32_t i = tid; i < b_load_count; i += NT)
        keys_shared[b_start + i + 1] = B[b0 + i];
    __syncthreads();

    // Step 3: Each thread finds its starting position
    const uint32_t partition_size = a_count2 + b_count2;
    const int diag_start = (int)(VT * tid) - (int)bit0;
    const int diag = i32min(diag_start, (int)partition_size);

    uint32_t a0tid, star;
    balanced_path_local_sentinel(keys_shared, a_count2, b_start, b_count2, diag, a0tid, star);

    const int b0tid_true = (int)(VT * tid) + (int)star - (int)a0tid - (int)bit0;
    const uint32_t b_adjust = (uint32_t)i32max(0, -b0tid_true);
    const uint32_t b0tid = (uint32_t)i32max(0, b0tid_true);

    // Step 4: Serial set intersection
    uint32_t results[VT];
    const uint32_t commit = serial_intersection(keys_shared, a0tid, a_count2, b_start + b0tid,
                                                b_start + b_count2, star, b_adjust, extended, results);

    // Step 5: Block exclusive scan: a shuffle scan in every wavefront, then every wavefront
    // scans the wavefront totals and picks its own prefix.
    const uint32_t local_count = __popc(commit);
    const uint32_t lane = tid % WS;
    const uint32_t wave = tid / WS;
    uint32_t x = local_count;
    #pragma unroll
    for (uint32_t offset = 1; offset < (uint32_t)WS; offset <<= 1) {
        uint32_t y = wave_shfl_up(x, offset, WS);
        if (lane >= offset) x += y;
    }
    if (lane == WS - 1) shared_scan[wave] = x;
    __syncthreads();

    uint32_t w = (lane < NWAVES) ? shared_scan[lane] : 0u;
    #pragma unroll
    for (uint32_t offset = 1; offset < (uint32_t)WS; offset <<= 1) {
        uint32_t y = wave_shfl_up(w, offset, WS);
        if (lane >= offset) w += y;
    }
    const uint32_t before = wave_shfl(w, wave ? (int)wave - 1 : 0, WS);
    const uint32_t wg_total = wave_shfl(w, (int)NWAVES - 1, WS);
    const uint32_t local_offset = (wave ? before : 0u) + x - local_count;

    // Step 6: Decoupled Lookback by wavefront 0
    if (tid < (uint32_t)WS) {
        uint32_t prefix = wave_lookback<WS>(state, block, wg_total, tid);
        if (tid == 0) {
            s_exclusive_prefix = prefix;
            if (block == num_wg_total - 1) {
                atomicExch(total_count, prefix + wg_total);
            }
        }
    }
    __syncthreads();

    // Step 7: Compact the results in shared memory, then write them contiguously.
    // Every thread finished reading keys_shared before the barriers of Steps 5 and 6.
    uint32_t pos = local_offset;
    #pragma unroll
    for (uint32_t i = 0; i < VT; i++) {
        if (commit & (1u << i)) {
            keys_shared[pos++] = results[i];
        }
    }
    __syncthreads();

    const uint32_t tile_prefix = s_exclusive_prefix;
    for (uint32_t i = tid; i < wg_total; i += NT)
        output[tile_prefix + i] = keys_shared[i];
}

// ============================================================================
// GPU preheat: unrelated integer work (the same workload as src/gpu_preheat.wgsl)
// ============================================================================
constexpr uint32_t PREHEAT_ELEMENTS = 1u << 22;
constexpr uint32_t PREHEAT_THREADS  = 256;

__global__ __launch_bounds__(PREHEAT_THREADS)
void preheat_kernel(uint32_t* __restrict__ data, uint32_t n) {
    uint32_t i = blockIdx.x * PREHEAT_THREADS + threadIdx.x;
    if (i >= n) return;
    uint32_t x = data[i];
    for (int k = 0; k < 16; k++) x = x * 1664525u + 1013904223u;
    data[i] = x;
}

static int gpu_preheat(double duration_ms) {
    if (duration_ms <= 0) return 0;
    uint32_t* d_data;
    HIP_CHECK(hipMalloc(&d_data, (size_t)PREHEAT_ELEMENTS * 4));
    HIP_CHECK(hipMemset(d_data, 0, (size_t)PREHEAT_ELEMENTS * 4));
    const uint32_t blocks = (PREHEAT_ELEMENTS + PREHEAT_THREADS - 1) / PREHEAT_THREADS;
    auto t0 = std::chrono::steady_clock::now();
    int rounds = 0;
    while (std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() < duration_ms) {
        for (int p = 0; p < 4; p++) preheat_kernel<<<blocks, PREHEAT_THREADS>>>(d_data, PREHEAT_ELEMENTS);
        HIP_CHECK(hipGetLastError());
        HIP_CHECK(hipDeviceSynchronize());
        rounds++;
    }
    HIP_CHECK(hipFree(d_data));
    return rounds;
}

// ============================================================================
// Benchmark of the 2-step pipeline
// ============================================================================
struct Runs { std::vector<double> dpi, lookback, kernel, span; };

static void print_attributes(const char* name, const void* kernel) {
    hipFuncAttributes attr;
    if (hipFuncGetAttributes(&attr, kernel) == hipSuccess) {
        printf("[kernel] {\"name\":\"%s\",\"maxThreadsPerBlock\":%d,\"numRegs\":%d,\"sharedSizeBytes\":%zu}\n",
               name, attr.maxThreadsPerBlock, attr.numRegs, (size_t)attr.sharedSizeBytes);
    }
}

template <uint32_t NT, int WS>
static Runs run_pipeline(const uint32_t* d_A, uint32_t a_len, const uint32_t* d_B, uint32_t b_len,
                         double preheat_ms, int warmup, int iterations,
                         uint32_t& out_count, std::vector<uint32_t>& out_result) {
    constexpr uint32_t NV = NT * VT;
    constexpr uint32_t WAVES_PER_DPI_BLOCK = DPI_NT / WS;
    const uint32_t num_wg = (uint32_t)(((uint64_t)a_len + b_len + NV - 1) / NV);
    const uint32_t max_output = std::min(a_len, b_len);
    const uint32_t dpi_blocks = (num_wg + WAVES_PER_DPI_BLOCK - 1) / WAVES_PER_DPI_BLOCK;

    print_attributes("dpi", (const void*)dpi_kernel<NV, WS>);
    print_attributes("lookback", (const void*)lookback_kernel<NT, WS>);
    printf("Num workgroups: %u (NV=%u, VT=%u), DPI blocks: %u (%u wavefronts of %d lanes each)\n",
           num_wg, NV, VT, dpi_blocks, WAVES_PER_DPI_BLOCK, WS);

    uint32_t *d_dpi, *d_state, *d_output, *d_total_count;
    HIP_CHECK(hipMalloc(&d_dpi, (size_t)2 * (num_wg + 1) * 4));
    HIP_CHECK(hipMalloc(&d_state, (size_t)num_wg * 4));
    HIP_CHECK(hipMalloc(&d_output, (size_t)std::max(max_output, 1u) * 4));
    HIP_CHECK(hipMalloc(&d_total_count, 4));

    hipEvent_t ev_dpi_start, ev_dpi_stop, ev_lb_start, ev_lb_stop;
    HIP_CHECK(hipEventCreate(&ev_dpi_start));
    HIP_CHECK(hipEventCreate(&ev_dpi_stop));
    HIP_CHECK(hipEventCreate(&ev_lb_start));
    HIP_CHECK(hipEventCreate(&ev_lb_stop));

    const int rounds = gpu_preheat(preheat_ms);
    if (preheat_ms > 0) printf("Preheat: %d rounds in %.0f ms\n", rounds, preheat_ms);

    for (int w = 0; w < warmup; w++) {
        HIP_CHECK(hipMemset(d_state, 0, (size_t)num_wg * 4));
        HIP_CHECK(hipMemset(d_total_count, 0, 4));
        dpi_kernel<NV, WS><<<dpi_blocks, DPI_NT>>>(d_A, d_B, d_dpi, a_len, b_len, num_wg);
        lookback_kernel<NT, WS><<<num_wg, NT>>>(d_A, d_B, d_dpi, d_state, d_output, d_total_count,
                                                a_len, b_len, num_wg);
        HIP_CHECK(hipGetLastError());
        HIP_CHECK(hipDeviceSynchronize());
    }

    Runs runs;
    for (int iter = 0; iter < iterations; iter++) {
        HIP_CHECK(hipMemset(d_state, 0, (size_t)num_wg * 4));
        HIP_CHECK(hipMemset(d_total_count, 0, 4));

        HIP_CHECK(hipEventRecord(ev_dpi_start, 0));
        dpi_kernel<NV, WS><<<dpi_blocks, DPI_NT>>>(d_A, d_B, d_dpi, a_len, b_len, num_wg);
        HIP_CHECK(hipEventRecord(ev_dpi_stop, 0));

        HIP_CHECK(hipEventRecord(ev_lb_start, 0));
        lookback_kernel<NT, WS><<<num_wg, NT>>>(d_A, d_B, d_dpi, d_state, d_output, d_total_count,
                                                a_len, b_len, num_wg);
        HIP_CHECK(hipEventRecord(ev_lb_stop, 0));
        HIP_CHECK(hipGetLastError());

        HIP_CHECK(hipEventSynchronize(ev_lb_stop));

        // span: from the event before DPI to the event after Lookback. On the RX 9070 XT under Windows
        // the two per-kernel intervals can lose the DPI time below 16M (even come out negative).
        float dpi_ms, lb_ms, span_ms;
        HIP_CHECK(hipEventElapsedTime(&dpi_ms, ev_dpi_start, ev_dpi_stop));
        HIP_CHECK(hipEventElapsedTime(&lb_ms, ev_lb_start, ev_lb_stop));
        HIP_CHECK(hipEventElapsedTime(&span_ms, ev_dpi_start, ev_lb_stop));
        runs.dpi.push_back(dpi_ms);
        runs.lookback.push_back(lb_ms);
        runs.kernel.push_back((double)dpi_ms + lb_ms);
        runs.span.push_back(span_ms);
    }

    uint32_t gpu_total_count = 0;
    HIP_CHECK(hipMemcpy(&gpu_total_count, d_total_count, 4, hipMemcpyDeviceToHost));
    out_count = gpu_total_count;
    out_result.resize(gpu_total_count);
    if (gpu_total_count > 0) {
        HIP_CHECK(hipMemcpy(out_result.data(), d_output, (size_t)gpu_total_count * 4, hipMemcpyDeviceToHost));
    }

    HIP_CHECK(hipEventDestroy(ev_dpi_start));
    HIP_CHECK(hipEventDestroy(ev_dpi_stop));
    HIP_CHECK(hipEventDestroy(ev_lb_start));
    HIP_CHECK(hipEventDestroy(ev_lb_stop));
    HIP_CHECK(hipFree(d_dpi));
    HIP_CHECK(hipFree(d_state));
    HIP_CHECK(hipFree(d_output));
    HIP_CHECK(hipFree(d_total_count));
    return runs;
}

// ============================================================================
// Main
// ============================================================================
struct Config {
    std::string fileA, fileB;
    size_t sizeA = 1000000, sizeB = 1000000;
    double preheat_ms = 0;
    int warmup = 10;
    int iters = 100;
    int validate = -1;   // -1: auto (inputs of at most 64M elements)
    int nt = 512;        // threads per Lookback block: 512 (the 512 x 15 tile) or 256
};

static Config parse_args(int argc, char** argv) {
    Config cfg;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--fileA") && i + 1 < argc) cfg.fileA = argv[++i];
        else if (!strcmp(argv[i], "--fileB") && i + 1 < argc) cfg.fileB = argv[++i];
        else if (!strcmp(argv[i], "--sizeA") && i + 1 < argc) cfg.sizeA = (size_t)atoll(argv[++i]);
        else if (!strcmp(argv[i], "--sizeB") && i + 1 < argc) cfg.sizeB = (size_t)atoll(argv[++i]);
        else if (!strcmp(argv[i], "--preheat-ms") && i + 1 < argc) cfg.preheat_ms = atof(argv[++i]);
        else if (!strcmp(argv[i], "--warmup") && i + 1 < argc) cfg.warmup = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--iters") && i + 1 < argc) cfg.iters = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--nt") && i + 1 < argc) cfg.nt = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--validate")) cfg.validate = 1;
        else if (!strcmp(argv[i], "--no-validate")) cfg.validate = 0;
        else {
            fprintf(stderr, "Usage: %s [options]\n", argv[0]);
            fprintf(stderr, "  --fileA <path> --fileB <path>  inputs (.bin: uint64 length + uint32 keys)\n");
            fprintf(stderr, "  --sizeA <n> --sizeB <n>        random sorted inputs instead of files (default: 1M each)\n");
            fprintf(stderr, "  --preheat-ms <ms>              unrelated GPU work before the warmup runs (default: 0)\n");
            fprintf(stderr, "  --warmup <n> --iters <n>       warmup and timed runs (default: 10 and 100)\n");
            fprintf(stderr, "  --nt <512|256>                 threads per Lookback block (default: 512)\n");
            fprintf(stderr, "  --validate | --no-validate     full-output CPU check (default: inputs up to 64M)\n");
            exit(1);
        }
    }
    if (cfg.nt != 512 && cfg.nt != 256) { fprintf(stderr, "--nt must be 512 or 256\n"); exit(1); }
    return cfg;
}

static std::string dataset_name(const Config& cfg) {
    if (cfg.fileA.empty()) return "generated_" + std::to_string(cfg.sizeA);
    std::string name = cfg.fileA;
    size_t slash = name.find_last_of("/\\");
    if (slash != std::string::npos) name = name.substr(slash + 1);
    if (name.rfind("A_", 0) == 0) name = name.substr(2);
    if (name.size() > 4 && name.compare(name.size() - 4, 4, ".bin") == 0) name.resize(name.size() - 4);
    return name;
}

int main(int argc, char** argv) {
    Config cfg = parse_args(argc, argv);
    const std::string dataset = dataset_name(cfg);

    int dev = 0;
    HIP_CHECK(hipGetDevice(&dev));
    hipDeviceProp_t prop;
    HIP_CHECK(hipGetDeviceProperties(&prop, dev));
    int driver = 0, runtime = 0;
    hipDriverGetVersion(&driver);
    hipRuntimeGetVersion(&runtime);
#if defined(HIP_SHIM_CUDA)
    const char* arch = "cuda-shim";
    const char* impl = "hip-cuda-shim";
#else
    const char* arch = prop.gcnArchName;
    const char* impl = "hip";
#endif
    const int ws = prop.warpSize;
    printf("[device] {\"name\":\"%s\",\"arch\":\"%s\",\"warpSize\":%d,\"computeUnits\":%d,\"maxThreadsPerBlock\":%d,"
           "\"sharedMemPerBlock\":%zu,\"driver\":%d,\"runtime\":%d}\n",
           prop.name, arch, ws, prop.multiProcessorCount, prop.maxThreadsPerBlock,
           (size_t)prop.sharedMemPerBlock, driver, runtime);
    if (prop.maxThreadsPerBlock < cfg.nt) {
        fprintf(stderr, "the device allows %d threads per block, fewer than --nt %d\n", prop.maxThreadsPerBlock, cfg.nt);
        return 1;
    }

    std::vector<uint32_t> h_A, h_B;
    if (!cfg.fileA.empty()) { printf("Loading A from %s\n", cfg.fileA.c_str()); h_A = load_bin(cfg.fileA.c_str()); }
    else h_A = generate_sorted_multiset(cfg.sizeA, (uint32_t)(cfg.sizeA / 2), 42);
    if (!cfg.fileB.empty()) { printf("Loading B from %s\n", cfg.fileB.c_str()); h_B = load_bin(cfg.fileB.c_str()); }
    else h_B = generate_sorted_multiset(cfg.sizeB, (uint32_t)(cfg.sizeA / 2), 123);

    const uint32_t a_len = (uint32_t)h_A.size();
    const uint32_t b_len = (uint32_t)h_B.size();
    printf("\n=== 2-Phase Sentinel Intersection, HIP (%dx%u tile, %d-lane wavefronts), dataset %s ===\n",
           cfg.nt, VT, ws, dataset.c_str());
    printf("A size: %u, B size: %u\n", a_len, b_len);
    printf("%.0f ms preheat, then %d warmup + %d timed runs\n", cfg.preheat_ms, cfg.warmup, cfg.iters);
    if (a_len == 0 || b_len == 0) { printf("Empty input, intersection is empty.\n"); return 0; }

    const bool do_validate = cfg.validate == 1 || (cfg.validate == -1 && a_len <= 64000000 && b_len <= 64000000);

    uint32_t *d_A, *d_B;
    HIP_CHECK(hipMalloc(&d_A, (size_t)a_len * 4));
    HIP_CHECK(hipMalloc(&d_B, (size_t)b_len * 4));
    HIP_CHECK(hipMemcpy(d_A, h_A.data(), (size_t)a_len * 4, hipMemcpyHostToDevice));
    HIP_CHECK(hipMemcpy(d_B, h_B.data(), (size_t)b_len * 4, hipMemcpyHostToDevice));

    uint32_t count = 0;
    std::vector<uint32_t> result;
    Runs runs;
    if (ws == 32 && cfg.nt == 512) runs = run_pipeline<512, 32>(d_A, a_len, d_B, b_len, cfg.preheat_ms, cfg.warmup, cfg.iters, count, result);
    else if (ws == 32) runs = run_pipeline<256, 32>(d_A, a_len, d_B, b_len, cfg.preheat_ms, cfg.warmup, cfg.iters, count, result);
#if !defined(HIP_SHIM_CUDA)
    else if (ws == 64 && cfg.nt == 512) runs = run_pipeline<512, 64>(d_A, a_len, d_B, b_len, cfg.preheat_ms, cfg.warmup, cfg.iters, count, result);
    else if (ws == 64) runs = run_pipeline<256, 64>(d_A, a_len, d_B, b_len, cfg.preheat_ms, cfg.warmup, cfg.iters, count, result);
#endif
    else { fprintf(stderr, "unsupported wavefront size %d\n", ws); return 1; }

    const char* check = "skip";
    if (do_validate) {
        check = validate_intersection(result.data(), count, h_A.data(), a_len, h_B.data(), b_len) ? "PASS" : "FAIL";
    }
    printf("\n--- Our HIP port (%dx%u tile) ---\n", cfg.nt, VT);
    printf("  Result size: %u, check: %s\n", count, check);
    print_summary("DPI kernel", runs.dpi);
    print_summary("Lookback kernel", runs.lookback);
    print_summary("Kernel total", runs.kernel);
    print_summary("Kernel span", runs.span);
    printf("[micro-result] {\"impl\":\"%s\",\"op\":\"intersection\",\"dataset\":\"%s\",\"tile\":\"%dx%u\",\"wave\":%d,"
           "\"preheat_ms\":%.0f,\"warmup\":%d,\"runs\":%zu,\"count\":%u,\"check\":\"%s\",\"dpi_ms\":%s,\"lookback_ms\":%s,"
           "\"kernel_ms\":%s,\"span_ms\":%s}\n",
           impl, dataset.c_str(), cfg.nt, VT, ws, cfg.preheat_ms, cfg.warmup, runs.kernel.size(), count, check,
           json_array(runs.dpi).c_str(), json_array(runs.lookback).c_str(), json_array(runs.kernel).c_str(),
           json_array(runs.span).c_str());

    HIP_CHECK(hipFree(d_A));
    HIP_CHECK(hipFree(d_B));
    return strcmp(check, "FAIL") == 0 ? 2 : 0;
}
