# RX 9070 XT (Chrome / D3D12) results

Measured 2026-10-05 with the scripts in this folder. All times in ms, GPU time from timestamp queries, computed from the raw `amd_logs` (not committed, see README_amd.md).

| | |
|---|---|
| GPU | AMD Radeon RX 9070 XT (PCI 1002:7550 rev C0), 16 GB, 64 CUs |
| API | Chrome 147.0.7727.55, WebGPU on the D3D12 backend |
| Driver | 32.0.23033.1002 (Adrenalin 26.3.1) |
| DPI subgroup size | 64 (measured at startup; adapter reports 32..128) |

## Single-pair benchmark (2-step intersection, e6)

Kernel time (DPI + lookback), median [p25, p75] over 3 launches x 100 runs, 10 warmup runs and 1000 ms preheat per size.

| Size | Kernel | Count | Check |
|---|---|---|---|
| 1M | 0.0836 [0.0833, 0.0838] | 476128 | OK |
| 2M | 0.1309 [0.1306, 0.1313] | 1228603 | OK |
| 4M | 0.2405 [0.2395, 0.2414] | 2888567 | OK |
| 8M | 0.5189 [0.5094, 0.5264] | 6415248 | OK |
| 16M | 1.050 [1.043, 1.057] | 13753055 | OK |
| 32M | 2.015 [1.983, 2.068] | 28812240 | OK |
| 64M | 2.969 [2.537, 3.809] | 59490887 | OK |
| 128M | 4.874 [4.845, 4.920] | 121624440 | skip |

Check: OK = GPU count equals the CPU reference; skip = no CPU reference at 128M.

## Fusion, e2: 4-step vs 2-step

Median [p25, p75] over 3 launches x 100 runs (10 warmup). Speedup = 4-step median / 2-step median.

| Op | Size | 4-step | 2-step | Speedup | Check |
|---|---|---|---|---|---|
| intersection | 1M | 0.1462 [0.1455, 0.1905] | 0.0935 [0.0932, 0.0937] | 1.56x | PASS |
| intersection | 2M | 0.2364 [0.2352, 0.2375] | 0.1388 [0.1381, 0.1819] | 1.70x | PASS |
| intersection | 4M | 0.5402 [0.4146, 0.5417] | 0.2533 [0.2522, 0.3313] | 2.13x | PASS |
| intersection | 8M | 0.9204 [0.9133, 0.9301] | 0.6008 [0.5920, 0.6062] | 1.53x | PASS |
| intersection | 16M | 1.755 [1.747, 1.767] | 1.046 [1.038, 1.061] | 1.68x | PASS |
| intersection | 32M | 2.511 [2.057, 3.337] | 1.960 [1.938, 1.998] | 1.28x | PASS |
| intersection | 64M | 3.953 [3.935, 3.993] | 2.436 [2.364, 3.069] | 1.62x | PASS |
| intersection | 128M | 8.088 [7.853, 8.242] | 4.617 [4.588, 5.017] | 1.75x | match |
| union | 1M | 0.1446 [0.1442, 0.1453] | 0.1220 [0.0936, 0.1226] | 1.19x | PASS |
| union | 2M | 0.2327 [0.2318, 0.3022] | 0.1383 [0.1380, 0.1389] | 1.68x | PASS |
| union | 4M | 0.4110 [0.4096, 0.5316] | 0.2554 [0.2524, 0.3313] | 1.61x | PASS |
| union | 8M | 0.9174 [0.9096, 0.9390] | 0.6013 [0.5947, 0.6230] | 1.53x | PASS |
| union | 16M | 1.740 [1.730, 1.753] | 1.044 [1.036, 1.051] | 1.67x | PASS |
| union | 32M | 2.754 [2.188, 3.334] | 1.953 [1.936, 1.984] | 1.41x | PASS |
| union | 64M | 3.928 [3.908, 3.986] | 2.800 [2.395, 3.773] | 1.40x | PASS |
| union | 128M | 8.013 [7.703, 8.174] | 4.635 [4.600, 5.027] | 1.73x | match |

## Fusion, e6: 4-step vs 2-step

Median [p25, p75] over 3 launches x 100 runs (10 warmup). Speedup = 4-step median / 2-step median.

| Op | Size | 4-step | 2-step | Speedup | Check |
|---|---|---|---|---|---|
| intersection | 1M | 0.1366 [0.1194, 0.1369] | 0.0834 [0.0730, 0.0836] | 1.64x | PASS |
| intersection | 2M | 0.2250 [0.1965, 0.2256] | 0.1307 [0.1141, 0.1311] | 1.72x | PASS |
| intersection | 4M | 0.4013 [0.3513, 0.4029] | 0.2397 [0.2102, 0.2423] | 1.67x | PASS |
| intersection | 8M | 0.8322 [0.7816, 0.8488] | 0.5189 [0.4920, 0.5251] | 1.60x | PASS |
| intersection | 16M | 1.700 [1.585, 1.715] | 1.045 [0.9656, 1.053] | 1.63x | PASS |
| intersection | 32M | 2.965 [2.447, 3.255] | 1.978 [1.813, 2.047] | 1.50x | PASS |
| intersection | 64M | 4.074 [4.049, 4.124] | 2.892 [2.541, 3.687] | 1.41x | PASS |
| intersection | 128M | 8.329 [7.975, 8.490] | 4.875 [4.848, 4.956] | 1.71x | match |

Check: PASS = GPU count equals the CPU reference (sizes up to 64M); match = 4-step and 2-step counts agree (128M, no CPU reference).

## ECLAT

Mean ± std over 10 timed runs (3 warmup), in-place implementation, inputs chunked at 512 MB.

| Dataset | Frequent itemsets (GPU / CPU) | Kernel | DPI | Lookback | End-to-end |
|---|---|---|---|---|---|
| chess | 166580 / 166580 | 40.92 ± 2.07 | 7.67 | 33.25 | 280.7 ± 15.8 |
| kosarak | 1592 / 1592 | 40.73 ± 1.08 | 10.59 | 30.13 | 123.4 ± 7.6 |
| webdocs | 186 / 186 | 31.88 ± 1.13 | 5.91 | 25.96 | 216.2 ± 5.5 |
