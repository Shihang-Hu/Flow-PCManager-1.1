#requires -Version 5.1
<#
.SYNOPSIS
    切换 HwPcMod P2P 承载模式。
.DESCRIPTION
    auto   : 原生优先；检测到厂商 WFD 缺口或非白名单 PCI 无线网卡时安装归一化/兜底代理
    native : 恢复原厂 RealtekWiFi.dll，不接管
    compat : 强制安装归一化代理
    lab    : compat + 详细日志（仅命令行，不在维护中心暴露）
#>
param(
    [ValidateSet('auto','native','compat','lab')]
    [string]$Mode = 'auto',
    [switch]$DryRun,
    [switch]$Force,
    [switch]$Uninstall,
    [switch]$UserExplicit
)
$ErrorActionPreference = 'Continue'
$pcmDir = 'C:\Program Files\Huawei\PCManager'
$dll = Join-Path $pcmDir 'RealtekWiFi.dll'
$orig = Join-Path $pcmDir 'RealtekWiFi_orig.dll'
$proxy = Join-Path $PSScriptRoot 'RealtekWiFi.dll'
$stateDir = 'C:\ProgramData\HwPcMod\p2p'
$log = Join-Path $stateDir 'set-mode.log'
$config = 'C:\ProgramData\HwPcMod\ble-mode.json'
$stateJson = Join-Path $stateDir 'auto-state.json'
$lockFile = 'C:\ProgramData\HwPcMod\installer.lock'
$officialHash = 'C1598BA4BBD6073A3FC86B8D282D468C2BA4527EE3F9376FD3DE40CAF5AA1DC1'
$knownOldProxyHashes = @(
    'FECC485EC6F9902FD33DD2CAF74CFD7FED47378486258DFF15390E331A329CE4',
    '5D0D48874BCE469E0B91BC9F67D6FDCE5AD78FB93AA5AB1797568D91791D8105',
    'C6B98B51F62C4EF43815E888DB0A665758026786E7B17EADF062217CDD3B6EF9',
    '3C2A0E74629FAF96E6BE92B1AA4CF64B44850D83A29876D697A64C5942A19272',
    'E13955B044F5D851DE1F8362E3527134DA3CB996A7414F632922D5EA1095F151',
    '2564AF6FF8ADA40DCB3A9B7CD87DB4CB9C45EB19CB7DB5917CF6736DB2327318',
    'AFF3437041D4AB80BBF478791494A3F0D6B57DC845D14BAEF5C0669D272AA240'
)
New-Item -ItemType Directory -Force -Path $stateDir | Out-Null

function L([string]$m) {
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m
    try { Add-Content -LiteralPath $log -Value $line -Encoding UTF8 } catch {}
    Write-Host $line
}
function Test-Admin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}
function HashOrEmpty([string]$p) {
    if (Test-Path -LiteralPath $p) { return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
    return ''
}
function Ensure-MoveFileEx {
    if (-not ('HwP2pMoveFileEx' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class HwP2pMoveFileEx {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool MoveFileExW(string existingFileName, string newFileName, int flags);
}
'@
    }
}
function Pause-GuardTasks {
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path $lockFile -Parent) | Out-Null
        Set-Content -LiteralPath $lockFile -Value ('p2p:' + (Get-Date).ToString('o')) -Encoding UTF8
    } catch {}
    foreach ($tn in @('HwPcMod-ReconnectGuard','HwPcMod-SynergyGuard','HwPcMod-RemoteKeepAlive')) {
        try {
            $t = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
            if ($t -and $t.State -eq 'Running') { Stop-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue }
        } catch {}
    }
    try {
        foreach ($pr in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match 'Reconnect-Guard\.ps1' })) {
            try { Stop-Process -Id $pr.ProcessId -Force -ErrorAction SilentlyContinue } catch {}
        }
    } catch {}
}
function Resume-GuardTasks {
    try { Remove-Item -LiteralPath $lockFile -Force -ErrorAction SilentlyContinue } catch {}
    foreach ($tn in @('HwPcMod-ReconnectGuard','HwPcMod-SynergyGuard','HwPcMod-RemoteKeepAlive')) {
        try {
            $t = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
            if ($t -and $t.State -ne 'Running') { Start-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue }
        } catch {}
    }
}
function Stop-HiConn {
    foreach ($svcName in @('HwDistributedMainService','HiConnectivityService')) {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if ($svc -and $svc.Status -ne 'Stopped') {
            try { & sc.exe stop $svcName 2>&1 | Out-Null } catch {}
        }
    }
    for ($i = 0; $i -lt 16; $i++) {
        Start-Sleep -Milliseconds 250
        $s1 = Get-Service -Name 'HiConnectivityService' -ErrorAction SilentlyContinue
        $s2 = Get-Service -Name 'HwDistributedMainService' -ErrorAction SilentlyContinue
        if ((-not $s1 -or $s1.Status -eq 'Stopped') -and (-not $s2 -or $s2.Status -eq 'Stopped')) { break }
    }
    foreach ($pn in @('HiConnectivityService','HwDistributedMainService','HwMirror','HwMirrorDragDropWnd','HwMdcCenter','HwMdcCenterHelper')) {
        try { Get-Process -Name $pn -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue } catch {}
    }
    Start-Sleep -Milliseconds 500
}
function Start-HiConn {
    $ok = $false
    try {
        $svc = Get-Service -Name 'HiConnectivityService' -ErrorAction SilentlyContinue
        if ($svc) {
            if ($svc.Status -ne 'Running') { Start-Service -Name 'HiConnectivityService' -ErrorAction Stop }
            for ($i = 0; $i -lt 20; $i++) {
                Start-Sleep -Milliseconds 400
                $svc = Get-Service -Name 'HiConnectivityService' -ErrorAction SilentlyContinue
                if ($svc -and $svc.Status -eq 'Running') { $ok = $true; break }
            }
        }
    } catch {
        L ('Start-HiConn error: ' + $_.Exception.Message)
    }
    try { Start-Service -Name 'HwDistributedMainService' -ErrorAction SilentlyContinue } catch {}
    return $ok
}
function Copy-WithRetry([string]$src, [string]$dst) {
    Ensure-MoveFileEx
    $srcHash = HashOrEmpty $src
    try {
        $dir = Split-Path -Path $dst -Parent
        $leaf = Split-Path -Path $dst -Leaf
        foreach ($old in @(Get-ChildItem -LiteralPath $dir -Filter ($leaf + '.hwold-*') -File -ErrorAction SilentlyContinue)) {
            try { Remove-Item -LiteralPath $old.FullName -Force -ErrorAction SilentlyContinue } catch {}
        }
    } catch {}
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $tmp = $dst + '.p2pnew'
        try {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            Copy-Item -LiteralPath $src -Destination $tmp -Force -ErrorAction Stop
            if ((HashOrEmpty $tmp) -ne $srcHash) { throw 'temp copy hash mismatch' }
            # 1) Win32 MoveFileExW(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH = 0x9)
            $moved = [HwP2pMoveFileEx]::MoveFileExW($tmp, $dst, 9)
            if (-not $moved) {
                $err = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
                # 2) NTFS 改名让位法（Rename-Aside）：绕开 SEC_IMAGE 占用，免重启立即生效
                $aside = $dst + '.hwold-' + (Get-Date -Format 'yyyyMMddHHmmssfff')
                if ((Test-Path -LiteralPath $dst) -and [HwP2pMoveFileEx]::MoveFileExW($dst, $aside, 1)) {
                    $placed = [HwP2pMoveFileEx]::MoveFileExW($tmp, $dst, 9)
                    if (-not $placed) {
                        try {
                            [IO.File]::Copy($tmp, $dst, $true)
                            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                        } catch {
                            [void][HwP2pMoveFileEx]::MoveFileExW($aside, $dst, 1)
                            throw
                        }
                    }
                    try { Remove-Item -LiteralPath $aside -Force -ErrorAction Stop } catch { [void][HwP2pMoveFileEx]::MoveFileExW($aside, $null, 4) }
                    L ('rename-aside atomic replace succeeded -> ' + $dst)
                } else {
                    try {
                        [IO.File]::Copy($tmp, $dst, $true)
                        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                    } catch {
                        throw ('MoveFileExW failed win32=' + $err + '; File.Copy failed: ' + $_.Exception.Message)
                    }
                }
            }
            if ((HashOrEmpty $dst) -eq $srcHash) { return 'ok' }
            throw 'post-replace hash mismatch'
        } catch {
            L ('copy attempt ' + $attempt + ' failed: ' + $_.Exception.Message)
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            if ($attempt -lt 3) {
                Stop-HiConn
                Start-Sleep -Milliseconds 600
            }
        }
    }
    # 最后兜底：排入重启原子替换，不让补丁静默丢失
    try {
        $pendingSrc = Join-Path $stateDir 'RealtekWiFi.dll.p2p-pending'
        Copy-Item -LiteralPath $src -Destination $pendingSrc -Force -ErrorAction Stop
        if ([HwP2pMoveFileEx]::MoveFileExW($pendingSrc, $dst, 5)) {
            L ('PENDING_REBOOT: direct replace locked, scheduled reboot replace -> ' + $dst)
            return 'pending'
        }
    } catch {
        L ('pending reboot schedule failed: ' + $_.Exception.Message)
    }
    return 'failed'
}
function Write-P2pMode([string]$m) {
    if ($Uninstall) {
        if (-not $DryRun) {
            try {
                if (Test-Path -LiteralPath $config) { Remove-Item -LiteralPath $config -Force -ErrorAction SilentlyContinue }
            } catch {}
        }
        return
    }
    $obj = $null
    if (Test-Path -LiteralPath $config) {
        try { $obj = Get-Content -LiteralPath $config -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
    }
    if ($null -eq $obj) { $obj = [pscustomobject]@{ mode = 'auto' } }
    if (-not ($obj.PSObject.Properties.Name -contains 'mode')) {
        $obj | Add-Member -NotePropertyName mode -NotePropertyValue 'auto' -Force
    }
    $obj | Add-Member -NotePropertyName p2p -NotePropertyValue $m -Force
    $obj | Add-Member -NotePropertyName p2pSource -NotePropertyValue $(if ($UserExplicit) { 'user' } else { 'installer' }) -Force
    $obj | Add-Member -NotePropertyName p2pUpdatedAt -NotePropertyValue (Get-Date).ToString('o') -Force
    if (-not $DryRun) {
        try { $obj | ConvertTo-Json -Compress | Set-Content -LiteralPath $config -Encoding UTF8 } catch { L ('写配置失败: ' + $_.Exception.Message) }
    }
}

if (-not (Test-Admin) -and -not $DryRun) { L '需要管理员权限'; exit 5 }
foreach ($taskName in @('HwPcMod-LabCapture','HwPcMod-LabGuard')) {
    try {
        if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) {
            Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
            L ('已移除 beta4.1 遗留任务: ' + $taskName)
        }
    } catch {}
}
if (-not (Test-Path -LiteralPath $pcmDir)) {
    if ($Uninstall) {
        Write-P2pMode 'native'
        L ('uninstall: PCManager 目录不存在，已清理配置文件: ' + $pcmDir)
        exit 0
    }
    L ('PCManager 目录不存在: ' + $pcmDir); exit 2
}
if (-not (Test-Path -LiteralPath $proxy)) { L ('代理 DLL 不存在: ' + $proxy); exit 2 }

$proxyHash = (Get-FileHash -LiteralPath $proxy -Algorithm SHA256).Hash
$curHash = HashOrEmpty $dll
$isProxy = ($curHash -eq $proxyHash)
$isOldProxy = ($curHash -in $knownOldProxyHashes)
$isOfficial = ($curHash -eq $officialHash)

$adapters = @(Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue)
$msWfd = @($adapters | Where-Object { $_.Status -ne 'Not Present' -and $_.InterfaceDescription -match '^Microsoft Wi-Fi Direct Virtual Adapter' })
$legacyWcn = @($adapters | Where-Object { $_.Status -ne 'Not Present' -and $_.InterfaceDescription -match '^Qualcomm WCN685x Wi-Fi 6E Dual Band Simultaneous \(DBS\) WiFiCx Network Adapter' })
$vendorWfd = @($adapters | Where-Object {
    $_.Status -ne 'Not Present' -and (
        $_.PhysicalMediaType -match '802\.11' -or
        $_.MediaType -match '802\.11' -or
        $_.InterfaceDescription -match 'Wi-?Fi|Wireless|WLAN|802\.11|WiFiCx|RZ6|RZ7|MT79|MT7'
    )
})
# 非华为白名单 PCI/USB 无线网卡（如 MediaTek VEN_14C3 / USB\VID_0E8D：RZ616/MT7921/MT7922/MT7925/MT7927，Broadcom VEN_14E4 等）
# 需启用代理的内存厂商兜底，否则 HiConnectivityService 报 NO_WIFI / 扫码页提示“开启蓝牙和 WLAN”
$nonWhitelistWifi = @($vendorWfd | Where-Object {
    (
        $_.PnPDeviceID -match '(?i)^PCI\\VEN_' -and
        $_.PnPDeviceID -notmatch '(?i)VEN_(8086|10EC|17CB|19E5)'
    ) -or (
        $_.PnPDeviceID -match '(?i)^USB\\VID_' -and
        $_.PnPDeviceID -notmatch '(?i)VID_(8086|8087|10EC|0BDA|17CB|19E5)'
    )
})
# 老一代 Intel 网卡/蓝牙（如 AC 3165/7265/8265/9260/9560，PID 07DC/0A2A/0A2B/0AA7/0AAA/0025）
# 以及 Intel Wi-Fi 7（BE200/BE201/BE202/BE211/BE213/Killer BE1750，含 PCI\VEN_8086 蓝牙与 PID 0036/0037/0038/0039）私有 HCI 多广播常失败，
# 需要加载代理开启 Intel BLE 原生优先+失败自动回退 WinRT；
# AX200/AX201/AX210/AX211 与 Realtek 8852BE/CE 不命中此条件，保持 100% 原厂零改动。
$intelLegacyOrPciBt = @()
try {
    $intelLegacyOrPciBt = @(Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -eq 'OK' -and (
            $_.InstanceId -match '(?i)VID_8087&PID_(07DC|0A2A|0A2B|0AA7|0AAA|0025|0036|0037|0038|0039)' -or
            $_.InstanceId -match '(?i)^PCI\\VEN_8086'
        )
    })
} catch {}
$intelLegacyOrWifi7 = @($vendorWfd | Where-Object {
    $_.InterfaceDescription -match '(?i)Intel.*(Dual Band Wireless-AC|Wireless-AC\s*(316|726|826|926|946|956)|Wireless-N)' -or
    $_.InterfaceDescription -match '(?i)(Intel|Killer).*(BE2\d\d|BE175\d|Wi-Fi\s*7)'
})
$needWfdProxy = (($msWfd.Count -eq 0) -and ($legacyWcn.Count -eq 0) -and ($vendorWfd.Count -gt 0))
$needVendorFallback = ($nonWhitelistWifi.Count -gt 0)
$needIntelBleFallback = (($intelLegacyOrPciBt.Count -gt 0) -or ($intelLegacyOrWifi7.Count -gt 0))
$needProxy = ($needWfdProxy -or $needVendorFallback -or $needIntelBleFallback)
$vendorText = (@($vendorWfd | ForEach-Object { $_.InterfaceDescription + '/' + $_.Status + '/' + $_.MacAddress }) -join '; ')

L ('start mode=' + $Mode + ' dryrun=' + [bool]$DryRun + ' proxy=' + $proxyHash)
L ('current=' + $curHash + ' isProxy=' + $isProxy + ' isOldProxy=' + $isOldProxy + ' isOfficial=' + $isOfficial)
L ('detect msWfd=' + $msWfd.Count + ' legacyWcn=' + $legacyWcn.Count + ' vendorWfd=' + $vendorWfd.Count + ' nonWhitelist=' + $nonWhitelistWifi.Count + ' intelBleFallback=' + $needIntelBleFallback + ' need=' + $needProxy + ' [' + $vendorText + ']')

function Install-Proxy {
    if ($isProxy) { L '代理已安装'; return $true }
    if (-not (Test-Path -LiteralPath $dll)) { L 'RealtekWiFi.dll 不存在'; return $false }
    if (-not $isOfficial -and -not $isOldProxy -and -not $Force) {
        L ('未知 RealtekWiFi 版本，拒绝替换（需要 -Force）: ' + $curHash)
        return $false
    }
    if (-not (Test-Path -LiteralPath $orig)) {
        if ($isOldProxy) {
            L '检测到旧版代理但没有 RealtekWiFi_orig.dll 原厂备份，拒绝覆盖'
            return $false
        }
        if ($DryRun) { L ('将备份原厂 DLL -> ' + $orig) }
        else {
            try { Copy-Item -LiteralPath $dll -Destination $orig -Force -ErrorAction Stop; L ('已备份原厂 DLL -> ' + $orig) }
            catch { L ('备份失败: ' + $_.Exception.Message); return $false }
        }
    }
    if ($DryRun) { L '将安装通用 WiFiCx 归一化代理'; return $true }
    Pause-GuardTasks
    try {
        Stop-HiConn
        $res = Copy-WithRetry $proxy $dll
        if ($res -eq 'failed') {
            L '安装代理失败（3 次重试后仍失败）'
            $null = Start-HiConn
            return $false
        }
        if ($res -eq 'pending') {
            $null = Start-HiConn
            return $true
        }
        $svcOk = Start-HiConn
        if (-not $svcOk) {
            L 'ROLLBACK: 安装代理后 HiConnectivityService 未能启动，自动恢复原厂 DLL'
            Stop-HiConn
            if (Test-Path -LiteralPath $orig) {
                $null = Copy-WithRetry $orig $dll
            }
            $null = Start-HiConn
            return $false
        }
        $newHash = HashOrEmpty $dll
        L ('代理安装完成且服务 Running: ' + $newHash)
        return ($newHash -eq $proxyHash)
    } finally {
        Resume-GuardTasks
    }
}
function Restore-Original {
    if (-not (Test-Path -LiteralPath $orig)) {
        if ($isProxy -or $isOldProxy) { L '检测到代理但没有 RealtekWiFi_orig.dll，无法恢复'; return $false }
        L '当前已是原厂 DLL，无需恢复'
        return $true
    }
    if ($DryRun) { L '将恢复原厂 DLL'; return $true }
    Pause-GuardTasks
    try {
        Stop-HiConn
        $res = Copy-WithRetry $orig $dll
        if ($res -eq 'failed') {
            L '恢复原厂失败（3 次重试后仍失败）'
            $null = Start-HiConn
            return $false
        }
        $null = Start-HiConn
        if ($res -eq 'pending') { return $true }
        $newHash = HashOrEmpty $dll
        L ('已恢复原厂 RealtekWiFi.dll: ' + $newHash)
        return ($newHash -eq $officialHash -or ($newHash -ne $proxyHash -and $newHash -notin $knownOldProxyHashes))
    } finally {
        Resume-GuardTasks
    }
}

$action = 'none'
$ok = $true
switch ($Mode) {
    'native' {
        if ($isProxy -or $isOldProxy -or (Test-Path -LiteralPath $orig)) { $ok = Restore-Original; $action = 'restore' }
        else { $action = 'native-noop' }
    }
    'auto' {
        if ($needProxy) {
            $ok = Install-Proxy
            $action = if ($ok) { 'install' } else { 'install-failed' }
        } elseif ($isProxy -or $isOldProxy) {
            $ok = Restore-Original
            $action = 'auto-restore'
        } else {
            $action = 'native-noop'
        }
    }
    'compat' {
        $ok = Install-Proxy
        $action = if ($ok) { 'install' } else { 'install-failed' }
    }
    'lab' {
        $ok = Install-Proxy
        $action = if ($ok) { 'install-lab' } else { 'install-failed' }
    }
}

if ($ok) { Write-P2pMode $Mode }
$state = [ordered]@{
    time = (Get-Date).ToString('o')
    mode = $Mode
    dryRun = [bool]$DryRun
    action = $action
    needProxy = $needProxy
    needWfdProxy = $needWfdProxy
    needVendorFallback = $needVendorFallback
    needIntelBleFallback = $needIntelBleFallback
    msWfd = $msWfd.Count
    vendorWfd = $vendorWfd.Count
    nonWhitelistWifi = $nonWhitelistWifi.Count
    vendorDetail = $vendorText
    currentHash = (HashOrEmpty $dll)
    proxyHash = $proxyHash
    isProxy = ((HashOrEmpty $dll) -eq $proxyHash)
    ok = [bool]$ok
}
try { $state | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $stateJson -Encoding UTF8 } catch {}
L ('done mode=' + $Mode + ' action=' + $action + ' ok=' + [bool]$ok)
if ($ok) { exit 0 } else { exit 3 }
