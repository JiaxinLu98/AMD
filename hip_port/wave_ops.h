#pragma once
// Wavefront operations of the HIP port, behind one set of names so the same kernel source also
// builds with nvcc through cuda_shim/ (used only to check the port on an NVIDIA GPU).
//
// AMD: the non-sync HIP intrinsics. A wavefront executes in lockstep, and every call below is
// made with all lanes of the wavefront active. __ballot returns a 64-bit mask, whose upper half
// is zero on 32-lane wavefronts. RDNA GPUs (the RX 9070 XT is gfx1201) run 32-lane wavefronts by
// default, CDNA GPUs 64-lane ones, and the host launches the kernel instance for the device's size.
// CUDA: the *_sync intrinsics with a full 32-lane mask.

#include <cstdint>

typedef unsigned long long lanemask_t;

#if defined(HIP_SHIM_CUDA)

constexpr unsigned WAVE_FULL_MASK = 0xFFFFFFFFu;
__device__ __forceinline__ uint32_t wave_shfl(uint32_t v, int lane, int ws) { return __shfl_sync(WAVE_FULL_MASK, v, lane, ws); }
__device__ __forceinline__ int wave_shfl(int v, int lane, int ws) { return __shfl_sync(WAVE_FULL_MASK, v, lane, ws); }
__device__ __forceinline__ uint32_t wave_shfl_up(uint32_t v, unsigned delta, int ws) { return __shfl_up_sync(WAVE_FULL_MASK, v, delta, ws); }
__device__ __forceinline__ uint32_t wave_shfl_xor(uint32_t v, int mask, int ws) { return __shfl_xor_sync(WAVE_FULL_MASK, v, mask, ws); }
__device__ __forceinline__ lanemask_t wave_ballot(bool p) { return (lanemask_t)__ballot_sync(WAVE_FULL_MASK, p); }
// Lowest set lane of a non-zero mask.
__device__ __forceinline__ int wave_first_lane(lanemask_t m) { return __ffsll((long long)m) - 1; }

#else

__device__ __forceinline__ uint32_t wave_shfl(uint32_t v, int lane, int ws) { return __shfl(v, lane, ws); }
__device__ __forceinline__ int wave_shfl(int v, int lane, int ws) { return __shfl(v, lane, ws); }
__device__ __forceinline__ uint32_t wave_shfl_up(uint32_t v, unsigned delta, int ws) { return __shfl_up(v, delta, ws); }
__device__ __forceinline__ uint32_t wave_shfl_xor(uint32_t v, int mask, int ws) { return __shfl_xor(v, mask, ws); }
__device__ __forceinline__ lanemask_t wave_ballot(bool p) { return (lanemask_t)__ballot(p); }
// Lowest set lane of a non-zero mask.
__device__ __forceinline__ int wave_first_lane(lanemask_t m) { return (int)__ffsll((unsigned long long)m) - 1; }

#endif
