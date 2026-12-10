#requires -Version 5.1
# HwMirror / HardwareHal 崩溃修复补丁 v2（3 处 SMBIOS Type 0 字符串防空指针/越界补丁）
# - 基于 14.0.7.310 官方 HardwareHal.dll 精确反汇编与字节指纹校验：
#   Site 1: 0x35B6C  44 38 3B 74 4A -> EB 4D 90 90 90
#   Site 2: 0x35BF5  80 3B 00 74 52 -> EB 55 90 90 90
#   Site 3: 0x35C83  80 3B 00 74 57 -> EB 5A 90 90 90
# - 支持从官方原版（6B2AFCE3...）和旧 1-site 补丁版（C45B85BF...）无缝升级
# - 替换前暂停 HwPcMod-* 守护任务并快速释放锁，力争免重启一次生效；仅仍被占用时才排入一次重启替换
param([switch]$Restore, [switch]$DryRun)
$ErrorActionPreference = 'Continue'
$dll = 'C:\Program Files\Huawei\PCManager\HardwareHal.dll'
$logDir = 'C:\ProgramData\HwPcMod\hwmirror-patch'
$log = Join-Path $logDir 'hardwarehal-patch.log'
$backupDir = Join-Path $logDir 'backup'
$backup = Join-Path $backupDir 'HardwareHal.dll.orig'
$pendingFlag = Join-Path $logDir 'pending-reboot.flag'
$tmp = Join-Path $logDir 'HardwareHal.dll.hwpcmod-new'
$lockFile = 'C:\ProgramData\HwPcMod\installer.lock'

$sites = @(
    @{ Name = 'Site1_BiosVendor';  Offset = 0x35B6C; Old = [byte[]](0x44,0x38,0x3B,0x74,0x4A); New = [byte[]](0xEB,0x4D,0x90,0x90,0x90) },
    @{ Name = 'Site2_BiosVersion'; Offset = 0x35BF5; Old = [byte[]](0x80,0x3B,0x00,0x74,0x52); New = [byte[]](0xEB,0x55,0x90,0x90,0x90) },
    @{ Name = 'Site3_BiosDate';    Offset = 0x35C83; Old = [byte[]](0x80,0x3B,0x00,0x74,0x57); New = [byte[]](0xEB,0x5A,0x90,0x90,0x90) }
)
$expectedOriginal = '6B2AFCE3884B8CED8ACB90F5053FA97F36D3DB6FBE4846919B3A1FDC9D546892'
$expectedLegacyV1 = 'C45B85BF9F2F2485F6A57DAED6DD4D420033EC9D800D655DC553FC0E348F4DAC'
$expectedPatched  = 'B05AB329652E26F1382F72E9BC46F3739B957CE7210F68C2CB1F7E43BFBB3094'

New-Item -ItemType Directory -Force -Path $logDir | Out-Null
New-Item -ItemType Directory -Force -Path $backupDir | Out-Null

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
    if (-not ('HwMoveFileEx' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class HwMoveFileEx {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern bool MoveFileEx(string existingFileName, string newFileName, int flags);
}
'@
    }
}
function Pause-GuardTasks {
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path $lockFile -Parent) | Out-Null
        Set-Content -LiteralPath $lockFile -Value ('hardwarehal:' + (Get-Date).ToString('o')) -Encoding UTF8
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
    try { Remove-Item -LiteralPath $lockFile -Force -ErrorAction SilentlyContinue } catch {}
    foreach ($tn in @('HwPcMod-ReconnectGuard','HwPcMod-SynergyGuard','HwPcMod-RemoteKeepAlive','HwPcMod-BiosGuard')) {
        try {
            $t = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
            if ($t -and $t.State -ne 'Running') { Start-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue }
        } catch {}
    }
}
function Kill-PcManagerProcesses {
    $pcmRoot = 'C:\Program Files\Huawei\PCManager\'
    foreach ($n in @('HwMirror','HwMirrorDragDropWnd','HwExScreen','HwMdcUI','HwMdcCenter','HwMdcCenterHelper','PCManager','PCManagerTray','HiCenter','HwSettings','MBAMessageCenter','MessageCenterUI','MateBookService','PcOptimizationCenter','PCOptimizationCenter','HwShareUI','HwTrayWnd','HwTrayWndHelper','WeLook','WeLookUI','HwSoundUI','HwSoundDsp','MonitorManage','MonitorManageStart','HwPCCoreService','MBAMainService','HiConnectivityService','HwDistributedMainService','RemotePC_Service')) {
        try { Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue } catch {}
    }
    try {
        foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
            $pp = $null
            try { $pp = $p.Path } catch { continue }
            if ($pp -and $pp.StartsWith($pcmRoot, [StringComparison]::OrdinalIgnoreCase)) {
                try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch {}
            }
        }
    } catch {}
}
function Stop-Huawei {
    # 使用 sc.exe 异步发 stop，避免在 RemotePC_Service 等慢停服务上阻塞 20+ 秒导致其他服务被拉起复锁
    $svcs = @('HwDistributedMainService','HiConnectivityService','MBAMainService','HwPCCoreService','HMSCoreService','LCD_Service','RemotePC_Service','WUCS','WUCSProxy')
    foreach ($s in $svcs) {
        try { & sc.exe stop $s 2>&1 | Out-Null } catch {}
    }
    $deadline = (Get-Date).AddSeconds(3)
    while ((Get-Date) -lt $deadline) {
        $alive = @($svcs | ForEach-Object { Get-Service -Name $_ -ErrorAction SilentlyContinue } | Where-Object { $_ -and $_.Status -ne 'Stopped' })
        if ($alive.Count -eq 0) { break }
        Start-Sleep -Milliseconds 250
    }
    Kill-PcManagerProcesses
    Start-Sleep -Milliseconds 500
    Kill-PcManagerProcesses
    Start-Sleep -Milliseconds 300
}
function Start-Huawei {
    foreach ($s in @('HwPCCoreService','MBAMainService','HiConnectivityService','HwDistributedMainService','HMSCoreService')) {
        try { Start-Service -Name $s -ErrorAction SilentlyContinue } catch {}
    }
}
function Test-BytesAt([byte[]]$Buffer, [int]$Offset, [byte[]]$Expected) {
    if ($Buffer.Length -le ($Offset + $Expected.Length)) { return $false }
    for ($i = 0; $i -lt $Expected.Length; $i++) {
        if ($Buffer[$Offset + $i] -ne $Expected[$i]) { return $false }
    }
    return $true
}
function Get-BytesSha256([byte[]]$Buffer) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($Buffer)).Replace('-', '')) }
    finally { $sha.Dispose() }
}
function Build-OriginalBytesFromKnown([byte[]]$CurrentBytes) {
    $copy = [byte[]]::new($CurrentBytes.Length)
    [Array]::Copy($CurrentBytes, $copy, $CurrentBytes.Length)
    foreach ($s in $sites) {
        for ($i = 0; $i -lt $s.Old.Length; $i++) {
            $copy[$s.Offset + $i] = $s.Old[$i]
        }
    }
    if ((Get-BytesSha256 $copy) -ne $expectedOriginal) { return $null }
    return $copy
}
function Get-DllState {
    if (-not (Test-Path -LiteralPath $dll)) {
        if (Test-Path -LiteralPath $backup) { return [pscustomobject]@{ State='MissingWithBackup'; Hash=''; Length=0 } }
        return [pscustomobject]@{ State='MissingNoBackup'; Hash=''; Length=0 }
    }
    try {
        $bytes = [IO.File]::ReadAllBytes($dll)
        $hash = (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash
        if ($bytes.Length -le (0x35C83 + 5)) { return [pscustomobject]@{ State='TooSmall'; Hash=$hash; Length=$bytes.Length } }
        $allNew = $true; $allOld = $true
        foreach ($s in $sites) {
            if (-not (Test-BytesAt $bytes $s.Offset $s.New)) { $allNew = $false }
            if (-not (Test-BytesAt $bytes $s.Offset $s.Old)) { $allOld = $false }
        }
        $state = if ($allNew -and $hash -eq $expectedPatched) { 'Patched' }
                 elseif ($allOld -and $hash -eq $expectedOriginal) { 'Patchable' }
                 elseif ($hash -eq $expectedLegacyV1) { 'LegacyV1Upgradeable' }
                 else { 'UnknownVersion' }
        return [pscustomobject]@{ State=$state; Hash=$hash; Length=$bytes.Length }
    } catch {
        return [pscustomobject]@{ State='ReadError'; Hash=''; Length=0 }
    }
}
function Set-PendingReplace([string]$Src, [string]$Dest) {
    Ensure-MoveFileEx
    return [HwMoveFileEx]::MoveFileEx($Src, $Dest, 0x4 -bor 0x1)
}
function Clean-StaleAsideFiles([string]$Dest) {
    try {
        $dir = Split-Path -Path $Dest -Parent
        $leaf = Split-Path -Path $Dest -Leaf
        foreach ($old in @(Get-ChildItem -LiteralPath $dir -Filter ($leaf + '.hwold-*') -File -ErrorAction SilentlyContinue)) {
            try { Remove-Item -LiteralPath $old.FullName -Force -ErrorAction SilentlyContinue } catch {}
        }
    } catch {}
}
function Try-DirectReplace([string]$Src, [string]$Dest, [string]$ExpectedHash) {
    Ensure-MoveFileEx
    Clean-StaleAsideFiles $Dest
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $stageSameDir = $Dest + '.hwpcmod-stage'
        try {
            if (Test-Path -LiteralPath $stageSameDir) { Remove-Item -LiteralPath $stageSameDir -Force -ErrorAction SilentlyContinue }
            Copy-Item -LiteralPath $Src -Destination $stageSameDir -Force -ErrorAction Stop
            # 1) 优先尝试直接原子覆盖
            $moved = [HwMoveFileEx]::MoveFileEx($stageSameDir, $Dest, 9)
            if (-not $moved) {
                # 2) NTFS 改名让位法（Rename-Aside）：即使目标 DLL 仍被其他进程作为 SEC_IMAGE 映射，
                #    同目录改名依然成功；改名后立刻写入新版 DLL，免重启立即生效，旧副本排入重启自动删除。
                $aside = $Dest + '.hwold-' + (Get-Date -Format 'yyyyMMddHHmmssfff')
                if ((Test-Path -LiteralPath $Dest) -and [HwMoveFileEx]::MoveFileEx($Dest, $aside, 1)) {
                    $placed = [HwMoveFileEx]::MoveFileEx($stageSameDir, $Dest, 9)
                    if (-not $placed) {
                        try {
                            [IO.File]::Copy($stageSameDir, $Dest, $true)
                            Remove-Item -LiteralPath $stageSameDir -Force -ErrorAction SilentlyContinue
                            $placed = $true
                        } catch {
                            # 回滚让位文件，保证目标文件不丢失
                            [void][HwMoveFileEx]::MoveFileEx($aside, $Dest, 1)
                            throw
                        }
                    }
                    # 旧文件尝试立刻删除；若仍被映射则排入下次重启自动删除
                    try {
                        Remove-Item -LiteralPath $aside -Force -ErrorAction Stop
                    } catch {
                        [void][HwMoveFileEx]::MoveFileEx($aside, $null, 4)
                    }
                    L ('rename-aside atomic replace succeeded -> ' + $Dest + ' (old=' + (Split-Path $aside -Leaf) + ')')
                } else {
                    [IO.File]::Copy($stageSameDir, $Dest, $true)
                    Remove-Item -LiteralPath $stageSameDir -Force -ErrorAction SilentlyContinue
                }
            }
            if ((Get-FileHash -LiteralPath $Dest -Algorithm SHA256).Hash -eq $ExpectedHash) {
                return $true
            }
            throw 'post-replace hash mismatch'
        } catch {
            L ('direct replace attempt ' + $attempt + ' failed: ' + $_.Exception.Message)
            Remove-Item -LiteralPath $stageSameDir -Force -ErrorAction SilentlyContinue
            if ($attempt -lt 3) {
                Kill-PcManagerProcesses
                Start-Sleep -Milliseconds 600
            }
        }
    }
    return $false
}

L ('start v2(3-site) Restore=' + [bool]$Restore + ' DryRun=' + [bool]$DryRun + ' admin=' + (Test-Admin))
if (-not (Test-Admin) -and -not $DryRun) {
    L '需要管理员权限'
    exit 5
}

$st = Get-DllState
L ('HardwareHal state=' + $st.State + ' hash=' + $st.Hash + ' length=' + $st.Length)

if ($Restore) {
    if ($st.State -eq 'Patchable' -and $st.Hash -eq $expectedOriginal) {
        Remove-Item -LiteralPath $pendingFlag -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        L 'already original HardwareHal.dll; nothing to restore'
        exit 0
    }
    if (-not (Test-Path -LiteralPath $backup)) {
        if ($st.State -in @('Patched','LegacyV1Upgradeable')) {
            $rebuilt = Build-OriginalBytesFromKnown ([IO.File]::ReadAllBytes($dll))
            if ($null -ne $rebuilt) {
                [IO.File]::WriteAllBytes($backup, $rebuilt)
                L ('reconstructed verified original backup=' + $backup)
            }
        }
    }
    if (-not (Test-Path -LiteralPath $backup)) { L 'restore backup missing'; exit 3 }
    Pause-GuardTasks
    try {
        Stop-Huawei
        if (Try-DirectReplace $backup $dll $expectedOriginal) {
            Remove-Item -LiteralPath $pendingFlag -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            L 'restored HardwareHal.dll'
            Start-Huawei
            exit 0
        } else {
            L 'direct restore failed; original file left unchanged; reboot and retry restore'
            Start-Huawei
            exit 4
        }
    } finally { Resume-GuardTasks }
}

if ($DryRun) {
    switch ($st.State) {
        'Patchable' { L '[DryRun] 可以打 3 处 SMBIOS 补丁'; exit 0 }
        'LegacyV1Upgradeable' { L '[DryRun] 检测到旧版 1 处补丁，可升级为 3 处 SMBIOS 完整补丁'; exit 0 }
        'Patched' { L '[DryRun] 已经打好 3 处 SMBIOS 完整补丁'; exit 0 }
        'MissingWithBackup' { L '[DryRun] DLL 缺失，但备份存在，可先还原'; exit 0 }
        default { L '[DryRun] 不在已知补丁范围'; exit 7 }
    }
}

# 上次重启替换还没确认时，如果当前仍是未打补丁版本，继续尝试免重启直接替换
if (Test-Path -LiteralPath $pendingFlag) {
    if ($st.State -eq 'Patched') {
        Remove-Item -LiteralPath $pendingFlag -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        L 'pending flag cleared after confirmed 3-site patched'
        exit 0
    }
    Remove-Item -LiteralPath $pendingFlag -Force -ErrorAction SilentlyContinue
    L 'clearing previous pending flag to retry direct 3-site patch'
}

if ($st.State -eq 'MissingWithBackup') {
    L 'HardwareHal.dll missing; restoring from backup'
    Pause-GuardTasks
    try {
        Stop-Huawei
        if (Try-DirectReplace $backup $dll $expectedOriginal) {
            L 'restored missing HardwareHal.dll'
            Start-Huawei
            exit 0
        }
        Start-Huawei
        exit 4
    } finally { Resume-GuardTasks }
}
if ($st.State -eq 'MissingNoBackup') { L 'HardwareHal.dll missing and no backup; reinstall/repair PCManager'; exit 2 }
if ($st.State -eq 'Patched') { L 'already patched (3-site)'; exit 0 }
if ($st.State -notin @('Patchable','LegacyV1Upgradeable')) { L 'current HardwareHal is not patchable; no change'; exit 7 }

if (-not (Test-Path -LiteralPath $backup)) {
    if ($st.State -eq 'Patchable') {
        Copy-Item -LiteralPath $dll -Destination $backup -Force
        L ('backup=' + $backup)
    } else {
        $rebuilt = Build-OriginalBytesFromKnown ([IO.File]::ReadAllBytes($dll))
        if ($null -eq $rebuilt) {
            L 'ERROR: cannot reconstruct original HardwareHal.dll from LegacyV1; abort'
            exit 8
        }
        [IO.File]::WriteAllBytes($backup, $rebuilt)
        L ('reconstructed original backup from LegacyV1=' + $backup)
    }
} else {
    L ('backup exists=' + $backup)
}
if ((Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash -ne $expectedOriginal) {
    L 'WARN: existing backup hash differs from expected original; abort'
    exit 8
}

Pause-GuardTasks
try {
    Stop-Huawei
    $bytes = [IO.File]::ReadAllBytes($backup)
    foreach ($s in $sites) {
        if (-not (Test-BytesAt $bytes $s.Offset $s.Old)) {
            throw ('Unexpected original bytes at ' + $s.Name)
        }
        for ($i = 0; $i -lt $s.New.Length; $i++) {
            $bytes[$s.Offset + $i] = $s.New[$i]
        }
    }
    $outHash = Get-BytesSha256 $bytes
    if ($outHash -ne $expectedPatched) {
        throw ('Unexpected patched hash: ' + $outHash)
    }
    [IO.File]::WriteAllBytes($tmp, $bytes)
    L ('patched 3-site temp=' + $tmp + ' sha256=' + $outHash)
    if (Try-DirectReplace $tmp $dll $expectedPatched) {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $pendingFlag -Force -ErrorAction SilentlyContinue
        L ('PATCHED_OK (3-site immediate): ' + (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash)
        Start-Huawei
        exit 0
    }
    $ok = Set-PendingReplace $tmp $dll
    L ('pending replace temp->dll=' + $ok + '; original file remains intact')
    if (-not $ok) {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        Start-Huawei
        exit 4
    }
    Set-Content -LiteralPath $pendingFlag -Value ('scheduled-v2-3site ' + (Get-Date).ToString('o') + ' temp=' + $tmp) -Encoding UTF8
    L 'PENDING_REBOOT：已排入一次重启替换；请重启后再检查。失败时原 DLL 仍保留。'
    Start-Huawei
    exit 0
} catch {
    L ('patch failed: ' + $_.Exception.Message)
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    Start-Huawei
    exit 4
} finally {
    Resume-GuardTasks
}
