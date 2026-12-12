#pragma once
// Maps the HIP runtime calls of set_intersection_hip.hip to CUDA, so the HIP port can be built
// with nvcc and checked on an NVIDIA GPU before it goes to the AMD machine:
//   nvcc -O3 -std=c++17 -arch=sm_86 -x cu -I cuda_shim set_intersection_hip.hip -o set_intersection_hip_cuda
// This only checks the algorithm and the host code. The AMD build uses the real HIP headers.

#include <cuda_runtime.h>

#define HIP_SHIM_CUDA 1

#define hipError_t               cudaError_t
#define hipSuccess               cudaSuccess
#define hipGetErrorString        cudaGetErrorString
#define hipGetLastError          cudaGetLastError
#define hipMalloc                cudaMalloc
#define hipFree                  cudaFree
#define hipMemcpy                cudaMemcpy
#define hipMemset                cudaMemset
#define hipMemcpyHostToDevice    cudaMemcpyHostToDevice
#define hipMemcpyDeviceToHost    cudaMemcpyDeviceToHost
#define hipDeviceSynchronize     cudaDeviceSynchronize
#define hipEvent_t               cudaEvent_t
#define hipEventCreate           cudaEventCreate
#define hipEventDestroy          cudaEventDestroy
#define hipEventRecord           cudaEventRecord
#define hipEventSynchronize      cudaEventSynchronize
#define hipEventElapsedTime      cudaEventElapsedTime
#define hipDeviceProp_t          cudaDeviceProp
#define hipGetDevice             cudaGetDevice
#define hipGetDeviceProperties   cudaGetDeviceProperties
#define hipFuncAttributes        cudaFuncAttributes
#define hipFuncGetAttributes     cudaFuncGetAttributes
#define hipDriverGetVersion      cudaDriverGetVersion
#define hipRuntimeGetVersion     cudaRuntimeGetVersion
