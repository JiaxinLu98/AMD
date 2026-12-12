# Builds the HIP port (set_intersection_hip.hip) with the AMD HIP SDK for Windows and checks it on 1M elements.
# Usage: powershell -ExecutionPolicy Bypass -File hip_port\build_hip_win.ps1 [-Arch gfx1201]
#   -Arch  GPU target. Default: read from hipInfo.exe, otherwise gfx1201 (RX 9070 / 9070 XT).
# Output: hip_port\bin\set_intersection_hip.exe
param([string]$Arch = '')
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot

# 1. The HIP SDK. Its installer sets HIP_PATH, for example C:\Program Files\AMD\ROCm\7.1\
$hip = $env:HIP_PATH
if (-not $hip -or -not (Test-Path $hip)) {
    $hip = Get-ChildItem 'C:\Program Files\AMD\ROCm' -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -First 1 -ExpandProperty FullName
}
if (-not $hip) {
    throw 'AMD HIP SDK not found. Install the HIP SDK for Windows (7.1 or newer supports the RX 9070 XT), open a new PowerShell and run this script again.'
}
$hip = $hip.TrimEnd('\')
Write-Output "HIP SDK: $hip"
$hipcc = @("$hip\bin\hipcc.exe", "$hip\bin\hipcc.bin.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
$clang = "$hip\bin\clang++.exe"
if (-not $hipcc -and -not (Test-Path $clang)) { throw "neither hipcc nor clang++ found in $hip\bin" }

# 2. The GPU target
if (-not $Arch) {
    $info = "$hip\bin\hipInfo.exe"
    if (Test-Path $info) {
        $m = & $info 2>$null | Select-String -Pattern 'gcnArchName\s*:\s*(gfx[0-9a-f]+)' | Select-Object -First 1
        if ($m) { $Arch = $m.Matches[0].Groups[1].Value }
    }
}
if (-not $Arch) { $Arch = 'gfx1201' }
Write-Output "GPU target: $Arch"

# 3. Compile. clang finds Visual Studio's C runtime on its own; if it does not, the build is retried
# inside the Visual Studio x64 environment.
$bin = Join-Path $here 'bin'
New-Item -ItemType Directory -Force -Path $bin | Out-Null
$exe = Join-Path $bin 'set_intersection_hip.exe'
$src = Join-Path $here 'set_intersection_hip.hip'
if ($hipcc) {
    $cmdline = "`"$hipcc`" --offload-arch=$Arch -O3 -std=c++17 -o `"$exe`" `"$src`""
} else {
    $cmdline = "`"$clang`" -x hip --offload-arch=$Arch -O3 -std=c++17 -I`"$hip\include`" -o `"$exe`" `"$src`" -L`"$hip\lib`" -lamdhip64"
}
Write-Output $cmdline
cmd /c $cmdline
if ($LASTEXITCODE -ne 0) {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $vs = if (Test-Path $vswhere) { & $vswhere -latest -products * -property installationPath } else { $null }
    if (-not $vs) { throw 'the build failed and Visual Studio (or its Build Tools) was not found. Install "Desktop development with C++" and retry.' }
    $bat = Join-Path $env:TEMP 'build_hip_port.bat'
    Set-Content -Path $bat -Encoding ascii -Value @(
        '@echo off',
        "call `"$vs\VC\Auxiliary\Build\vcvars64.bat`" > NUL",
        $cmdline
    )
    Write-Output 'retrying inside the Visual Studio x64 environment'
    cmd /c "`"$bat`""
    if ($LASTEXITCODE -ne 0) { throw 'the build failed, send me the output above' }
}
Write-Output "built $exe"

# 4. Quick check on 1M random elements (full output against the CPU)
$env:PATH = "$hip\bin;" + $env:PATH
& $exe --sizeA 1000000 --sizeB 1000000 --warmup 1 --iters 3 --validate | Select-String -Pattern '^\[device\]|^\[kernel\]|PASSED|FAILED|Result size'
if ($LASTEXITCODE -ne 0) { throw 'the 1M check failed, send me the output above' }
Write-Output 'build and 1M check OK'
