#requires -Version 5.1
# 一次性 P2P 状态快照。不注册任务、不持续采集、不抓屏幕。
param([string]$OutFile = '')
$ErrorActionPreference = 'Continue'
$stateDir = 'C:\ProgramData\HwPcMod\p2p'
New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
if (-not $OutFile) { $OutFile = Join-Path $stateDir ('snapshot-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt') }
$lines = New-Object System.Collections.Generic.List[string]
function Add([string]$s) { $lines.Add($s) }
function Add-Section([string]$title) { Add ''; Add ('===== ' + $title + ' =====') }

Add ('HwPcMod P2P 状态快照 ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
Add-Section '模式与文件'
foreach ($p in @('C:\ProgramData\HwPcMod\ble-mode.json','C:\ProgramData\HwPcMod\p2p\auto-state.json','C:\ProgramData\HwPcMod\p2p\set-mode.log')) {
    Add ('--- ' + $p)
    if (Test-Path -LiteralPath $p) { Get-Content -LiteralPath $p -Tail 20 -ErrorAction SilentlyContinue | ForEach-Object { Add $_ } } else { Add '(missing)' }
}
foreach ($p in @('C:\Program Files\Huawei\PCManager\RealtekWiFi.dll','C:\Program Files\Huawei\PCManager\RealtekWiFi_orig.dll','C:\Program Files\Huawei\PCManager\HiConnectivityService.exe')) {
    if (Test-Path -LiteralPath $p) {
        $item = Get-Item -LiteralPath $p
        Add ('{0} | {1} B | {2} | {3}' -f $p, $item.Length, $item.LastWriteTime.ToString('o'), (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash)
    } else { Add ('MISSING | ' + $p) }
}
Add-Section '网卡（含隐藏）'
Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | ForEach-Object {
    Add ('{0} | {1} | {2} | {3} | {4} | idx={5} | {6}' -f $_.Name, $_.InterfaceDescription, $_.Status, $_.MacAddress, $_.DriverVersion, $_.InterfaceIndex, $_.InterfaceGuid)
}
Add-Section 'Wi-Fi Direct PnP'
Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match 'Wi-Fi Direct' -or $_.InstanceId -match 'VWIFIMP_WFD' } | ForEach-Object { Add ('{0} | {1} | {2}' -f $_.Status, $_.FriendlyName, $_.InstanceId) }
Add-Section 'softApID'
try {
    $v = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Huawei\PCManager' -Name 'softApID' -ErrorAction Stop
    Add (([BitConverter]::ToString($v.softApID)).Replace('-', ''))
} catch { Add '(missing)' }
Add-Section 'hostednetwork'
try { (& netsh.exe wlan show hostednetwork 2>&1) | ForEach-Object { Add $_ } } catch { Add ('netsh failed: ' + $_.Exception.Message) }
Add-Section 'WLAN WFD 事件（最近 20 条）'
try {
    Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-WLAN-AutoConfig/Operational'; Id = 8005,8006,8007,8008 } -MaxEvents 400 -ErrorAction Stop |
        Where-Object { $_.Message -match 'WFD_GROUP_OWNER_PROFILE|DIRECT-' } |
        Select-Object -First 20 |
        ForEach-Object { Add (($_.TimeCreated.ToString('o') + ' | ' + (($_.Message -split "`r?`n")[0..6] -join ' / '))) }
} catch { Add ('event log failed: ' + $_.Exception.Message) }
Add-Section 'HiConnectivityService SoftAP 近期日志'
$svcLog = 'C:\ProgramData\Comms\PCManager\log\admin\HiConnectivityService.log'
if (Test-Path -LiteralPath $svcLog) {
    Get-Content -LiteralPath $svcLog -Tail 4000 -ErrorAction SilentlyContinue |
        Select-String -Pattern 'GetSoftapAdapterIndex|CreateSoftAP|GetAdapterIfaceInfoByType|go already exist|SoftAp' |
        Select-Object -Last 40 | ForEach-Object { Add ($_.Line) }
} else { Add '(missing)' }
Add-Section 'HwMirror 近期错误'
$mirrorLog = 'C:\ProgramData\Comms\PCManager\log\usr\HwMirror.log'
if (Test-Path -LiteralPath $mirrorLog) {
    Get-Content -LiteralPath $mirrorLog -Tail 4000 -ErrorAction SilentlyContinue |
        Select-String -Pattern 'Connect process dev failed|Start multi device Process failed|MSDPSinkSoftBus|ErrorCode' |
        Select-Object -Last 20 | ForEach-Object { Add ($_.Line) }
} else { Add '(missing)' }
[IO.File]::WriteAllLines($OutFile, $lines, (New-Object Text.UTF8Encoding($true)))
Write-Host ('snapshot: ' + $OutFile)