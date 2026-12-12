#!/bin/bash
# Linux counterpart of run_hip_amd.ps1 (ROCm instead of the Windows HIP SDK): every size in its own process,
# 1000 ms preheat, 10 warmup + 100 timed runs, full-output check, 3 launches.
# Usage: bash hip_port/run_hip_linux.sh        RUNS (default 3), SIZES (default 1,2,4,8,16,32,64,128)
# Logs: amd_logs/rx9070_hip_micro_r<N>_<date>.log
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
EXE="$HERE/bin/set_intersection_hip"
[ -x "$EXE" ] || { echo "build first: bash hip_port/build_hip_linux.sh"; exit 1; }
OUT="$ROOT/amd_logs"; mkdir -p "$OUT"
DATE="$(date +%F)"
bad=0
for r in $(seq "${RUNS:-3}"); do
    log="$OUT/rx9070_hip_micro_r${r}_$DATE.log"
    { echo "# HIP micro-benchmark (Linux), launch r$r, $(date)"; uname -a; } > "$log"
    echo "=== launch r$r -> $(basename "$log")"
    for n in $(echo "${SIZES:-1,2,4,8,16,32,64,128}" | tr ',' ' '); do
        "$EXE" --fileA "$ROOT/public/data/A_${n}e6.bin" --fileB "$ROOT/public/data/B_${n}e6.bin" \
            --preheat-ms 1000 --warmup 10 --iters 100 --validate >> "$log" 2>&1
        check="$(grep "\[micro-result\].*\"dataset\":\"${n}e6\"" "$log" | tail -1 | grep -o '"check":"[A-Z]*"' | cut -d'"' -f4)"
        echo "  ${n}M  ${check:-no result}"
        [ "$check" = PASS ] || bad=$((bad + 1))
    done
done
[ "$bad" -eq 0 ] && echo "every size PASS" || echo "WARNING: $bad result(s) did not PASS, send me the logs"
echo "logs are in $OUT"
