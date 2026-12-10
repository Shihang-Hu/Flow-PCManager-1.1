#requires -Version 5.1
$ErrorActionPreference = 'Continue'
$lab = 'C:\ProgramData\HwPcMod\lab'
$state = Join-Path $lab 'guard-state.txt'
$log = Join-Path $lab 'guard.log'
$modeFile = 'C:\ProgramData\HwPcMod\ble-mode.json'
$setMode = Join-Path $PSScriptRoot 'Set-BleMode.ps1'
New-Item -ItemType Directory -Force -Path $lab | Out-Null
function L([string]$m) {
    try { Add-Content -LiteralPath $log -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {}
}
try {
    $mode = 'unknown'
    if (Test-Path -LiteralPath $modeFile) { $mode = [string](Get-Content -LiteralPath $modeFile -Raw -Encoding UTF8 | ConvertFrom-Json).mode }
    if ($mode -eq 'native') { L 'mode=native, guard idle'; exit 0 }

    $since = (Get-Date).AddMinutes(-15)
    $crashes = @(Get-WinEvent -FilterHashtable @{ LogName='Application'; Id=1000; StartTime=$since } -ErrorAction SilentlyContinue | Where-Object {
        $_.Message -match 'HiConnectivityService' -and $_.Message -match 'RealtekBTHuawei'
    })
    if ($crashes.Count -eq 0) { exit 0 }

    $last = $crashes[0].TimeCreated
    $lastStr = $last.ToString('o')
    $previous = ''
    if (Test-Path -LiteralPath $state) { $previous = (Get-Content -LiteralPath $state -Raw -Encoding UTF8).Trim() }
    if ($previous -eq $lastStr) { exit 0 }

    Set-Content -LiteralPath $state -Value $lastStr -Encoding UTF8
    L ('proxy crash detected: ' + $lastStr + '; restoring native')
    & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $setMode -Mode native
    L 'native restored by guard'
} catch { L ('guard failed: ' + $_.Exception.Message) }
exit 0
