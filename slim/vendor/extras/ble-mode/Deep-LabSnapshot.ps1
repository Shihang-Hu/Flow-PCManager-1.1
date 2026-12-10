#requires -Version 5.1
param([Parameter(Mandatory)][string]$Dir)
$ErrorActionPreference = 'Continue'
function W([string]$name, [string]$text) {
    try { [IO.File]::WriteAllText((Join-Path $Dir $name), $text, (New-Object Text.UTF8Encoding($true))) } catch {}
}
function L([string]$m) {
    try { Add-Content -LiteralPath (Join-Path $Dir 'collector.log') -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {}
}
if (-not (Test-Path -LiteralPath $Dir)) { New-Item -ItemType Directory -Force -Path $Dir | Out-Null }

# P2P / SoftAP / WLAN 快照
try {
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('===== P2P / SoftAP / WLAN =====')
    [void]$lines.Add('time=' + (Get-Date -Format 'o'))
    [void]$lines.Add('--- netsh wlan show interfaces ---')
    [void]$lines.Add((& cmd.exe /d /s /c 'netsh.exe wlan show interfaces' 2>&1 | Out-String))
    [void]$lines.Add('--- netsh wlan show hostednetwork ---')
    [void]$lines.Add((& cmd.exe /d /s /c 'netsh.exe wlan show hostednetwork' 2>&1 | Out-String))
    [void]$lines.Add('--- Get-NetAdapter ---')
    [void]$lines.Add((Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Format-List | Out-String))
    [void]$lines.Add('--- Wi-Fi Direct PnP ---')
    [void]$lines.Add((Get-PnpDevice -PresentOnly:$false -Class Net -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match '(?i)Wi-Fi Direct|WiFi Direct|P2P' -or $_.InstanceId -match '(?i)WIFIDIRECT' } | Format-List | Out-String))
    [void]$lines.Add('--- 192.168.137.1 ---')
    [void]$lines.Add((Get-NetIPAddress -IPAddress '192.168.137.1' -ErrorAction SilentlyContinue | Format-List | Out-String))
    W 'p2p-state.txt' ($lines -join "`r`n")
} catch { L ('p2p snapshot fail: ' + $_.Exception.Message) }

# WLAN 事件
try {
    $ev = Get-WinEvent -FilterHashtable @{ LogName='Microsoft-Windows-WLAN-AutoConfig/Operational'; StartTime=(Get-Date).AddHours(-24) } -MaxEvents 500 -ErrorAction SilentlyContinue
    if ($ev) { W 'wlan-events.txt' (($ev | Format-List | Out-String)) }
} catch {}

# WER Report.wer / minidump
try {
    $werOut = Join-Path $Dir 'wer'
    New-Item -ItemType Directory -Force -Path $werOut | Out-Null
    $patterns = @('HwMirror','HiConnectivity','HwMdcCenter','PCManager','HwMdcUI')
    $arch = 'C:\ProgramData\Microsoft\Windows\WER\ReportArchive'
    if (Test-Path -LiteralPath $arch) {
        Get-ChildItem -LiteralPath $arch -Directory -ErrorAction SilentlyContinue | Where-Object { $n=$_.Name; @($patterns | Where-Object { $n -like ('*'+$_+'*') }).Count -gt 0 } | Sort-Object LastWriteTime -Descending | Select-Object -First 10 | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $werOut $_.Name) -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    $dumpsRoot = 'C:\ProgramData\HwPcMod\lab\dumps'
    if (Test-Path -LiteralPath $dumpsRoot) {
        Get-ChildItem -LiteralPath $dumpsRoot -File -Filter '*.dmp' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 5 | ForEach-Object { Copy-Item $_.FullName (Join-Path $Dir $_.Name) -Force -ErrorAction SilentlyContinue }
    }
    $crash = Join-Path $env:LOCALAPPDATA 'CrashDumps'
    if (Test-Path -LiteralPath $crash) {
        Get-ChildItem -LiteralPath $crash -File -Filter '*.dmp' -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '(?i)HwMirror|HiConnectivity|HwMdcCenter|PCManager' } | Sort-Object LastWriteTime -Descending | Select-Object -First 5 | ForEach-Object { Copy-Item $_.FullName (Join-Path $Dir $_.Name) -Force -ErrorAction SilentlyContinue }
    }
} catch { L ('wer snapshot fail: ' + $_.Exception.Message) }

# 分阶段结构化结果
try {
    $events = New-Object System.Collections.ArrayList
    $tail = @()
    foreach ($f in @('HiConnectivityService.log','HiViewSoftbus.log','HwMdcCenter.log')) {
        $src = Join-Path 'C:\ProgramData\Comms\PCManager\log\admin' $f
        if (Test-Path -LiteralPath $src) { $tail += @(Get-Content -LiteralPath $src -Encoding UTF8 -Tail 500 -ErrorAction SilentlyContinue) }
    }
    foreach ($f in @('HwMdcUI.log','HwMirror.log','HwShareUI.log')) {
        $src = Join-Path 'C:\ProgramData\Comms\PCManager\log\usr' $f
        if (Test-Path -LiteralPath $src) { $tail += @(Get-Content -LiteralPath $src -Encoding UTF8 -Tail 500 -ErrorAction SilentlyContinue) }
    }
    foreach ($line in $tail) {
        $stage = $null; $result = $null
        if ($line -match 'ConnectDev Ret = 0') { $stage='discover'; $result='ok' }
        elseif ($line -match 'ConnectDev Ret =') { $stage='discover'; $result='fail' }
        elseif ($line -match 'DEV_STATE_CONNECTED') { $stage='gatt'; $result='connected' }
        elseif ($line -match 'DEV_STATE_DISCONNECTED') { $stage='gatt'; $result='disconnected' }
        elseif ($line -match '(?i)BleGattcRegister|gatt client connect failed|Gatt-C ret') { $stage='gatt'; $result='fail' }
        elseif ($line -match '(?i)Hid2d|P2P|CreateGroup|SoftAp|SoftAP') { $stage='p2p'; $result='event' }
        elseif ($line -match '(?i)HwMirror Ready Event|Launch mirror|RDPWindow') { $stage='mirror'; $result='event' }
        elseif ($line -match '(?i)HwShareMenu|DFS|ShareMenu') { $stage='share'; $result='event' }
        if ($stage) {
            $obj = [ordered]@{ ts=(Get-Date).ToString('o'); stage=$stage; result=$result; detail=([string]$line).Trim() }
            [void]$events.Add(($obj | ConvertTo-Json -Compress))
        }
    }
    if ($events.Count -gt 0) { Add-Content -LiteralPath (Join-Path $Dir 'lab-stage.jsonl') -Value ($events -join "`r`n") -Encoding UTF8 }
} catch { L ('stage parse fail: ' + $_.Exception.Message) }

# 停止 ETW -> 复制 -> 重新启动，得到 BTH/WLAN 原始 ETL
try {
    $trace = Join-Path $PSScriptRoot 'Lab-EtwTrace.ps1'
    if (Test-Path -LiteralPath $trace) {
        & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $trace -Stop | Out-Null
        $etwSrc = 'C:\ProgramData\HwPcMod\lab\etw'
        $etwDst = Join-Path $Dir 'etw'
        New-Item -ItemType Directory -Force -Path $etwDst | Out-Null
        if (Test-Path -LiteralPath $etwSrc) {
            Get-ChildItem -LiteralPath $etwSrc -File -ErrorAction SilentlyContinue | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $etwDst $_.Name) -Force -ErrorAction SilentlyContinue
            }
        }
        & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $trace | Out-Null
    }
    $pktTrace = Join-Path $PSScriptRoot 'Lab-PacketTrace.ps1'
    if (Test-Path -LiteralPath $pktTrace) {
        & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $pktTrace -Stop | Out-Null
        $pktSrc = 'C:\ProgramData\HwPcMod\lab\packets'
        $pktDst = Join-Path $Dir 'packets'
        New-Item -ItemType Directory -Force -Path $pktDst | Out-Null
        if (Test-Path -LiteralPath $pktSrc) {
            Get-ChildItem -LiteralPath $pktSrc -File -ErrorAction SilentlyContinue | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $pktDst $_.Name) -Force -ErrorAction SilentlyContinue }
        }
        & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $pktTrace | Out-Null
    }
} catch { L ('etw rotate fail: ' + $_.Exception.Message) }

L 'deep snapshot done'
exit 0
