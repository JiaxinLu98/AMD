# WebGPU set operations: AMD measurements

This repository holds what is needed to re-measure the AMD platform of the
WebGPU set-operations paper: the Chrome (WebGPU) runs, and a native HIP port of
the same intersection algorithm as the baseline.

**Start here: [`amd_upload/README_amd.md`](amd_upload/README_amd.md).**

```powershell
git pull
npm install
powershell -ExecutionPolicy Bypass -File amd_upload\get_data_amd.ps1 -Ranges e6
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 micro
powershell -ExecutionPolicy Bypass -File hip_port\build_hip_win.ps1
powershell -ExecutionPolicy Bypass -File hip_port\run_hip_amd.ps1 -Smoke
powershell -ExecutionPolicy Bypass -File hip_port\run_hip_amd.ps1
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 eclat
```

The HIP steps need the AMD HIP SDK for Windows 7.1 or newer. Logs land in
`amd_logs\`. Send the whole folder back, it is not committed here.

| Path | What it is |
| --- | --- |
| `src/` | the WebGPU set-operations library and the benchmark pages |
| `amd_upload/` | the data and Chrome run scripts for this machine |
| `hip_port/` | the same 2-step intersection in HIP (native baseline), with build and run scripts |
| `scripts/create_data.cpp` | generates the sorted input arrays, same seed as on the other platforms |
| `scripts/convert_fimi_to_tidsets.js` | converts the FIMI datasets into the binary tidsets the page reads |

`amd_upload/results_rx9070.md` holds the October 2026 results, measured with
the previous kernel (256 threads x 12 elements). The December runs replace them.
