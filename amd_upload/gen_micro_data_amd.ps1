# Generates the sorted arrays that the micro-benchmark and the fusion benchmark read, into public/data.
#
# It compiles scripts/create_data.cpp with MSVC, the same program and the same seed that produced the
# data on the other platforms, so the files are byte-for-byte identical to the ones the RTX 3060 used.
# Without MSVC it falls back to the Node generator, which draws from the same distribution but is not
# the same realization.
#
# Usage: powershell -ExecutionPolicy Bypass -File amd_upload\gen_micro_data_amd.ps1 [-Ranges "e2 e6"] [-Sizes "1 2 4 8 16 32 64 128"]
# Disk: one range of the default sizes is about 2 GB, both ranges about 4 GB.
param(
    [string]$Ranges = "e2 e6",
    [string]$Sizes = "1 2 4 8 16 32 64 128"
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'public\data'
$src = Join-Path $root 'scripts\create_data.cpp'
$exe = Join-Path $root 'scripts\create_data.exe'
New-Item -ItemType Directory -Force -Path $out | Out-Null

function Find-VcVars {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $p = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
        if ($p) { $c = Join-Path $p 'VC\Auxiliary\Build\vcvars64.bat'; if (Test-Path $c) { return $c } }
    }
    foreach ($ed in @('BuildTools', 'Community', 'Professional', 'Enterprise')) {
        $c = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\$ed\VC\Auxiliary\Build\vcvars64.bat"
        if (Test-Path $c) { return $c }
    }
    return $null
}

$vcvars = Find-VcVars
if ($vcvars -and -not (Test-Path $exe)) {
    Write-Output "compiling create_data.cpp with MSVC"
    $bat = Join-Path $env:TEMP 'build_create_data.bat'
    @(
        '@echo off',
        "call `"$vcvars`" >nul",
        "cl /O2 /EHsc /std:c++17 /nologo /Fe:`"$exe`" /Fo`"$env:TEMP\create_data_amd.obj`" `"$src`""
    ) | Set-Content -Path $bat -Encoding ascii
    cmd /c "`"$bat`""
    Remove-Item $bat -ErrorAction SilentlyContinue
}

if (Test-Path $exe) {
    foreach ($range in $Ranges.Split(' ', [StringSplitOptions]::RemoveEmptyEntries)) {
        $limit = [math]::Pow(10, [int]$range.Substring(1))
        foreach ($size in $Sizes.Split(' ', [StringSplitOptions]::RemoveEmptyEntries)) {
            $a = Join-Path $out "A_$size$range.bin"
            $b = Join-Path $out "B_$size$range.bin"
            if ((Test-Path $a) -and (Test-Path $b) -and (Get-Item $a).Length -gt 8) {
                Write-Output "skip ${size}M $range (already present)"
                continue
            }
            Write-Output "generating ${size}M $range (values 1..$limit)"
            & $exe ([int]$size * 1000000) ([int]$limit) $a $b | Out-Null
        }
    }
} else {
    Write-Output "no MSVC build of create_data.exe, falling back to the Node generator (same distribution, different values)"
    node (Join-Path $PSScriptRoot 'gen_micro_data_amd.mjs') $Ranges $Sizes
}

$n = (Get-ChildItem $out -Filter *.bin | Measure-Object).Count
$gb = [math]::Round(((Get-ChildItem $out -Filter *.bin | Measure-Object Length -Sum).Sum / 1GB), 1)
Write-Output "done, $n files ($gb GB) in $out"
