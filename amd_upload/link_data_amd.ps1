# Reuses the data of the October package: links public\data (micro-benchmark arrays) and public\fimi (ECLAT data)
# of the old directory into this one as directory junctions, then checks every file the experiments read.
# Usage: powershell -ExecutionPolicy Bypass -File amd_upload\link_data_amd.ps1 <old webgpu_library directory>
param([Parameter(Mandatory = $true)][string]$Old)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$Old = (Resolve-Path $Old).Path
New-Item -ItemType Directory -Force -Path (Join-Path $root 'public') | Out-Null
foreach ($d in 'data', 'fimi') {
    $dst = Join-Path $root "public\$d"
    $src = Join-Path $Old "public\$d"
    if (Test-Path $dst) { Write-Output "public\$d already exists, left as is"; continue }
    if (-not (Test-Path $src)) { throw "missing $src" }
    New-Item -ItemType Junction -Path $dst -Target $src | Out-Null
    Write-Output "public\$d -> $src"
}
$missing = @()
foreach ($n in 1, 2, 4, 8, 16, 32, 64, 128) {
    foreach ($ab in 'A', 'B') {
        $f = Join-Path $root "public\data\${ab}_${n}e6.bin"
        if (-not (Test-Path $f)) { $missing += "public\data\${ab}_${n}e6.bin" }
    }
}
foreach ($f in 'chess.dat', 'kosarak.dat', 'webdocs.tidsets.bin', 'webdocs.tidsets.meta.json', 'webdocs.items.bin', 'webdocs.offsets.bin') {
    if (-not (Test-Path (Join-Path $root "public\fimi\$f"))) { $missing += "public\fimi\$f" }
}
if ($missing.Count -eq 0) { Write-Output 'all data present' }
else { $missing | ForEach-Object { Write-Output "missing $_" }; Write-Output 'run amd_upload\get_data_amd.ps1 to create what is missing' }
