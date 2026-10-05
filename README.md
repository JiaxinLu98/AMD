# WebGPU set operations: AMD measurements

This repository holds what is needed to re-measure the AMD platform of the
WebGPU set-operations paper. Everything runs in Chrome through WebGPU, so no
native toolchain is required beyond a C++ compiler for the data generator.

**Start here: [`amd_upload/README_amd.md`](amd_upload/README_amd.md).**

```powershell
npm install
powershell -ExecutionPolicy Bypass -File amd_upload\get_data_amd.ps1
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 micro
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 eclat
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 fusion
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 fusion-e6
```

Logs land in `amd_logs\`. Send the whole folder back, it is not committed here.

| Path | What it is |
| --- | --- |
| `src/` | the WebGPU set-operations library and the benchmark pages |
| `amd_upload/` | the data and run scripts for this machine |
| `scripts/create_data.cpp` | generates the sorted input arrays, same seed as on the other platforms |
| `scripts/convert_fimi_to_tidsets.js` | converts the FIMI datasets into the binary tidsets the page reads |
