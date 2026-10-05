# Runs one of the AMD experiments in headless Chrome and writes its console output to amd_logs.
# The script starts the webpack dev server, drives Chrome through the DevTools protocol, and
# stops when the page prints its done marker.
#
# Usage: powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 <micro|fusion|fusion-e6|eclat> [-Runs N]
#   micro       the cross-platform micro-benchmark, e6, 1M to 128M      (3 launches)
#   fusion      4-step versus 2-step, e2, intersection and union        (3 launches)
#   fusion-e6   4-step versus 2-step, e6, intersection only             (3 launches)
#   eclat       chess, kosarak and webdocs, 3 warmup and 10 timed runs  (1 launch)
# Logs: amd_logs\rx9070_chrome_<app>[_rN]_<date>.log
param(
    [Parameter(Mandatory = $true)][ValidateSet('micro', 'fusion', 'fusion-e6', 'eclat')][string]$App,
    [int]$Runs = 0,
    [int]$Port = 8080,
    [string]$Sizes = '1,2,4,8,16,32,64,128'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$logs = Join-Path $root 'amd_logs'
$date = Get-Date -Format 'yyyy-MM-dd'
New-Item -ItemType Directory -Force -Path $logs | Out-Null

switch ($App) {
    'micro'     { $url = "http://localhost:$Port/?app=micro&sizes=$Sizes&ph=1000"; $mark = 'micro-result'; $defaultRuns = 3 }
    'fusion'    { $url = "http://localhost:$Port/?app=fusion&ops=0,2&range=e2&sizes=$Sizes&w=10&n=100"; $mark = 'fusion-result'; $defaultRuns = 3 }
    'fusion-e6' { $url = "http://localhost:$Port/?app=fusion&ops=0&range=e6&sizes=$Sizes&w=10&n=100"; $mark = 'fusion-result'; $defaultRuns = 3 }
    'eclat'     { $url = "http://localhost:$Port/?app=eclat&ds=chess,kosarak,webdocs&impl=inplace&w=3&n=10"; $mark = 'eclat-result'; $defaultRuns = 1 }
}
if ($Runs -le 0) { $Runs = $defaultRuns }

if (-not (Test-Path (Join-Path $root 'node_modules'))) {
    Write-Output 'installing dependencies'
    Push-Location $root; npm install; Pop-Location
}

Write-Output "starting the dev server on port $Port"
$server = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', "npm run serve -- --port $Port > `"$logs\devserver_$date.log`" 2>&1" `
    -WorkingDirectory $root -PassThru -WindowStyle Hidden
try {
    $up = $false
    foreach ($i in 1..60) {
        try { Invoke-WebRequest "http://localhost:$Port" -UseBasicParsing -TimeoutSec 2 | Out-Null; $up = $true; break } catch { Start-Sleep -Seconds 1 }
    }
    if (-not $up) { throw "the dev server did not come up, see $logs\devserver_$date.log" }

    foreach ($r in 1..$Runs) {
        $suffix = if ($Runs -gt 1) { "_r$r" } else { '' }
        $log = Join-Path $logs "rx9070_chrome_$($App -replace '-', '_')$suffix`_$date.log"
        $profile = Join-Path $env:TEMP "amd_chrome_profile_$App$suffix"
        Write-Output "=== $App run $r of $Runs -> $(Split-Path -Leaf $log)"
        cmd /c "node `"$PSScriptRoot\run_chrome_bench.mjs`" `"$url`" `"$profile`" 3600000 > `"$log`" 2>&1"
        $n = (Select-String -Path $log -Pattern $mark -AllMatches | Measure-Object).Count
        Write-Output "    $n result lines"
        if (-not (Select-String -Path $log -Pattern 'bench-done|eclat-done' -Quiet)) {
            Write-Output "    WARNING: the page did not finish, check $log"
        }
    }
} finally {
    if ($server -and -not $server.HasExited) { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
    Get-Process node -ErrorAction SilentlyContinue | Where-Object { $_.StartTime -gt (Get-Date).AddHours(-6) -and $_.Path -like '*node.exe' } | Out-Null
}
Write-Output "logs are in $logs"
