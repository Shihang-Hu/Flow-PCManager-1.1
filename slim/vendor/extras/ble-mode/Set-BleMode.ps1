#requires -Version 5.1
<#
.SYNOPSIS
    切换 HwPcMod 蓝牙广播模式。
.DESCRIPTION
    auto   : Intel / 高通 / 华为网卡保持原厂 RealtekBTHuawei.dll；
             Realtek 网卡（含 8852BE/8852BE-VT/8922AE 等）安装原生优先+失败自动回退 WinRT 的代理（华为 OEM 原生零改动，零售瑞昱自动走 WinRT BLE）；
             非白名单 PCI 无线网卡（如联发科 RZ616/MT792x VEN_14C3）自动启用 WinRT 通用 BLE 代理
    native : 恢复原厂 RealtekBTHuawei.dll，不接管
    compat : 强制启用 Windows WinRT BLE 广播代理
    lab    : 实验模式（Windows BLE + 详细日志，仅命令行）
#>
param(
    [ValidateSet('auto','native','compat','lab')]
    [string]$Mode = 'auto',
    [switch]$Force,
    [switch]$Uninstall,
    [switch]$UserExplicit
)
$ErrorActionPreference = 'Continue'
$pcmDir = 'C:\Program Files\Huawei\PCManager'
$dll = Join-Path $pcmDir 'RealtekBTHuawei.dll'
$orig = Join-Path $pcmDir 'RealtekBTHuawei.orig.dll'
$proxy = Join-Path $PSScriptRoot 'RealtekBTHuawei.dll'
$config = 'C:\ProgramData\HwPcMod\ble-mode.json'
$logDir = 'C:\ProgramData\HwPcMod\ble-mode'
$log = Join-Path $logDir 'set-mode.log'
$lockFile = 'C:\ProgramData\HwPcMod\installer.lock'
$officialBtHash = 'BCD3FBC6F4F46B9712D26B12CBCE9FE4A4FEBE6029CB23164DB2F3EA37AD148B'
$knownOldBleProxyHashes = @(
    '260B4DD76CDA4CDCE0BDDBE7F3C2DB5C831667B814AB53B5A53F6AA037F4BC78',
    '6F42BF951A1CEB8825AD326D14A71F8FC08D1B5AB7F7BFEFECEF19E0C2EF785A',
    'DF3C0FAACA6BAD078930082964C67B23BFB49EC8959D2C75656C069D378E95EE',
    '776F484BC8D8FD875BF21E18B72EACAFC91FF638F7166982B9AA7FF907229CAB',
    'D68C09D31258D24ECC914B5433305A1D66061BDD035265598C0D9337772B3EB6',
    '21CE3A1FF32130313F51919AC7D38C1A176116551C81AF34F89179F3C223C21C'
)
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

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
function Ensure-MoveFileEx {
    if (-not ('HwBleMoveFileEx' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class HwBleMoveFileEx {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool MoveFileExW(string existingFileName, string newFileName, int flags);
}
'@
    }
}
function Pause-GuardTasks {
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path $lockFile -Parent) | Out-Null
        Set-Content -LiteralPath $lockFile -Value ('ble:' + (Get-Date).ToString('o')) -Encoding UTF8
    } catch {}
    foreach ($tn in @('HwPcMod-ReconnectGuard','HwPcMod-SynergyGuard','HwPcMod-RemoteKeepAlive')) {
        try {
            $t = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
            if ($t -and $t.State -eq 'Running') { Stop-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue }
        } catch {}
    }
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

if (-not (Test-Admin)) { L '需要管理员权限'; exit 5 }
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
        try { Remove-Item -LiteralPath $config -Force -ErrorAction SilentlyContinue } catch {}
        L ('uninstall: PCManager 目录不存在，已清理配置文件: ' + $pcmDir)
        exit 0
    }
    L ('PCManager 目录不存在: ' + $pcmDir); exit 2
}
if (-not (Test-Path -LiteralPath $proxy)) { L ('代理 DLL 不存在: ' + $proxy); exit 2 }

$proxyHash = (Get-FileHash -LiteralPath $proxy -Algorithm SHA256).Hash
$isRealtek = $false
$isNonWhitelistMtk = $false
$hasRealtekBt = $false
$hasThirdPartyBt = $false
$wlan = $null
try {
    $allWifi = @(Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -ne 'Not Present' -and (
            $_.InterfaceDescription -match 'Wireless|Wi-?Fi|WLAN|802\.11|8852|8822|8821|8922|RZ6|RZ7|MT79|MT7' -or
            $_.PhysicalMediaType -match '802\.11' -or
            $_.MediaType -match '802\.11'
        )
    })
    $wlan = $allWifi | Where-Object { $_.InterfaceDescription -match 'Realtek' -or $_.PnPDeviceID -match '(?i)VEN_10EC|VID_0BDA' } | Select-Object -First 1
    if ($wlan) { $isRealtek = $true }
    $nonWl = @($allWifi | Where-Object {
        (
            $_.PnPDeviceID -match '(?i)^PCI\\VEN_' -and
            $_.PnPDeviceID -notmatch '(?i)VEN_(8086|10EC|17CB|19E5)'
        ) -or (
            $_.PnPDeviceID -match '(?i)^USB\\VID_' -and
            $_.PnPDeviceID -notmatch '(?i)VID_(8086|8087|10EC|0BDA|17CB|19E5)'
        )
    })
    if ($nonWl.Count -gt 0) {
        $isNonWhitelistMtk = $true
        if (-not $wlan) { $wlan = $nonWl[0] }
    }
    # 注意：VID_13D3（AzureWave）既代工 Realtek 也大量代工联发科 RZ616/MT792x 模组，
    # 不能把 VID_13D3 一律当成 Realtek 蓝牙；仅 VID_0BDA 或设备名含 Realtek 才判定为瑞昱蓝牙。
    $btRadios = @(Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -eq 'OK' -and
        $_.InstanceId -match '^(USB|PCI|SDIO)\\' -and
        $_.FriendlyName -notmatch '(?i)Microsoft|RFCOMM|Transport|枚举器|通用'
    })
    $rtkBt = $btRadios | Where-Object { $_.InstanceId -match '(?i)VID_0BDA' -or $_.FriendlyName -match '(?i)Realtek' } | Select-Object -First 1
    if ($rtkBt) { $hasRealtekBt = $true }
    $hasIntelOrQcomBt = @($btRadios | Where-Object {
        $_.InstanceId -match '(?i)VID_8087|^PCI\\VEN_8086|VID_0489&PID_E0|VID_0CF3|VID_17CB' -or
        $_.FriendlyName -match '(?i)Intel|Qualcomm|FastConnect|QCA'
    }).Count -gt 0
    # 纯有线台式机或外接第三方 USB 蓝牙适配器（CSR/Broadcom/Barrot/MediaTek 等）无 Intel/高通蓝牙时启用 WinRT BLE 代理
    if ($btRadios.Count -gt 0 -and -not $hasRealtekBt -and -not $hasIntelOrQcomBt) {
        $hasThirdPartyBt = $true
    }
} catch {}
$needRealtekAutoBle = ($isRealtek -or $hasRealtekBt)
$needGenericBleForNonWl = (($isNonWhitelistMtk -or $hasThirdPartyBt) -and -not $needRealtekAutoBle)
$needBleProxyInAuto = ($needRealtekAutoBle -or $needGenericBleForNonWl)
L ('start mode=' + $Mode + ' uninstall=' + [bool]$Uninstall + ' userExplicit=' + [bool]$UserExplicit + ' proxy=' + $proxyHash + ' realtek=' + $isRealtek + ' rtkBt=' + $hasRealtekBt + ' thirdPartyBt=' + $hasThirdPartyBt + ' nonWhitelist=' + $isNonWhitelistMtk + ' needAutoProxy=' + $needBleProxyInAuto + $(if ($wlan) { ' nic=' + $wlan.InterfaceDescription } else { '' }))

function Stop-Huawei {
    foreach ($s in @('HwDistributedMainService','HiConnectivityService')) {
        try { & sc.exe stop $s 2>&1 | Out-Null } catch {}
    }
    Start-Sleep -Milliseconds 900
    foreach ($n in @('HwMdcCenter','HwMdcCenterHelper','HiConnectivityService')) {
        try { Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue } catch {}
    }
    Start-Sleep -Milliseconds 600
}
function Start-Huawei {
    foreach ($s in @('HwPCCoreService','MBAMainService','HiConnectivityService','HwDistributedMainService')) {
        try { Start-Service -Name $s -ErrorAction SilentlyContinue } catch {}
    }
}
function Write-Mode([string]$m) {
    if ($Uninstall) {
        try {
            if (Test-Path -LiteralPath $config) { Remove-Item -LiteralPath $config -Force -ErrorAction SilentlyContinue }
        } catch {}
        return
    }
    $obj = [ordered]@{
        mode       = $m
        modeSource = $(if ($UserExplicit) { 'user' } else { 'installer' })
        updatedAt  = (Get-Date).ToString('o')
    }
    if (Test-Path -LiteralPath $config) {
        try {
            $old = Get-Content -LiteralPath $config -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($old.PSObject.Properties.Name -contains 'p2p') { $obj.p2p = [string]$old.p2p }
            if ($old.PSObject.Properties.Name -contains 'p2pSource') { $obj.p2pSource = [string]$old.p2pSource }
            if ($old.PSObject.Properties.Name -contains 'p2pUpdatedAt') { $obj.p2pUpdatedAt = [string]$old.p2pUpdatedAt }
        } catch {}
    }
    try { $obj | ConvertTo-Json -Compress | Set-Content -LiteralPath $config -Encoding UTF8 } catch { L ('写配置失败: ' + $_.Exception.Message) }
}
function Get-HashOrEmpty([string]$p) {
    if (Test-Path -LiteralPath $p) { return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
    return ''
}
function Replace-DllAtomic([string]$src, [string]$dst) {
    Ensure-MoveFileEx
    $srcHash = Get-HashOrEmpty $src
    try {
        $dir = Split-Path -Path $dst -Parent
        $leaf = Split-Path -Path $dst -Leaf
        foreach ($old in @(Get-ChildItem -LiteralPath $dir -Filter ($leaf + '.hwold-*') -File -ErrorAction SilentlyContinue)) {
            try { Remove-Item -LiteralPath $old.FullName -Force -ErrorAction SilentlyContinue } catch {}
        }
    } catch {}
    for ($i = 1; $i -le 3; $i++) {
        $tmp = $dst + '.blenew'
        try {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            Copy-Item -LiteralPath $src -Destination $tmp -Force -ErrorAction Stop
            if ([HwBleMoveFileEx]::MoveFileExW($tmp, $dst, 9)) {
                if ((Get-HashOrEmpty $dst) -eq $srcHash) { return $true }
            }
            # NTFS 改名让位法（Rename-Aside）：即使目标 DLL 仍被进程映射也能免重启立即替换
            $aside = $dst + '.hwold-' + (Get-Date -Format 'yyyyMMddHHmmssfff')
            if ((Test-Path -LiteralPath $dst) -and [HwBleMoveFileEx]::MoveFileExW($dst, $aside, 1)) {
                $placed = [HwBleMoveFileEx]::MoveFileExW($tmp, $dst, 9)
                if (-not $placed) {
                    try {
                        [IO.File]::Copy($tmp, $dst, $true)
                        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                    } catch {
                        [void][HwBleMoveFileEx]::MoveFileExW($aside, $dst, 1)
                        throw
                    }
                }
                try { Remove-Item -LiteralPath $aside -Force -ErrorAction Stop } catch { [void][HwBleMoveFileEx]::MoveFileExW($aside, $null, 4) }
                L ('rename-aside atomic replace succeeded -> ' + $dst)
                if ((Get-HashOrEmpty $dst) -eq $srcHash) { return $true }
            }
            [IO.File]::Copy($tmp, $dst, $true)
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            if ((Get-HashOrEmpty $dst) -eq $srcHash) { return $true }
        } catch {
            L ('replace attempt ' + $i + ' failed: ' + $_.Exception.Message)
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            if ($i -lt 3) { Stop-Huawei; Start-Sleep -Milliseconds 500 }
        }
    }
    return $false
}

$currentHash = Get-HashOrEmpty $dll
$isProxy = ($currentHash -eq $proxyHash)
$isOldBleProxy = ($currentHash -in $knownOldBleProxyHashes)
$backupHash = Get-HashOrEmpty $orig
L ('current=' + $currentHash + ' isProxy=' + $isProxy + ' isOldProxy=' + $isOldBleProxy + ' backup=' + $backupHash)

if ($Mode -eq 'native') {
    Pause-GuardTasks
    try {
        Stop-Huawei
        if (Test-Path -LiteralPath $orig) {
            if (-not (Replace-DllAtomic $orig $dll)) {
                L '恢复原厂 DLL 失败'
                Start-Huawei
                exit 3
            }
            L '已恢复原厂 RealtekBTHuawei.dll'
        } elseif (-not $isProxy -and -not $isOldBleProxy) {
            L '当前已经是原厂 DLL，无需恢复'
        } else {
            L '没有 .orig.dll 备份，无法恢复原厂 DLL'
            Start-Huawei
            exit 4
        }
        Write-Mode 'native'
        if (-not $Uninstall) { Start-Huawei }
        L ('done mode=native uninstall=' + [bool]$Uninstall)
        exit 0
    } finally { Resume-GuardTasks }
}

# auto 模式：
# - Intel / 高通 / 华为网卡保持原厂 RealtekBTHuawei.dll（Intel 广播由 RealtekWiFi.dll 内存钩子按需兜底）
# - Realtek 网卡/蓝牙（含 8852BE/8852BE-VT/8922AE）启用原生优先代理（mode=auto）：
#   先调用 RealtekBTHuawei.orig.dll，华为 OEM 机型 100% 走原厂；零售瑞昱 SendHciLeSetMultiAdvParam 失败时自动回退 WinRT BLE
# - 非白名单 PCI 无线网卡（如联发科 RZ616/MT792x VEN_14C3）启用 WinRT 通用 BLE 代理（mode=auto -> 非 Realtek 走 WinRT）
$shouldKeepOfficial = (
    ($Mode -eq 'auto' -and -not $needBleProxyInAuto) -or
    ($Mode -in @('compat','lab') -and -not $needBleProxyInAuto -and -not $Force)
)
if ($shouldKeepOfficial) {
    $reason = if ($Mode -eq 'auto') { 'auto(intel/qcom-native)' } else { 'non-Realtek/non-MTK WLAN' }
    L ($reason + ': skip BLE proxy, keep official RealtekBTHuawei.dll')
    $isNonOfficial = ($currentHash -ne '' -and $currentHash -ne $officialBtHash)
    if ($isProxy -or $isOldBleProxy -or $isNonOfficial) {
        if (Test-Path -LiteralPath $orig) {
            Pause-GuardTasks
            try {
                Stop-Huawei
                if (Replace-DllAtomic $orig $dll) {
                    L ('已将代理/非原厂 DLL 恢复为原厂 RealtekBTHuawei.dll: ' + (Get-HashOrEmpty $dll))
                } else {
                    L '恢复原厂失败'
                }
                Start-Huawei
            } finally { Resume-GuardTasks }
        } else {
            L ('检测到非原厂 DLL (' + $currentHash + ') 但没有 .orig 备份，无法恢复')
        }
    }
    Write-Mode 'auto'
    Start-Huawei
    L 'done mode=auto action=native-only'
    exit 0
}

# Realtek(auto 原生优先+失败回退 WinRT) / 非白名单 MTK(auto->WinRT) / compat / lab：安装代理并保留原厂备份
$effectiveMode = $Mode
if (-not (Test-Path -LiteralPath $orig) -and (Test-Path -LiteralPath $dll)) {
    if ($isProxy -or $isOldBleProxy) {
        L '检测到代理 DLL 但没有原厂备份，拒绝继续'
        exit 4
    }
    try {
        Copy-Item -LiteralPath $dll -Destination $orig -Force -ErrorAction Stop
        L ('已备份原厂 DLL -> ' + $orig)
    } catch {
        L ('备份原厂 DLL 失败: ' + $_.Exception.Message)
        exit 4
    }
}
Write-Mode $effectiveMode
if ($isProxy -and (Test-Path -LiteralPath $orig)) {
    L ('当前已是最新 BLE 代理 DLL，刷新配置后重启服务以应用模式: ' + $effectiveMode)
}
Pause-GuardTasks
try {
    Stop-Huawei
    if (-not $isProxy) {
        if (-not (Replace-DllAtomic $proxy $dll)) {
            L '安装代理 DLL 失败'
            Start-Huawei
            exit 3
        }
        L ('已安装代理 DLL -> ' + $dll + ' (effectiveMode=' + $effectiveMode + ')')
    }
    Start-Huawei
    L ('done mode=' + $Mode + ' effective=' + $effectiveMode)
    exit 0
} finally { Resume-GuardTasks }
