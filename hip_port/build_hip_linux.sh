#!/bin/bash
# Builds the HIP port with ROCm on Linux (ROCm 6.4.1 or newer supports the RX 9070 XT) and checks it on 1M elements.
# Usage: bash hip_port/build_hip_linux.sh [gfx-target]     (default: what rocminfo reports, otherwise gfx1201)
# Output: hip_port/bin/set_intersection_hip
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HIPCC="${HIPCC:-$(command -v hipcc || echo /opt/rocm/bin/hipcc)}"
[ -x "$HIPCC" ] || { echo "hipcc not found: install ROCm or set HIPCC"; exit 1; }
ARCH="${1:-}"
if [ -z "$ARCH" ] && command -v rocminfo > /dev/null; then
    ARCH="$(rocminfo | grep -o -m1 'gfx[0-9a-f]*' || true)"
fi
ARCH="${ARCH:-gfx1201}"
echo "hipcc: $HIPCC, GPU target: $ARCH"
mkdir -p "$HERE/bin"
"$HIPCC" --offload-arch="$ARCH" -O3 -std=c++17 -o "$HERE/bin/set_intersection_hip" "$HERE/set_intersection_hip.hip"
"$HERE/bin/set_intersection_hip" --sizeA 1000000 --sizeB 1000000 --warmup 1 --iters 3 --validate |
    grep -E '^\[device\]|^\[kernel\]|PASSED|FAILED|Result size'
echo "build and 1M check OK"
