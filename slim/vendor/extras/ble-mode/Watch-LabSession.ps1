#requires -Version 5.1
param([switch]$NoPause)
$ErrorActionPreference = 'Continue'
$stateDir = 'C:\ProgramData\HwPcMod\lab'
$sessionFile = Join-Path $stateDir 'current-session.txt'
$modeFile = 'C:\ProgramData\HwPcMod\ble-mode.json'
New-Item -ItemType Directory -Force -Path $stateDir | Out-Null

function Get-Mode {
    try {
        if (Test-Path -LiteralPath $modeFile) {
            return [string](Get-Content -LiteralPath $modeFile -Raw -Encoding UTF8 | ConvertFrom-Json).mode
        }
    } catch { }
    return 'unknown'
}
function L([string]$dir, [string]$m) {
    try { Add-Content -LiteralPath (Join-Path $dir 'collector.log') -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {}
}
function Copy-Into([string]$src, [string]$dstDir, [string]$name) {
    try {
        if (-not (Test-Path -LiteralPath $src)) { return }
        $fi = Get-Item -LiteralPath $src -ErrorAction Stop
        $dst = Join-Path $dstDir $name
        if ($fi.Length -gt 4MB) {
            $tail = Get-Content -LiteralPath $src -Encoding UTF8 -Tail 2000 -ErrorAction Stop
            [IO.File]::WriteAllText($dst, ('##### ' + $src + ' size=' + $fi.Length + "`r`n" + ($tail -join "`r`n")), (New-Object Text.UTF8Encoding($true)))
        } else {
            Copy-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop
        }
    } catch {}
}

$mode = Get-Mode
# Beta: 无论是否开启实验模式，都自动采集，供实验模式分析
$session = $null
if (Test-Path -LiteralPath $sessionFile) {
    try { $session = [string](Get-Content -LiteralPath $sessionFile -Raw -Encoding UTF8).Trim() } catch {}
}
if (-not $session -or $session -notmatch '^session-\d{8}-\d{6}$') {
    $session = 'session-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    Set-Content -LiteralPath $sessionFile -Value $session -Encoding UTF8
}
$dir = Join-Path $stateDir $session
New-Item -ItemType Directory -Force -Path $dir | Out-Null
L $dir ('mode=' + $mode + ' host=' + $env:COMPUTERNAME + ' collect=' + (Get-Date -Format 'o'))

# 环境
$envLines = New-Object System.Collections.ArrayList
[void]$envLines.Add('===== Lab 环境 =====')
[void]$envLines.Add('采集时间: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
[void]$envLines.Add('主机: ' + $env:COMPUTERNAME)
[void]$envLines.Add('用户: ' + $env:USERNAME)
[void]$envLines.Add('模式: ' + $mode)
[void]$envLines.Add('OS: ' + (Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Caption))
try {
    Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceDescription -match '(?i)Wi-Fi|Wireless|WLAN' } | ForEach-Object {
        [void]$envLines.Add('WLAN: ' + $_.InterfaceDescription + ' driver=' + $_.DriverVersion + ' status=' + $_.Status)
    }
} catch {}
[IO.File]::WriteAllText((Join-Path $dir 'environment.txt'), ($envLines -join "`r`n"), (New-Object Text.UTF8Encoding($true)))

# 模式和代理日志
Copy-Into 'C:\ProgramData\HwPcMod\ble-mode.json' $dir 'ble-mode.json'
Copy-Into 'C:\ProgramData\HwPcMod\ble-mode\set-mode.log' $dir 'set-mode.log'
Copy-Into 'C:\ProgramData\HwPcMod\ble-mode\proxy.log' $dir 'proxy.log'

# PCManager 关键日志（只保留最近副本）
$admin = 'C:\ProgramData\Comms\PCManager\log\admin'
$usr = 'C:\ProgramData\Comms\PCManager\log\usr'
foreach ($n in @('HiConnectivityService.log','HiViewSoftbus.log','HiViewSoftbus.1.log','HiViewSynergy.log','HwMdcCenter.log','HwDistributedMainService.log')) {
    Copy-Into (Join-Path $admin $n) $dir $n
}
foreach ($n in @('HwMdcUI.log','HwMirror.log','HwshareUI.log')) {
    Copy-Into (Join-Path $usr $n) $dir $n
}
$deep = Join-Path $PSScriptRoot 'Deep-LabSnapshot.ps1'
if (Test-Path -LiteralPath $deep) {
    & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $deep -Dir $dir
}
L $dir 'snapshot done'
exit 0
