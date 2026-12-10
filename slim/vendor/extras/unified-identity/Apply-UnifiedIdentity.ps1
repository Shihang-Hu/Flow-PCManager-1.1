#requires -Version 5.1
<#
.SYNOPSIS
    HwPcMod Unified Per-Machine Identity (Apply / Restore / DryRun)
.DESCRIPTION
    Fixes BOTH root identity issues without modifying any official signed Huawei binary:
      1. Eliminates dual-SN split-brain inside identity-v3 (SMBIOS Type 1/3 JGHPM23515001668
         vs SMBIOS Type 2 / Registry / NFC QR 5EKPM18320000397).
      2. Replaces globally-colliding hardcoded SNs and SMBIOS Type 1 UUID with ONE
         deterministic, persistent, per-machine Huawei VGHH-XX 16-char SN + UUID derived from
         this PC's MachineGuid.
    Uses MoveFileEx atomic rename-aside and try/finally service recovery.
#>
[CmdletBinding()]
param(
    [ValidateSet('Apply','Restore','DryRun')][string]$Mode = 'Apply',
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [string]$NfcScript = '',
    [switch]$NoPause,
    [switch]$NoLaunchUI
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Numerics

$PcDir     = $PcManagerDir
$Root      = 'C:\ProgramData\HwPcMod\identity-v3'
$BackupDir = Join-Path $Root 'backup-orig'
$StateFile = Join-Path $Root 'machine-identity.json'
$LogFile   = Join-Path $Root 'unified-identity.log'
$NfcIni    = Join-Path $env:LOCALAPPDATA 'HwPcMod\nfcqr.ini'

if (-not $NfcScript -or -not (Test-Path -LiteralPath $NfcScript)) {
    foreach ($cand in @(
        'C:\ProgramData\HwPcMod\installer-v3\mods\nfcqr\update-nfc-qr.ps1',
        'C:\Program Files\HwPcMod Full 2.0\Maintenance\Beta6Sync\nfcqr\update-nfc-qr.ps1',
        (Join-Path (Split-Path $PSScriptRoot -Parent) 'nfcqr\update-nfc-qr.ps1')
    )) {
        if (Test-Path -LiteralPath $cand -PathType Leaf) { $NfcScript = $cand; break }
    }
}

$Targets = @(
    @{ Path = (Join-Path $PcDir 'version.dll');                           Key = 'version.dll' },
    @{ Path = (Join-Path $PcDir 'HwPcModHook.dll');                       Key = 'HwPcModHook.dll' },
    @{ Path = (Join-Path $PcDir 'components\PCOptimization\version.dll'); Key = 'PCOptimization_version.dll' }
)

$LegacySysSn   = 'JGHPM23515001668'
$LegacyBbSn    = '5EKPM18320000397'
$LegacyUuidHex = '3D4C58DB59BCB8418D1601FBAB786090'

New-Item -ItemType Directory -Force -Path $Root | Out-Null
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null

function Write-Log([string]$msg) {
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $msg
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch {}
    Write-Host $line
}

function Test-Admin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Get-Sha256File([string]$p) {
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return '' }
    return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
}

function Get-Sha256Ascii([string]$s) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $h = $sha.ComputeHash([Text.Encoding]::ASCII.GetBytes($s))
        return (($h | ForEach-Object { $_.ToString('X2') }) -join '')
    } finally { $sha.Dispose() }
}

function Hex-ToBytes([string]$hex) {
    $out = New-Object byte[] ($hex.Length / 2)
    for ($i = 0; $i -lt $out.Length; $i++) {
        $out[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16)
    }
    return $out
}

function Test-UnsignedPe([byte[]]$buf) {
    if ($buf.Length -lt 0x200) { return $false }
    if ($buf[0] -ne 0x4D -or $buf[1] -ne 0x5A) { return $false }
    $pe = [BitConverter]::ToInt32($buf, 0x3C)
    if ($pe -le 0 -or ($pe + 0xA8) -gt $buf.Length) { return $false }
    $magic = [BitConverter]::ToUInt16($buf, $pe + 24)
    if ($magic -ne 0x020B) { return $false }
    $secRva  = [BitConverter]::ToUInt32($buf, $pe + 24 + 144)
    $secSize = [BitConverter]::ToUInt32($buf, $pe + 24 + 148)
    return ($secRva -eq 0 -and $secSize -eq 0)
}

function Get-OrCreateMachineIdentity {
    if (Test-Path -LiteralPath $StateFile) {
        try {
            $cur = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($cur.sn -and ($cur.sn -match '^[A-Z0-9]{16}$') -and
                $cur.sn -ne $LegacySysSn -and $cur.sn -ne $LegacyBbSn -and
                $cur.uuidHex -and ($cur.uuidHex -match '^[0-9A-F]{32}$') -and
                $cur.uuidHex -ne $LegacyUuidHex) {
                return @{ sn = [string]$cur.sn; uuidHex = [string]$cur.uuidHex; udid = (Get-Sha256Ascii ([string]$cur.sn)) }
            }
        } catch {}
    }

    $guid = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Cryptography' -Name 'MachineGuid').MachineGuid
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hSn = $sha.ComputeHash([Text.Encoding]::ASCII.GetBytes('HwPcMod-UnifiedSN-v1|' + $guid))
        $hexSn = (($hSn | ForEach-Object { $_.ToString('x2') }) -join '')
        $big = [Numerics.BigInteger]::Parse('0' + $hexSn, [Globalization.NumberStyles]::HexNumber)
        $digits7 = ($big % 10000000).ToString().PadLeft(7, '0')
        $sn = 'JGHPM2351' + $digits7

        $hUuid = $sha.ComputeHash([Text.Encoding]::ASCII.GetBytes('HwPcMod-UnifiedUUID-v1|' + $guid))
        $ub = New-Object byte[] 16
        [Array]::Copy($hUuid, 0, $ub, 0, 16)
        $ub[6] = ($ub[6] -band 0x0F) -bor 0x40
        $ub[8] = ($ub[8] -band 0x3F) -bor 0x80
        $uuidHex = (($ub | ForEach-Object { $_.ToString('X2') }) -join '')
    } finally { $sha.Dispose() }

    return @{ sn = $sn; uuidHex = $uuidHex; udid = (Get-Sha256Ascii $sn) }
}

function Find-AllBytes([byte[]]$buf, [byte[]]$pat) {
    $res = New-Object System.Collections.Generic.List[int]
    $max = $buf.Length - $pat.Length
    for ($i = 0; $i -le $max; $i++) {
        if ($buf[$i] -ne $pat[0]) { continue }
        $ok = $true
        for ($j = 1; $j -lt $pat.Length; $j++) {
            if ($buf[$i + $j] -ne $pat[$j]) { $ok = $false; break }
        }
        if ($ok) { $res.Add($i) }
    }
    return $res
}

function Replace-BytesAll([byte[]]$buf, [byte[]]$oldBytes, [byte[]]$newBytes) {
    if ($oldBytes.Length -ne $newBytes.Length) { throw 'Replacement byte length mismatch' }
    $hits = Find-AllBytes $buf $oldBytes
    foreach ($pos in $hits) {
        [Array]::Copy($newBytes, 0, $buf, $pos, $newBytes.Length)
    }
    return $hits.Count
}

function Ensure-MoveFileEx {
    if (-not ('HwIdMoveFileEx' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class HwIdMoveFileEx {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern bool MoveFileEx(string existingFileName, string newFileName, int flags);
}
'@
    }
}

function Replace-FileAtomic([string]$srcFile, [string]$dstFile, [string]$expectedHash, [string]$label) {
    Ensure-MoveFileEx
    $dstDir = Split-Path $dstFile -Parent
    $leaf   = Split-Path $dstFile -Leaf
    try {
        foreach ($old in @(Get-ChildItem -LiteralPath $dstDir -Filter ($leaf + '.hwold-*') -File -ErrorAction SilentlyContinue)) {
            try { Remove-Item -LiteralPath $old.FullName -Force -ErrorAction SilentlyContinue } catch {}
        }
    } catch {}

    $stage = $dstFile + '.hwpcmod-stage'
    try {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Force -ErrorAction SilentlyContinue }
        Copy-Item -LiteralPath $srcFile -Destination $stage -Force
        $moved = [HwIdMoveFileEx]::MoveFileEx($stage, $dstFile, 9)
        if (-not $moved) {
            $aside = $dstFile + '.hwold-' + (Get-Date -Format 'yyyyMMddHHmmssfff')
            if ((Test-Path -LiteralPath $dstFile) -and [HwIdMoveFileEx]::MoveFileEx($dstFile, $aside, 1)) {
                $placed = [HwIdMoveFileEx]::MoveFileEx($stage, $dstFile, 9)
                if (-not $placed) {
                    [void][HwIdMoveFileEx]::MoveFileEx($aside, $dstFile, 1)
                    throw ('MoveFileEx stage->dst failed for ' + $dstFile)
                }
                try { Remove-Item -LiteralPath $aside -Force -ErrorAction Stop } catch {
                    [void][HwIdMoveFileEx]::MoveFileEx($aside, $null, 4)
                }
                Write-Log ($label + ' atomic rename-aside succeeded -> ' + $dstFile)
            } else {
                throw ('MoveFileEx rename-aside failed for ' + $dstFile)
            }
        } else {
            Write-Log ($label + ' direct atomic replace succeeded -> ' + $dstFile)
        }
        if ((Get-Sha256File $dstFile) -ne $expectedHash) {
            throw ('Post-replace hash mismatch for ' + $dstFile)
        }
    } finally {
        if (Test-Path -LiteralPath $stage) {
            Remove-Item -LiteralPath $stage -Force -ErrorAction SilentlyContinue
        }
    }
}

$LockFile = 'C:\ProgramData\HwPcMod\installer.lock'
function Pause-GuardTasks {
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path $LockFile -Parent) | Out-Null
        Set-Content -LiteralPath $LockFile -Value ('unified-identity:' + (Get-Date).ToString('o')) -Encoding UTF8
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

function Stop-HuaweiAll {
    foreach ($s in @('HwDistributedMainService','HiConnectivityService','MBAMainService','HwPCCoreService','HMSCoreService')) {
        try { & sc.exe stop $s 2>&1 | Out-Null } catch {}
    }
    $deadline = (Get-Date).AddSeconds(4)
    while ((Get-Date) -lt $deadline) {
        $alive = @('HwDistributedMainService','HiConnectivityService','MBAMainService','HwPCCoreService' |
            ForEach-Object { Get-Service -Name $_ -ErrorAction SilentlyContinue } |
            Where-Object { $_ -and $_.Status -ne 'Stopped' })
        if ($alive.Count -eq 0) { break }
        Start-Sleep -Milliseconds 300
    }
    foreach ($n in @('HwDistributedMainService','HiConnectivityService','MBAMainService','HwPCCoreService','PCManager','PCManagerTray','HwMdcUI','HwMdcCenter','HwMdcCenterHelper','HwExScreen','HwMirror','HwMirrorDragDropWnd','HwshareUI','PcOptimizationCenter','PCOptimizationCenter','MessageCenterUI','HwSettings','HiCenter','MateBookService')) {
        try { Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue } catch {}
    }
    Start-Sleep -Milliseconds 700
}

function Start-HuaweiAll {
    foreach ($s in @('HwPCCoreService','MBAMainService','HiConnectivityService','HwDistributedMainService','HMSCoreService')) {
        try { Start-Service -Name $s -ErrorAction SilentlyContinue } catch {}
    }
    if (-not $NoLaunchUI) {
        Start-Sleep -Seconds 2
        foreach ($exe in @('HwMdcCenter.exe','PCManager.exe')) {
            $full = Join-Path $PcDir $exe
            $pname = [IO.Path]::GetFileNameWithoutExtension($exe)
            if ((Test-Path -LiteralPath $full) -and -not (Get-Process -Name $pname -ErrorAction SilentlyContinue)) {
                try { Start-Process -FilePath $full -WorkingDirectory $PcDir -ErrorAction SilentlyContinue | Out-Null } catch {}
            }
        }
    }
}

function Patch-IdentityDllBuffer([byte[]]$buf, [string]$newSn, [string]$newUuidHex) {
    if (-not (Test-UnsignedPe $buf)) {
        throw 'SAFETY ABORT: Target DLL is signed or not an x64 PE! Refusing to modify.'
    }
    $ascii = [Text.Encoding]::ASCII
    $uni   = [Text.Encoding]::Unicode

    $newSnA  = $ascii.GetBytes($newSn)
    $newSnW  = $uni.GetBytes($newSn)
    $newUuid = Hex-ToBytes $newUuidHex

    $cSys  = Replace-BytesAll $buf ($ascii.GetBytes($LegacySysSn)) $newSnA
    $cBbA  = Replace-BytesAll $buf ($ascii.GetBytes($LegacyBbSn))  $newSnA
    $cBbW  = Replace-BytesAll $buf ($uni.GetBytes($LegacyBbSn))    $newSnW
    $cUuid = Replace-BytesAll $buf (Hex-ToBytes $LegacyUuidHex)    $newUuid

    return @{ sys = $cSys; bbA = $cBbA; bbW = $cBbW; uuid = $cUuid }
}

$ident = Get-OrCreateMachineIdentity
Write-Log ('===== mode=' + $Mode + ' admin=' + (Test-Admin) + ' unifiedSN=' + $ident.sn + ' UDID=' + $ident.udid.Substring(0,8) + '...' + $ident.udid.Substring(56) + ' =====')

if ($Mode -eq 'DryRun') {
    $tmpDir = Join-Path $env:TEMP ('hwpcmod-id-dryrun-' + (Get-Date -Format 'yyyyMMddHHmmss'))
    New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
    try {
        foreach ($t in $Targets) {
            if (-not (Test-Path -LiteralPath $t.Path)) { Write-Log ('[DryRun] skip missing: ' + $t.Path); continue }
            $buf = [IO.File]::ReadAllBytes($t.Path)
            $alreadyA = (Find-AllBytes $buf ([Text.Encoding]::ASCII.GetBytes($ident.sn))).Count
            $alreadyW = (Find-AllBytes $buf ([Text.Encoding]::Unicode.GetBytes($ident.sn))).Count
            if ($alreadyA -eq 3 -and $alreadyW -eq 1) {
                Write-Log ('[DryRun] already unified: ' + $t.Key)
                continue
            }
            $origLen = $buf.Length
            $r = Patch-IdentityDllBuffer $buf $ident.sn $ident.uuidHex
            $outTmp = Join-Path $tmpDir $t.Key
            [IO.File]::WriteAllBytes($outTmp, $buf)
            $verifyBuf = [IO.File]::ReadAllBytes($outTmp)
            $remOldSys = (Find-AllBytes $verifyBuf ([Text.Encoding]::ASCII.GetBytes($LegacySysSn))).Count
            $remOldBbA = (Find-AllBytes $verifyBuf ([Text.Encoding]::ASCII.GetBytes($LegacyBbSn))).Count
            $remOldBbW = (Find-AllBytes $verifyBuf ([Text.Encoding]::Unicode.GetBytes($LegacyBbSn))).Count
            $newCntA   = (Find-AllBytes $verifyBuf ([Text.Encoding]::ASCII.GetBytes($ident.sn))).Count
            $newCntW   = (Find-AllBytes $verifyBuf ([Text.Encoding]::Unicode.GetBytes($ident.sn))).Count
            Write-Log ("[DryRun] {0}: len={1}->{2} replaced(sys={3},bbA={4},bbW={5},uuid={6}) remainOld=({7},{8},{9}) newCnt=(A:{10},W:{11})" -f $t.Key, $origLen, $verifyBuf.Length, $r.sys, $r.bbA, $r.bbW, $r.uuid, $remOldSys, $remOldBbA, $remOldBbW, $newCntA, $newCntW)
            if ($origLen -ne $verifyBuf.Length -or $remOldSys -ne 0 -or $remOldBbA -ne 0 -or $remOldBbW -ne 0 -or $newCntA -ne 3 -or $newCntW -ne 1) {
                throw ('[DryRun] Verification failed on ' + $t.Key)
            }
        }
        Write-Log '[DryRun] ALL CHECKS PASSED.'
    } finally {
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    exit 0
}

if (-not (Test-Admin)) {
    if ($NoPause) { exit 5 }
    Write-Log 'Requesting UAC elevation...'
    $arg = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -Mode ' + $Mode + ' -PcManagerDir "' + $PcDir + '"'
    if ($NoLaunchUI) { $arg += ' -NoLaunchUI' }
    if ($NfcScript)  { $arg += ' -NfcScript "' + $NfcScript + '"' }
    $p = Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $arg -Wait -PassThru
    exit $p.ExitCode
}

if ($Mode -eq 'Apply') {
    $stateObj = [ordered]@{
        sn      = $ident.sn
        uuidHex = $ident.uuidHex
        udid    = $ident.udid
        at      = (Get-Date -Format 'o')
    }
    $stateObj | ConvertTo-Json | Set-Content -LiteralPath $StateFile -Encoding UTF8

    $tmpDir = Join-Path $Root 'staging'
    New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
    $workList = @()
    try {
        foreach ($t in $Targets) {
            if (-not (Test-Path -LiteralPath $t.Path)) { Write-Log ('skip missing: ' + $t.Path); continue }
            $bkFile = Join-Path $BackupDir $t.Key
            $curBuf = [IO.File]::ReadAllBytes($t.Path)
            $alreadyA = (Find-AllBytes $curBuf ([Text.Encoding]::ASCII.GetBytes($ident.sn))).Count
            $alreadyW = (Find-AllBytes $curBuf ([Text.Encoding]::Unicode.GetBytes($ident.sn))).Count
            if ($alreadyA -eq 3 -and $alreadyW -eq 1) {
                Write-Log ('already unified: ' + $t.Path)
                continue
            }
            $hasLegacy = ((Find-AllBytes $curBuf ([Text.Encoding]::ASCII.GetBytes($LegacySysSn))).Count -gt 0) -or
                         ((Find-AllBytes $curBuf ([Text.Encoding]::ASCII.GetBytes($LegacyBbSn))).Count -gt 0)
            if ($hasLegacy) {
                # Always refresh backup from newly installed untouched legacy DLL (handles 165KB/185KB upgrades cleanly)
                Copy-Item -LiteralPath $t.Path -Destination $bkFile -Force
                Write-Log ('backed up original -> ' + $bkFile)
            } elseif (-not (Test-Path -LiteralPath $bkFile)) {
                Write-Log ('skip unrecognized DLL (no legacy SN and no backup): ' + $t.Path)
                continue
            }
            $srcBuf = [IO.File]::ReadAllBytes($bkFile)
            $r = Patch-IdentityDllBuffer $srcBuf $ident.sn $ident.uuidHex
            $staged = Join-Path $tmpDir $t.Key
            [IO.File]::WriteAllBytes($staged, $srcBuf)
            $expHash = Get-Sha256File $staged
            Write-Log ("staged {0}: replaced(sys={1},bbA={2},bbW={3},uuid={4}) sha256={5}" -f $t.Key, $r.sys, $r.bbA, $r.bbW, $r.uuid, $expHash.Substring(0,12))
            $workList += @{ Src = $staged; Dst = $t.Path; Hash = $expHash; Label = $t.Key }
        }

        $hasStaleAside = @(Get-ChildItem -LiteralPath $PcDir -Filter 'version.dll.hwold-*' -File -ErrorAction SilentlyContinue).Count -gt 0
        if ($workList.Count -gt 0 -or $hasStaleAside) {
            Pause-GuardTasks
            try {
                Stop-HuaweiAll
                foreach ($w in $workList) {
                    Replace-FileAtomic $w.Src $w.Dst $w.Hash $w.Label
                }
                # 替换完成后再次强制确保无中途自拉起的旧服务进程（杜绝旧 version.dll 残留内存导致 5298 UDID 错配）
                Stop-HuaweiAll
            } finally {
                Start-HuaweiAll
                Resume-GuardTasks
            }
        }

        if (Test-Path -LiteralPath $NfcIni) {
            $bkIni = Join-Path $BackupDir 'nfcqr.ini.orig'
            if (-not (Test-Path -LiteralPath $bkIni)) {
                Copy-Item -LiteralPath $NfcIni -Destination $bkIni -Force
            }
            $lines = Get-Content -LiteralPath $NfcIni -Encoding UTF8 | ForEach-Object {
                if ($_ -match '^\s*sn\s*=') { 'sn=' + $ident.sn } else { $_ }
            }
            Set-Content -LiteralPath $NfcIni -Value $lines -Encoding UTF8
            Write-Log ('updated nfcqr.ini sn -> ' + $ident.sn)
        }
        if ($NfcScript -and (Test-Path -LiteralPath $NfcScript)) {
            & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $NfcScript
            Write-Log ('regenerated NFC QR via ' + $NfcScript)
        }

        Write-Log ('SUCCESS: Unified SN=' + $ident.sn + ' (UDID=' + $ident.udid.Substring(0,4) + '******' + $ident.udid.Substring(60) + ')')
    } finally {
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
elseif ($Mode -eq 'Restore') {
    Pause-GuardTasks
    try {
        Stop-HuaweiAll
        foreach ($t in $Targets) {
            $bkFile = Join-Path $BackupDir $t.Key
            if (Test-Path -LiteralPath $bkFile) {
                $h = Get-Sha256File $bkFile
                Replace-FileAtomic $bkFile $t.Path $h ('restore-' + $t.Key)
            }
        }
        Stop-HuaweiAll
    } finally {
        Start-HuaweiAll
        Resume-GuardTasks
    }
    $bkIni = Join-Path $BackupDir 'nfcqr.ini.orig'
    if (Test-Path -LiteralPath $bkIni) {
        Copy-Item -LiteralPath $bkIni -Destination $NfcIni -Force
        Write-Log 'restored nfcqr.ini.orig'
    }
    if ($NfcScript -and (Test-Path -LiteralPath $NfcScript)) {
        & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $NfcScript
    }
    Write-Log 'RESTORE COMPLETE: Original identity DLLs and nfcqr.ini restored.'
}

if (-not $NoPause) { Read-Host 'Press Enter to close' }
exit 0
