# HIP native baseline on the AMD GPU: the same 2-step intersection and the same protocol as the Chrome
# micro-benchmark (amd_upload\run_bench_amd.ps1 micro). Every size runs in its own process: 1000 ms of unrelated
# GPU work, 10 warmup runs, 100 timed runs, then a full-output check against the CPU. 3 launches.
#
# Usage: powershell -ExecutionPolicy Bypass -File hip_port\run_hip_amd.ps1 [-Runs 3] [-Sizes 1,2,4,8,16,32,64,128] [-Smoke]
#   -Smoke  1M and 16M only, 2 warmup + 5 timed runs, no preheat, one launch (checks the build and the data)
# Logs: amd_logs\rx9070_hip_micro_r<N>_<date>.log (smoke: rx9070_hip_micro_smoke_<date>.log)
param(
    [int]$Runs = 3,
    [string]$Sizes = '1,2,4,8,16,32,64,128',
    [switch]$Smoke
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$exe = Join-Path $PSScriptRoot 'bin\set_intersection_hip.exe'
if (-not (Test-Path $exe)) { throw 'build first: powershell -ExecutionPolicy Bypass -File hip_port\build_hip_win.ps1' }
if ($env:HIP_PATH) { $env:PATH = (Join-Path $env:HIP_PATH 'bin') + ';' + $env:PATH }
$logs = Join-Path $root 'amd_logs'
New-Item -ItemType Directory -Force -Path $logs | Out-Null
$date = Get-Date -Format 'yyyy-MM-dd'

$sizeList = @($Sizes.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($Smoke) { $Runs = 1; $sizeList = @('1', '16'); $warmup = 2; $iters = 5; $preheat = 0 }
else { $warmup = 10; $iters = 100; $preheat = 1000 }
foreach ($n in $sizeList) {
    foreach ($ab in 'A', 'B') {
        $f = Join-Path $root "public\data\${ab}_${n}e6.bin"
        if (-not (Test-Path $f)) { throw "missing $f (see amd_upload\README_amd.md, section 0)" }
    }
}

function Get-Median([double[]]$v) {
    $s = $v | Sort-Object
    $k = $s.Count
    if ($k -eq 0) { return [double]::NaN }
    if ($k % 2) { return $s[($k - 1) / 2] }
    return ($s[$k / 2 - 1] + $s[$k / 2]) / 2
}

# [micro-result] lines of a set of logs: dataset -> all kernel_ms values, all span_ms values (HIP only), and the checks seen
function Read-MicroResults([string[]]$files) {
    $runs = @{}; $spans = @{}; $checks = @{}
    foreach ($f in $files) {
        foreach ($line in (Get-Content $f)) {
            if ($line -notmatch '\[micro-result\] (\{.*\})') { continue }
            $j = $Matches[1] | ConvertFrom-Json
            if (-not $runs.ContainsKey($j.dataset)) {
                $runs[$j.dataset] = New-Object System.Collections.ArrayList
                $spans[$j.dataset] = New-Object System.Collections.ArrayList
                $checks[$j.dataset] = @()
            }
            [void]$runs[$j.dataset].AddRange([double[]]$j.kernel_ms)
            if ($j.span_ms) { [void]$spans[$j.dataset].AddRange([double[]]$j.span_ms) }
            $checks[$j.dataset] += $j.check
        }
    }
    return @{ runs = $runs; spans = $spans; checks = $checks }
}

$gpu = Get-CimInstance Win32_VideoController | Where-Object { $_.Name -match 'AMD|Radeon' } | Select-Object -First 1
$failed = 0
$written = @()
foreach ($r in 1..$Runs) {
    $tag = if ($Smoke) { 'smoke' } else { "r$r" }
    $log = Join-Path $logs "rx9070_hip_micro_${tag}_$date.log"
    $written += $log
    Set-Content -Path $log -Encoding ascii -Value @(
        "# HIP micro-benchmark, launch $tag, $(Get-Date -Format s)",
        "# GPU: $($gpu.Name), driver $($gpu.DriverVersion)",
        "# preheat $preheat ms, $warmup warmup + $iters timed runs, full-output check at every size"
    )
    Write-Output "=== launch $tag -> $(Split-Path -Leaf $log)"
    foreach ($n in $sizeList) {
        $a = Join-Path $root "public\data\A_${n}e6.bin"
        $b = Join-Path $root "public\data\B_${n}e6.bin"
        cmd /c "`"$exe`" --fileA `"$a`" --fileB `"$b`" --preheat-ms $preheat --warmup $warmup --iters $iters --validate >> `"$log`" 2>&1"
        $code = $LASTEXITCODE
        $line = Get-Content $log | Where-Object { $_ -match "\[micro-result\] (\{.*`"dataset`":`"${n}e6`".*\})" } | Select-Object -Last 1
        if ($line -and $line -match '\[micro-result\] (\{.*\})') {
            $j = $Matches[1] | ConvertFrom-Json
            Write-Output ('    {0,4}M  {1}  median kernel {2,9:N4} ms  span {3,9:N4} ms  (count {4})' -f $n, $j.check,
                (Get-Median ([double[]]$j.kernel_ms)), (Get-Median ([double[]]$j.span_ms)), $j.count)
            if ($j.check -ne 'PASS') { $failed++ }
        } else {
            Write-Output ('    {0,4}M  no result (exit code {1}), see {2}' -f $n, $code, $log)
            $failed++
        }
    }
}

# Summary over the launches, next to Chrome's micro-benchmark logs of the same day if they exist
$hipRes = Read-MicroResults $written
$chromeLogs = @(Get-ChildItem $logs -Filter "rx9070_chrome_micro_r*_$date.log" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
$chromeRes = if ($chromeLogs.Count) { Read-MicroResults $chromeLogs } else { $null }
Write-Output ''
Write-Output 'median GPU kernel time over all launches (HIP: DPI + Lookback, and the span from the first to the last event)'
foreach ($n in $sizeList) {
    $ds = "${n}e6"
    if (-not $hipRes.runs.ContainsKey($ds)) { continue }
    $h = Get-Median ([double[]]$hipRes.runs[$ds])
    $s = Get-Median ([double[]]$hipRes.spans[$ds])
    $text = '    {0,4}M  HIP {1,9:N4} ms  span {2,9:N4} ms  checks {3}' -f $n, $h, $s, (($hipRes.checks[$ds] | Sort-Object -Unique) -join ',')
    if ($chromeRes -and $chromeRes.runs.ContainsKey($ds)) {
        $c = Get-Median ([double[]]$chromeRes.runs[$ds])
        $text += ('   Chrome {0,9:N4} ms   Chrome/HIP {1:N2}  Chrome/span {2:N2}' -f $c, ($c / $h), ($c / $s))
    }
    Write-Output $text
}
if ($failed) { Write-Output "WARNING: $failed size(s) did not PASS, send me the logs" }
Write-Output "logs are in $logs"
