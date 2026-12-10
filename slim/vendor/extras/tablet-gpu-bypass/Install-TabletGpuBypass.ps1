#requires -Version 5.1
<#
.SYNOPSIS
    HwPcMod 平板协同 NVIDIA 独显检查内存绕过安装/卸载脚本。
.DESCRIPTION
    通过部署轻量级的 C:\Program Files\Huawei\PCManager\wtsapi32.dll 代理，在 PCManager.exe /
    HwMdcCenter.exe / HwExScreen.exe 进程内动态加载 MultiMediaCodec.dll 时，仅在内存中把
    ConditionCheck::IsUsingDisCreteCard() 返回值置为 false，磁盘上的 MultiMediaCodec.dll
    保持 100% 华为官方原版与有效数字签名（确保手机多屏协同 SynergyService!VerifyMirrorPEFiles
    校验 100% 通过，彻底消除 code=-903 协同超时）。

    同时自动修复旧版 r4 曾修改过的磁盘 MultiMediaCodec.dll（无论是从备份恢复，还是精确还原
    0x5b40 处 3 字节并核验官方 SHA-256 与 Authenticode 签名）。
#>
[CmdletBinding()]
param(
    [ValidateSet('Install','Restore')][string]$Mode = 'Install',
    [switch]$NoPause
)
$ErrorActionPreference = 'Continue'
$PcDir = 'C:\Program Files\Huawei\PCManager'
$CodecTarget = Join-Path $PcDir 'MultiMediaCodec.dll'
$WtsTarget = Join-Path $PcDir 'wtsapi32.dll'
$WtsSource = Join-Path $PSScriptRoot 'wtsapi32.dll'
$Root = 'C:\ProgramData\HwPcMod\tablet-gpu'
$BackupDir = Join-Path $Root 'backup'
$CodecBackup = Join-Path $BackupDir 'MultiMediaCodec.dll.orig'
$Log = Join-Path $Root 'gpu-bypass.log'
$State = Join-Path $Root 'installed.json'
$LockFile = 'C:\ProgramData\HwPcMod\installer.lock'
$OrigCodecHash = 'BCDC76CF0C26B5900EEDF91B53EF819CEA91E99FD8F84E88DBBC751A3887F04F'
$LegacyPatchedCodecHash = '312E8B0A969981D4E533FCBCEC8D63338EEA4FC3BB7A20148E84750D96AC3A36'
$ExpectedWtsHash = '5F53E01B7213BC14FA82B51D0FC2AD41D279F3A23E2647C48F3B30A36815514E'
New-Item -ItemType Directory -Force -Path $Root | Out-Null
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null

function Log([string]$m) {
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m
    try { Add-Content -LiteralPath $Log -Value $line -Encoding UTF8 } catch {}
    Write-Host $line
}
function Test-Admin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}
function Get-Hash([string]$p) {
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return '' }
    return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
}
function Stop-Huawei {
    foreach ($s in @('HwDistributedMainService','HiConnectivityService','MBAMainService','HwPCCoreService','HMSCoreService')) {
        try { & sc.exe stop $s 2>&1 | Out-Null } catch {}
    }
    Start-Sleep -Seconds 1
    foreach ($n in @('HwDistributedMainService','HiConnectivityService','MBAMainService','HwPCCoreService','PCManager','PCManagerTray','HwMdcUI','HwMdcCenter','HwMdcCenterHelper','HwExScreen','HwMirror','HwMirrorDragDropWnd','HwshareUI','PcOptimizationCenter','PCOptimizationCenter','MessageCenterUI','HwSettings','HiCenter','MateBookService')) {
        try { Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue } catch {}
    }
    Start-Sleep -Seconds 1
}
function Start-Huawei {
    foreach ($s in @('HwPCCoreService','MBAMainService','HiConnectivityService','HwDistributedMainService','HMSCoreService')) {
        try { Start-Service -Name $s -ErrorAction SilentlyContinue } catch {}
    }
    # 仅在独立运行（非主安装器 -NoPause 调用）时补拉起控制中心托盘，主安装器会通过 ExecAsOriginalUser 在原用户会话拉起
    if (-not $NoPause) {
        Start-Sleep -Seconds 2
        $mdcExe = Join-Path $PcDir 'HwMdcCenter.exe'
        if ((Test-Path -LiteralPath $mdcExe -PathType Leaf) -and -not (Get-Process -Name 'HwMdcCenter' -ErrorAction SilentlyContinue)) {
            try { Start-Process -FilePath $mdcExe -WorkingDirectory $PcDir -ErrorAction SilentlyContinue | Out-Null } catch {}
        }
    }
}
function Test-AdminOrExit {
    if (Test-Admin) { return $true }
    Log '需要管理员权限，正在请求提升。'
    if ($NoPause) { exit 5 }
    $arg = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -Mode ' + $Mode
    try { Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $arg | Out-Null } catch { Log ('提升失败: ' + $_.Exception.Message); Read-Host '按回车退出' }
    exit 0
}
function Pause-GuardTasks {
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path $LockFile -Parent) | Out-Null
        Set-Content -LiteralPath $LockFile -Value ('tablet-gpu:' + (Get-Date).ToString('o')) -Encoding UTF8
    } catch {}
    foreach ($tn in @('HwPcMod-ReconnectGuard','HwPcMod-SynergyGuard','HwPcMod-RemoteKeepAlive','HwPcMod-BiosGuard')) {
        try {
            $t = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
            if ($t -and $t.State -eq 'Running') { Stop-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue }
        } catch {}
    }
    try {
        foreach ($pr in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match 'Reconnect-Guard\.ps1|RemoteKeepAlive|BiosGuard' })) {
            try { Stop-Process -Id $pr.ProcessId -Force -ErrorAction SilentlyContinue } catch {}
        }
    } catch {}
}
function Resume-GuardTasks {
    try { Remove-Item -LiteralPath $LockFile -Force -ErrorAction SilentlyContinue } catch {}
    foreach ($tn in @('HwPcMod-ReconnectGuard','HwPcMod-SynergyGuard','HwPcMod-RemoteKeepAlive','HwPcMod-BiosGuard')) {
        try {
            $t = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
            if ($t -and $t.State -ne 'Running') { Start-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue }
        } catch {}
    }
}
function Ensure-MoveFileEx {
    $sig = @'
using System;
using System.Runtime.InteropServices;
public static class HwGpuMoveFileEx {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern bool MoveFileEx(string existingFileName, string newFileName, int flags);
}
'@
    if (-not ('HwGpuMoveFileEx' -as [type])) { Add-Type -TypeDefinition $sig }
}
function Replace-FileAtomic([string]$src, [string]$dst, [string]$expectedHash, [string]$label) {
    Ensure-MoveFileEx
    $leaf = Split-Path $dst -Leaf
    try {
        foreach ($old in @(Get-ChildItem -LiteralPath $PcDir -Filter ($leaf + '.hwold-*') -File -ErrorAction SilentlyContinue)) {
            try { Remove-Item -LiteralPath $old.FullName -Force -ErrorAction SilentlyContinue } catch {}
        }
    } catch {}
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $stage = $dst + '.hwpcmod-stage'
        try {
            if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Force -ErrorAction SilentlyContinue }
            Copy-Item -LiteralPath $src -Destination $stage -Force -ErrorAction Stop
            $moved = [HwGpuMoveFileEx]::MoveFileEx($stage, $dst, 9)
            if (-not $moved) {
                $aside = $dst + '.hwold-' + (Get-Date -Format 'yyyyMMddHHmmssfff')
                if ((Test-Path -LiteralPath $dst) -and [HwGpuMoveFileEx]::MoveFileEx($dst, $aside, 1)) {
                    $placed = [HwGpuMoveFileEx]::MoveFileEx($stage, $dst, 9)
                    if (-not $placed) {
                        try {
                            [IO.File]::Copy($stage, $dst, $true)
                            Remove-Item -LiteralPath $stage -Force -ErrorAction SilentlyContinue
                        } catch {
                            [void][HwGpuMoveFileEx]::MoveFileEx($aside, $dst, 1)
                            throw
                        }
                    }
                    try { Remove-Item -LiteralPath $aside -Force -ErrorAction Stop } catch { [void][HwGpuMoveFileEx]::MoveFileEx($aside, $null, 4) }
                    Log ($label + ' 改名让位原子替换成功 (old=' + (Split-Path $aside -Leaf) + ')')
                } else {
                    [IO.File]::Copy($stage, $dst, $true)
                    Remove-Item -LiteralPath $stage -Force -ErrorAction SilentlyContinue
                }
            }
            if ((Get-Hash $dst) -ne $expectedHash) { throw 'post-replace hash mismatch' }
            Log ($label + ' 替换成功 -> ' + $dst)
            return 0
        } catch {
            Log ($label + ' 替换尝试 ' + $attempt + ' 失败: ' + $_.Exception.Message)
            Remove-Item -LiteralPath $stage -Force -ErrorAction SilentlyContinue
            if ($attempt -lt 3) { Stop-Huawei; Start-Sleep -Milliseconds 500 }
        }
    }
    $pending = Join-Path $Root ($leaf + '.' + $label + '.new')
    Copy-Item -LiteralPath $src -Destination $pending -Force -ErrorAction SilentlyContinue
    if ([HwGpuMoveFileEx]::MoveFileEx($pending, $dst, 5)) {
        Log ($label + ' 已排入重启替换 -> ' + $dst)
        return 26
    }
    Log ($label + ' 替换失败且重启排入失败')
    return 4
}
function Remove-FileAtomic([string]$dst, [string]$label) {
    Ensure-MoveFileEx
    if (-not (Test-Path -LiteralPath $dst -PathType Leaf)) { return 0 }
    try {
        Remove-Item -LiteralPath $dst -Force -ErrorAction Stop
        Log ($label + ' 已直接移除 -> ' + $dst)
        return 0
    } catch {
        $aside = $dst + '.hwold-' + (Get-Date -Format 'yyyyMMddHHmmssfff')
        if ([HwGpuMoveFileEx]::MoveFileEx($dst, $aside, 1)) {
            try { Remove-Item -LiteralPath $aside -Force -ErrorAction Stop } catch { [void][HwGpuMoveFileEx]::MoveFileEx($aside, $null, 4) }
            Log ($label + ' 改名让位移除成功 (old=' + (Split-Path $aside -Leaf) + ')')
            return 0
        }
        if ([HwGpuMoveFileEx]::MoveFileEx($dst, $null, 4)) {
            Log ($label + ' 已排入重启删除 -> ' + $dst)
            return 26
        }
        Log ($label + ' 移除失败: ' + $_.Exception.Message)
        return 4
    }
}
function Heal-LegacyMultiMediaCodec {
    $cur = Get-Hash $CodecTarget
    if ($cur -eq $OrigCodecHash) {
        Log 'MultiMediaCodec.dll 已是官方签名原版，无需修复。'
        return 0
    }
    if ($cur -ne $LegacyPatchedCodecHash) {
        Log ('MultiMediaCodec.dll 哈希=' + $cur + '（非旧版 r4 磁盘补丁，保持原样）')
        return 0
    }
    Log '检测到旧版 r4 磁盘补丁 MultiMediaCodec.dll (312E8B0A...)，正在自动还原为官方签名原版以修复手机协同 -903...'
    $restoreSrc = ''
    $tmpHeal = Join-Path $Root 'MultiMediaCodec.dll.healed'
    if ((Test-Path -LiteralPath $CodecBackup) -and ((Get-Hash $CodecBackup) -eq $OrigCodecHash)) {
        $restoreSrc = $CodecBackup
        Log ('使用原版备份恢复: ' + $CodecBackup)
    } else {
        # 精确还原 0x5b40 处 3 字节 (32 C0 C3 -> 48 8B C4) 并校验官方 SHA-256
        try {
            $bytes = [IO.File]::ReadAllBytes($CodecTarget)
            if ($bytes.Length -eq 420288 -and $bytes[0x5b40] -eq 0x32 -and $bytes[0x5b41] -eq 0xC0 -and $bytes[0x5b42] -eq 0xC3) {
                $bytes[0x5b40] = 0x48
                $bytes[0x5b41] = 0x8B
                $bytes[0x5b42] = 0xC4
                [IO.File]::WriteAllBytes($tmpHeal, $bytes)
                if ((Get-Hash $tmpHeal) -eq $OrigCodecHash) {
                    $restoreSrc = $tmpHeal
                    Log '已通过精确字节还原重建官方签名原版 MultiMediaCodec.dll'
                }
            }
        } catch {
            Log ('字节重建官方 MultiMediaCodec.dll 失败: ' + $_.Exception.Message)
        }
    }
    if (-not $restoreSrc) {
        Log '警告: 无法定位或重建官方 MultiMediaCodec.dll，请核查备份目录。'
        return 3
    }
    $rc = Replace-FileAtomic $restoreSrc $CodecTarget $OrigCodecHash 'heal-codec'
    if (Test-Path -LiteralPath $tmpHeal) { Remove-Item -LiteralPath $tmpHeal -Force -ErrorAction SilentlyContinue }
    if ($rc -eq 0) {
        $sig = try { (Get-AuthenticodeSignature -LiteralPath $CodecTarget).Status } catch { 'Unknown' }
        Log ('MultiMediaCodec.dll 已恢复官方原版，Authenticode=' + $sig)
    }
    return $rc
}

function Cleanup-LegacyStarRiver {
    foreach ($pname in @('HwStarRiverWorker', 'HwShareX', 'hdc')) {
        try { Get-Process -Name $pname -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue } catch {}
    }
    foreach ($rule in @('HwPcMod-HwShareX-UDP5684', 'HwPcMod-HwShareX-TCP5684', 'HwPcMod-StarRiver-TCP5684', 'HwPcMod-StarRiver-UDP5684', 'HwPcMod-StarRiver-Worker')) {
        try {
            if (Get-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue) {
                Remove-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue
            }
        } catch {}
    }
    $srDir = 'C:\ProgramData\HwPcMod\starriver'
    if (Test-Path -LiteralPath $srDir) {
        try { Remove-Item -LiteralPath $srDir -Recurse -Force -ErrorAction SilentlyContinue } catch {}
        Log '已清理旧版星河互联后台残留 (C:\ProgramData\HwPcMod\starriver)，恢复 100% 原生华为分享。'
    }
    $legacyCfg = 'C:\ProgramData\HwPcMod\share-mode.cfg'
    if (Test-Path -LiteralPath $legacyCfg) {
        try { Remove-Item -LiteralPath $legacyCfg -Force -ErrorAction SilentlyContinue } catch {}
    }
}

function Ensure-HybridGpuExScreenPreference([switch]$Remove) {
    $exScreenExe = Join-Path $PcDir 'HwExScreen.exe'
    $regPaths = @()
    try {
        $exp = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($exp) {
            $sidRes = Invoke-CimMethod -InputObject $exp -MethodName GetOwnerSid -ErrorAction SilentlyContinue
            if ($sidRes -and $sidRes.Sid -match '^S-1-5-21-') {
                $regPaths += ("Registry::HKEY_USERS\" + $sidRes.Sid + "\Software\Microsoft\DirectX\UserGpuPreferences")
            }
        }
    } catch {}
    $regPaths += 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
    $regPaths = @($regPaths | Select-Object -Unique)

    if ($Remove) {
        foreach ($rp in $regPaths) {
            try {
                if (Test-Path -LiteralPath $rp) {
                    Remove-ItemProperty -LiteralPath $rp -Name $exScreenExe -ErrorAction SilentlyContinue
                }
            } catch {}
        }
        return
    }
    try {
        $gpus = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'OK' -and $_.Name })
        $hasNv = @($gpus | Where-Object { $_.Name -match '(?i)NVIDIA' }).Count -gt 0
        $hasIgpu = @($gpus | Where-Object { $_.Name -match '(?i)Intel.*(Graphics|Iris|Arc|UHD|HD)|AMD Radeon\(TM\) Graphics|AMD Radeon Graphics' }).Count -gt 0
        if ($hasNv -and $hasIgpu) {
            foreach ($rp in $regPaths) {
                try {
                    if (-not (Test-Path -LiteralPath $rp)) { New-Item -Path $rp -Force | Out-Null }
                    Set-ItemProperty -LiteralPath $rp -Name $exScreenExe -Value 'GpuPreference=1;' -Type String -ErrorAction Stop
                    Log ('检测到双显卡笔记本（核显 + NVIDIA 独显），已为 HwExScreen.exe 设置节能核显优先（GpuPreference=1），避免 RTX 独显 MFT 编码 0xC00D6D76 平板黑屏 -> ' + $rp)
                } catch {
                    Log ('设置 HwExScreen.exe 核显优先失败 (' + $rp + '): ' + $_.Exception.Message)
                }
            }
        } else {
            Log ('显卡配置非 NVIDIA+核显双卡，无需设置 HwExScreen.exe GpuPreference (nv=' + $hasNv + ', igpu=' + $hasIgpu + ')')
        }
    } catch {
        Log ('检查双显卡配置异常: ' + $_.Exception.Message)
    }
}

function Install-Bypass {
    if (-not (Test-Path -LiteralPath $PcDir)) { Log ('PCManager 目录不存在: ' + $PcDir); return 2 }
    if (-not (Test-Path -LiteralPath $WtsSource)) { Log ('代理 DLL 缺失: ' + $WtsSource); return 8 }
    $srcHash = Get-Hash $WtsSource
    if ($srcHash -ne $ExpectedWtsHash) {
        Log ('wtsapi32.dll 代理哈希不匹配: actual=' + $srcHash + ' expected=' + $ExpectedWtsHash)
        return 8
    }

    Cleanup-LegacyStarRiver
    Ensure-HybridGpuExScreenPreference

    $needHeal = ((Get-Hash $CodecTarget) -eq $LegacyPatchedCodecHash)
    $needWts = ((Get-Hash $WtsTarget) -ne $ExpectedWtsHash)
    if (-not $needHeal -and -not $needWts) {
        Remove-Item -LiteralPath (Join-Path $Root 'disabled.flag') -Force -ErrorAction SilentlyContinue
        Log 'MultiMediaCodec.dll 已是官方签名原版且内存绕过代理 wtsapi32.dll 已就绪，无需重复安装。'
        return 0
    }

    Pause-GuardTasks
    try {
        Stop-Huawei
        $rcHeal = Heal-LegacyMultiMediaCodec
        $rcWts = 0
        if ($needWts) {
            $rcWts = Replace-FileAtomic $WtsSource $WtsTarget $ExpectedWtsHash 'wts-inmem-bypass'
        }
        Remove-Item -LiteralPath (Join-Path $Root 'disabled.flag') -Force -ErrorAction SilentlyContinue
        Stop-Huawei
        Start-Huawei
        if ($rcHeal -eq 0 -and $rcWts -eq 0) {
            $obj = [ordered]@{
                installed           = $true
                mode                = 'in-memory-wtsapi32'
                wtsProxyHash        = $ExpectedWtsHash
                multiMediaCodecHash = (Get-Hash $CodecTarget)
                at                  = (Get-Date -Format 'o')
            }
            $obj | ConvertTo-Json | Set-Content -LiteralPath $State -Encoding UTF8
            Log '平板独显内存绕过安装完成：MultiMediaCodec.dll 保持官方签名，手机与平板协同均不受签名校验影响。'
            return 0
        }
        if ($rcHeal -eq 26 -or $rcWts -eq 26) { return 26 }
        return $(if ($rcWts -ne 0) { $rcWts } else { $rcHeal })
    } finally {
        Resume-GuardTasks
    }
}

function Restore-Bypass {
    if (-not (Test-Path -LiteralPath $PcDir)) {
        Remove-Item -LiteralPath $State -Force -ErrorAction SilentlyContinue
        Log 'PCManager 目录不存在，已清理状态。'
        return 0
    }
    Pause-GuardTasks
    try {
        Stop-Huawei
        $rcHeal = Heal-LegacyMultiMediaCodec
        $rcRm = Remove-FileAtomic $WtsTarget 'remove-wts-bypass'
        Ensure-HybridGpuExScreenPreference -Remove
        Remove-Item -LiteralPath $State -Force -ErrorAction SilentlyContinue
        Start-Huawei
        if ($rcHeal -eq 0 -and $rcRm -eq 0) {
            Log '已移除平板独显内存绕过代理并确保 MultiMediaCodec.dll 为官方原版。'
            return 0
        }
        if ($rcHeal -eq 26 -or $rcRm -eq 26) { return 26 }
        return $(if ($rcRm -ne 0) { $rcRm } else { $rcHeal })
    } finally {
        Resume-GuardTasks
    }
}

Log ('===== start mode=' + $Mode + ' admin=' + (Test-Admin) + ' =====')
[void](Test-AdminOrExit)
Log ('PCManager=' + (Get-Hash (Join-Path $PcDir 'PCManager.exe')))
Log ('codec=' + (Get-Hash $CodecTarget) + ' wts=' + (Get-Hash $WtsTarget) + ' source=' + (Get-Hash $WtsSource))
if ($Mode -eq 'Install') { $rc = Install-Bypass } else { $rc = Restore-Bypass }
Log ('result=' + $rc)
if (-not $NoPause) { Read-Host '按回车关闭' }
exit 0
