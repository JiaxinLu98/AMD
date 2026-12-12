# Fetches everything the AMD experiments read.
#   1. the three FIMI datasets for ECLAT, into public/fimi
#   2. the sorted arrays for the micro-benchmark (e6) and the fusion benchmark (e2), into public/data
#
# Usage: powershell -ExecutionPolicy Bypass -File amd_upload\get_data_amd.ps1 [-Ranges "e2 e6"] [-SkipFimi] [-SkipArrays]
# Disk: about 1.6 GB for the datasets and about 4 GB for both array ranges.
param(
    [string]$Ranges = "e2 e6",
    [switch]$SkipFimi,
    [switch]$SkipArrays
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$fimi = Join-Path $root 'public\fimi'
$base = 'https://fimi.uantwerpen.be/data'  # the server answers 404 over http

if (-not $SkipFimi) {
    New-Item -ItemType Directory -Force -Path $fimi | Out-Null
    foreach ($d in @('chess', 'kosarak')) {
        $out = Join-Path $fimi "$d.dat"
        if ((Test-Path $out) -and (Get-Item $out).Length -gt 0) { Write-Output "[skip] $d.dat" }
        else { Write-Output "[get ] $d.dat"; Invoke-WebRequest "$base/$d.dat" -OutFile $out }
    }
    # webdocs is served gzip-compressed and expands to about 1.5 GB
    $wd = Join-Path $fimi 'webdocs.dat'
    if ((Test-Path $wd) -and (Get-Item $wd).Length -gt 0) {
        Write-Output "[skip] webdocs.dat"
    } else {
        $gz = "$wd.gz"
        Write-Output "[get ] webdocs.dat.gz (about 300 MB)"
        Invoke-WebRequest "$base/webdocs.dat.gz" -OutFile $gz
        Write-Output "[unzip] webdocs.dat.gz"
        $in = [System.IO.File]::OpenRead($gz)
        $gzs = New-Object System.IO.Compression.GzipStream($in, [System.IO.Compression.CompressionMode]::Decompress)
        $out = [System.IO.File]::Create($wd)
        $gzs.CopyTo($out)
        $out.Close(); $gzs.Close(); $in.Close()
        Remove-Item $gz
    }

    # The browser reads the converted binary tidsets, not the raw .dat files.
    foreach ($d in @('chess', 'kosarak', 'webdocs')) {
        $meta = Join-Path $fimi "$d.tidsets.meta.json"
        if (Test-Path $meta) { Write-Output "[skip] $d tidsets" ; continue }
        Write-Output "[conv] $d.dat -> tidsets (webdocs takes a few minutes)"
        node --max-old-space-size=8192 (Join-Path $root 'scripts\convert_fimi_to_tidsets.js') (Join-Path $fimi "$d.dat")
    }
}

if (-not $SkipArrays) {
    Write-Output "generating the sorted arrays ($Ranges), this takes a few minutes"
    & (Join-Path $PSScriptRoot 'gen_micro_data_amd.ps1') -Ranges $Ranges
}

Write-Output 'data ready'
