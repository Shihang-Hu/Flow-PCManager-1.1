#requires -Version 5.1
<#
.SYNOPSIS
    华为电脑管家增强安装包 · 安装器运行时（无需修改 BIOS；普通用户一键安装）。
.DESCRIPTION
    读取包内 installer-manifest.json，按 COMPONENTS-FINAL 的顺序：
      前置检查 → 逐组件备份 → 部署文件/配置/脚本 → 可选组件 → 报告与重启提示。
    任何失败自动回滚已执行步骤；所有修改均在 D:\PCManagerBackup\mod-installer\<ts>\ 有备份与 state.json。
.PARAMETER DryRun
    只打印计划并校验源文件/哈希，不修改系统。
.PARAMETER Restart
    安装完成后重启 HwMdcUI/HwMdcCenter（不重启 PCManager，不重启 Windows）。
.PARAMETER KillUpdateLevel
    可选组件 kill-update 的级别：None（默认）/ L1 / L2；选择后自动包含该组件。
.PARAMETER Include
    额外包含的组件 id（如 display-mgmt,color-modes,murocapi）。
.PARAMETER Exclude
    排除默认组件 id。
#>
[CmdletBinding()]
param(
    [string]$PackageDir = '',
    [string]$Manifest = '',
    [string]$PcmDir = '',
    [switch]$TestMode,
    [string]$TestRoot = 'C:\PCMTest',
    [string[]]$Include = @(),
    [string[]]$Exclude = @(),
    [ValidateSet('None', 'Force')][string]$KillUpdateLevel = 'Force',
    [switch]$ExcludeNoBios,
    [switch]$DryRun,
    [switch]$Restart,
    [string]$BackupRoot = '',
    [switch]$Yes,
    [switch]$NoElevate
)

$ErrorActionPreference = 'Stop'
$scriptDir = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($PackageDir)) { $PackageDir = $scriptDir }
$PackageDir = [System.IO.Path]::GetFullPath($PackageDir).TrimEnd('\')
$script:PcmDirOverride = $PcmDir
# 归一化 Include/Exclude：-File 会把 "a,b,c" 作为单个字符串传入；统一拆成数组（也可重复 -Include 传多个）
$script:IncludeList = @()
$script:ExcludeList = @()
foreach ($it in @($Include)) { foreach ($part in ([string]$it -split ',')) { $t = $part.Trim(); if ($t) { $script:IncludeList += $t } } }
foreach ($et in @($Exclude)) { foreach ($part in ([string]$et -split ',')) { $t = $part.Trim(); if ($t) { $script:ExcludeList += $t } } }
$Include = @($script:IncludeList)
$Exclude = @($script:ExcludeList)
$script:TestMode = [bool]$TestMode
$script:TestRoot = [System.IO.Path]::GetFullPath($TestRoot).TrimEnd('\')
if ($script:TestMode -and [string]::IsNullOrWhiteSpace($PcmDir)) { Write-Host 'ERROR: -TestMode 必须同时指定 -PcmDir（测试副本目录）'; exit 5 }
if ([string]::IsNullOrWhiteSpace($Manifest)) { $Manifest = Join-Path $PackageDir 'installer-manifest.json' }
$ts = Get-Date -Format 'yyyyMMdd-HHmmss'

function Test-Admin { try { $id = [Security.Principal.WindowsIdentity]::GetCurrent(); return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { return $false } }
function Ensure-Dir { param([string]$Path) if (-not (Test-Path -LiteralPath $Path)) { $null = New-Item -ItemType Directory -Path $Path -Force }; return $Path }
function Get-Sha256 { param([string]$Path) try { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash } catch { return $null } }
function Write-Utf8Bom { param([string]$Path,[string]$Text) [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($true))) }
function Write-Utf8NoBom { param([string]$Path,[string]$Text) [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false))) }
# v3.2.1：文件共享冲突（IOException）自动清理 + 重试（官方组件/服务安装后会拉起进程占用 PCManager 目录 DLL）
function Stop-KnownFileLockers {
    # TestMode 不枚举、更不终止本机进程/服务。服务生命周期由 prepare 快照拥有。
    if ($script:TestMode) { return @() }
    $killed = @()
    $root = [IO.Path]::GetFullPath((Get-PcManagerDir)).TrimEnd('\') + '\'
    foreach ($pr in @(Get-Process -ErrorAction SilentlyContinue)) {
        try {
            $exe = [string]$pr.Path
            if (-not $exe -or [IO.Path]::GetExtension($exe) -ine '.exe') { continue }
            $exe = [IO.Path]::GetFullPath($exe)
            if (-not $exe.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { continue }
            Stop-Process -Id $pr.Id -Force -ErrorAction Stop
            $killed += ($exe + ':' + $pr.Id)
        } catch { Log ('  无法确认/结束安装目录进程: ' + $_.Exception.Message) 'WARN' }
    }
    if ($killed.Count -gt 0) { Log ('  已结束路径确认的安装目录进程: ' + ($killed -join ',')) 'WARN' }
    return @($killed)
}
function Invoke-FileCopyWithRetry {
    param([string]$Source, [string]$Destination, [int]$MaxAttempts = 3)
    for ($i = 1; $i -le $MaxAttempts; $i++) {
        try { Copy-Item -LiteralPath $Source -Destination $Destination -Force -ErrorAction Stop; return }
        catch {
            # PowerShell 可能包装 IOException；只认 HRESULT_FROM_WIN32(32/33)。
            $sharing = $false
            for ($ex = $_.Exception; $null -ne $ex; $ex = $ex.InnerException) {
                if ($ex.HResult -eq -2147024864 -or $ex.HResult -eq -2147024863) { $sharing = $true; break }
            }
            if (-not $sharing -or $i -ge $MaxAttempts) { throw }
            Log ('  复制遇到共享/锁冲突（{0}），重试 {1}/{2}' -f (Split-Path $Destination -Leaf), $i, $MaxAttempts) 'WARN'
            $null = Stop-KnownFileLockers
            Start-Sleep -Milliseconds 500
        }
    }
}
$script:logLines = [System.Collections.Generic.List[string]]::new()
function Log { param([string]$m,[ValidateSet('INFO','WARN','ERROR','STEP')][string]$lv='INFO') $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $lv, $m; Write-Host $line -ForegroundColor $(switch ($lv) { 'WARN' { 'Yellow' } 'ERROR' { 'Red' } 'STEP' { 'Cyan' } default { 'Gray' } }); $script:logLines.Add($line) }
function Expand-Dst {
    param([string]$Path)
    $p = $Path -replace '\{PCM\}', (Get-PcManagerDir)
    if ($script:TestMode) {
        $p = $p -replace '%LOCALAPPDATA%', (Join-Path $script:TestRoot 'sandbox\LocalAppData')
        $p = $p -replace '%ProgramData%', (Join-Path $script:TestRoot 'sandbox\ProgramData')
        $p = $p -replace [regex]::Escape('C:\Program Files\Huawei\HwLcdEnhancement'), (Join-Path $script:TestRoot 'HwLcdEnhancement')
        $p = $p -replace [regex]::Escape('C:\Program Files\Intel'), (Join-Path $script:TestRoot 'Intel')
        $p = $p -replace [regex]::Escape('C:\Windows\System32\spool\drivers\color'), (Join-Path $script:TestRoot 'Windows\spool\color')
    }
    $p = [Environment]::ExpandEnvironmentVariables($p)
    return $p
}

function Get-PcManagerDir {
    if (-not [string]::IsNullOrWhiteSpace($script:PcmDirOverride)) { return [System.IO.Path]::GetFullPath($script:PcmDirOverride).TrimEnd('\') }
    $candidates = @()
    if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'Huawei\PCManager') }
    if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Huawei\PCManager') }
    foreach ($c in $candidates) { if (Test-Path -LiteralPath (Join-Path $c 'PCManager.exe')) { return $c } }
    return 'C:\Program Files\Huawei\PCManager'
}
function Get-PcManagerVersion {
    $roots = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
    foreach ($root in $roots) {
        try {
            foreach ($k in @(Get-ChildItem -Path $root -ErrorAction Stop)) {
                try { $p = Get-ItemProperty -Path $k.PSPath -ErrorAction Stop; if ([string]$p.DisplayName -match '(?i)(Huawei|PCManager|电脑管家)' -and $p.DisplayVersion) { return [string]$p.DisplayVersion } } catch { }
            }
        } catch { }
    }
    return $null
}

# ---------------- 提权 ----------------
if ((-not $DryRun) -and (-not $script:TestMode) -and (-not (Test-Admin))) {
    if ($NoElevate) { Write-Host 'ERROR: 需要管理员权限（-NoElevate 已指定）'; exit 5 }
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'),
                 '-PackageDir', ('"' + $PackageDir + '"'), '-Manifest', ('"' + $Manifest + '"'), '-PcmDir', ('"' + $PcmDir + '"'),
                 '-KillUpdateLevel', $KillUpdateLevel)
    if ($script:IncludeList.Count -gt 0) { $argList += @('-Include', ('"' + ($script:IncludeList -join ',') + '"')) }
    if ($script:ExcludeList.Count -gt 0) { $argList += @('-Exclude', ('"' + ($script:ExcludeList -join ',') + '"')) }
    if ($ExcludeNoBios) { $argList += '-ExcludeNoBios' }
    if ($Restart -and -not $script:TestMode) { $argList += '-Restart' }
    if ($BackupRoot) { $argList += @('-BackupRoot', ('"' + $BackupRoot + '"')) }
    if ($Yes) { $argList += '-Yes' }
    Write-Host '安装需要管理员权限，正在静默提权...' -ForegroundColor Cyan
    $p = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList ($argList -join ' ') -Verb RunAs -Wait -PassThru
    exit $p.ExitCode
}

$pcm = Get-PcManagerDir
$pcmVer = Get-PcManagerVersion
if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
    if ($script:TestMode) { $BackupRoot = Join-Path $script:TestRoot 'backups' }
    else { $BackupRoot = if (Test-Path -LiteralPath 'D:\') { 'D:\PCManagerBackup\mod-installer' } else { 'C:\ProgramData\HwPcMod\backup\mod-installer' } }
}
$BackupRoot = [System.IO.Path]::GetFullPath($BackupRoot).TrimEnd('\')
$stateDir = Join-Path $BackupRoot $ts
$logPath = Join-Path $BackupRoot ('logs\install-' + $ts + '.log')

$result = [ordered]@{
    Kind = 'mod-installer-install'; Timestamp = (Get-Date).ToString('o'); DryRun = [bool]$DryRun
    PackageDir = $PackageDir; ManifestPath = $Manifest; PcManagerDir = $pcm; PcManagerVersion = $pcmVer
    BackupRoot = $BackupRoot; StateDir = $stateDir; SelectedComponents = @(); Plan = @()
    Actions = @(); Failures = @(); Warnings = @(); Restart = [bool]$Restart; Success = $false; LogFile = $logPath
    RollbackAttempted = $false; RollbackSucceeded = $null; FailedComponent = $null; OptionalFailures = @()
    OriginalError = $null; RollbackFailures = @()
}
$fail = [System.Collections.Generic.List[string]]::new()
$warn = [System.Collections.Generic.List[string]]::new()
function Add-Fail { param([string]$m) $script:fail.Add($m); Log $m 'ERROR' }
function Add-Warn { param([string]$m) $script:warn.Add($m); Log $m 'WARN' }

try {
    Log ('=' * 96)
    Log ('华为电脑管家增强安装包 安装器 v{0} 开始（管理员={1}, DryRun={2}）' -f '1.0.0', (Test-Admin), [bool]$DryRun)
    Log ('安装目录: {0}；PCManager 版本: {1}' -f $pcm, $(if ($pcmVer) { $pcmVer } else { '未检测到' }))
    Log ('包目录: {0}；备份根: {1}' -f $PackageDir, $BackupRoot)

    # ---------------- 前置检查 ----------------
    if (-not (Test-Path -LiteralPath $Manifest)) { Add-Fail ('installer-manifest.json 不存在: ' + $Manifest) }
    if (-not (Test-Path -LiteralPath (Join-Path $pcm 'PCManager.exe'))) { Add-Fail ('未找到 PCManager.exe: ' + $pcm) }
    if ($pcmVer -and $pcmVer -notmatch '^14\.0\.7\.') { Add-Warn ('PCManager 版本 {0} 不是验证过的 14.0.7.x，可能存在兼容问题' -f $pcmVer) }
    $drive = (Get-Item $env:SystemDrive).PSDrive
    try { $freeGB = [math]::Round((Get-PSDrive -Name $drive.Name -ErrorAction SilentlyContinue).Free / 1GB, 1); if ($freeGB -and $freeGB -lt 1) { Add-Warn ('系统盘剩余空间 {0}GB 偏小' -f $freeGB) } } catch { }
    if (Test-Path -LiteralPath $Manifest) {
        $man = Get-Content -LiteralPath $Manifest -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$man.kind -ne 'pcmanager-mod-install-manifest') { Add-Fail 'installer-manifest.json 类型不匹配（kind 期望 pcmanager-mod-install-manifest）' }
    } else { $man = $null }

    # 可选组件：失败只 WARN 跳过，不中断整体安装（installer-manifest.json 中 optional=true 的组件）
    $script:optionalComponents = @()
    if ($man) { $script:optionalComponents = @(@($man.components) | Where-Object { $_.optional -eq $true } | ForEach-Object { [string]$_.id }) }
    Log ('可选（失败可跳过）组件: {0}' -f $(if ($script:optionalComponents.Count) { $script:optionalComponents -join ', ' } else { '(无)' }))

    if ($fail.Count -gt 0) { throw ('前置检查失败: ' + ($fail -join '; ')) }

    # ---------------- 组件选择 ----------------
    $selected = [System.Collections.Generic.List[string]]::new()
    foreach ($cid in @($man.installOrder)) {
        $c = @($man.components | Where-Object { $_.id -eq $cid })[0]
        if ($null -eq $c) { continue }
        if ([string]$c.status -eq 'pending') { continue }
        $isDefault = [bool]$c.default
        $sel = $isDefault
        if (@($Exclude) -contains $cid) { $sel = $false }
        if (@($Include) -contains $cid) { $sel = $true }
        if ($cid -eq 'no-bios-task' -and $ExcludeNoBios) { $sel = $false }
        if ($cid -eq 'kill-update') { $sel = ($KillUpdateLevel -ne 'None') }
        if ($sel) { $selected.Add($cid) }
    }
    if ($script:TestMode) {
        $skipIds = @('no-bios-task', 'kill-update', 'color-modes')
        $skipped = @($selected | Where-Object { $skipIds -contains $_ })
        foreach ($sid in $skipped) { $selected.Remove($sid) | Out-Null }
        if ($skipped.Count -gt 0) { Add-Warn ('TestMode：跳过系统级组件 ' + ($skipped -join ', ') + '（任务/服务/hosts/外部目录；真实环境由正式安装验证）') }
        Log ('TestMode 生效：PcmDir={0}；TestRoot={1}；LOCALAPPDATA/ProgramData 重定向到 sandbox' -f $pcm, $script:TestRoot)
    }
    if ($selected.Count -eq 0) { throw '没有选择任何组件' }
    $result.SelectedComponents = @($selected)
    Log ('已选组件: ' + ($selected -join ', '))

    # ---------------- 构建计划（含目标解析/源校验） ----------------
    $plan = [System.Collections.Generic.List[object]]::new()
    $seq = 0
    foreach ($cid in $selected) {
        $c = @($man.components | Where-Object { $_.id -eq $cid })[0]
        foreach ($s in @($c.steps)) {
            $seq++
            $item = [ordered]@{ Seq = $seq; Component = $cid; Type = [string]$s.type; Status = 'planned'; Detail = '' }
            switch ([string]$s.type) {
                'copy' {
                    $src = Join-Path (Join-Path $PackageDir $cid) ([string]$s.src)
                    $dst = Expand-Dst ([string]$s.dst)
                    $item.Source = $src; $item.Destination = $dst
                    $item.SkipIfExists = [bool]$s.skipIfExists
                    if ($s.onlyIfDirExists) { $item.OnlyIfDirExists = Expand-Dst ([string]$s.onlyIfDirExists) }
                    $item.Detail = ('{0} -> {1}' -f $src, $dst)
                    if (-not (Test-Path -LiteralPath $src)) { $item.Status = 'missing-source'; Add-Fail ('源文件缺失: ' + $src) }
                }
                'copytree' {
                    $srcDir = Join-Path $PackageDir $cid
                    $dstDir = Expand-Dst ([string]$s.dstDir)
                    $item.Source = $srcDir; $item.Destination = $dstDir
                    $item.Detail = ('tree {0} -> {1}' -f $srcDir, $dstDir)
                    if (-not (Test-Path -LiteralPath $srcDir)) { $item.Status = 'missing-source'; Add-Fail ('源目录缺失: ' + $srcDir) }
                }
                'config-add-line' {
                    $dst = Expand-Dst ([string]$s.dst)
                    $item.Destination = $dst; $item.Marker = [string]$s.marker; $item.Line = [string]$s.line; $item.InsertBefore = [string]$s.insertBefore
                    $item.Detail = ('config line to {0} (marker={1})' -f $dst, $s.marker)
                    if (-not (Test-Path -LiteralPath $dst)) { $item.Status = 'missing-target'; Add-Fail ('目标配置文件不存在: ' + $dst) }
                }
                'write-ini' {
                    $dst = Expand-Dst ([string]$s.dst)
                    $item.Destination = $dst; $item.Lines = @($s.lines)
                    $item.Detail = ('write ini {0}' -f $dst)
                }
                'run' {
                    $dst = Expand-Dst ([string]$s.dstDir)
                    $scriptPath = Expand-Dst ([string]$s.script)
                    if ([string]::IsNullOrWhiteSpace([string]$s.script)) { $scriptPath = '' }
                    $item.Script = $scriptPath
                    $args2 = @($s.args)
                    if ([bool]$s.levelArg -and $KillUpdateLevel -ne 'None') { $args2 += @('-Level', $KillUpdateLevel) }
                    $item.Args = $args2
                    if ($s.undoScript) { $item.UndoScript = Expand-Dst ([string]$s.undoScript); $item.UndoArgs = @($s.undoArgs) }
                    $item.Detail = ('run {0} {1}' -f $scriptPath, ($args2 -join ' '))
                    if ($scriptPath -and -not (Test-Path -LiteralPath $scriptPath) -and -not $DryRun) {
                        # run 脚本在安装时由 copytree 先落地；DryRun 下不阻断
                        Add-Warn ('run 脚本尚未落地（将由 copytree 步骤部署）: ' + $scriptPath)
                    }
                }
                default { $item.Status = 'unsupported'; Add-Fail ('不支持步骤类型: ' + $s.type) }
            }
            $plan.Add([pscustomobject]$item)
        }
    }
    $result.Plan = @($plan)
    Log ('计划步骤数: {0}' -f $plan.Count)
    if ($DryRun) {
        foreach ($p in $plan) { Log ('  [{0}] {1}: {2}' -f $p.Status, $p.Component, $p.Detail) }
        if ($fail.Count -eq 0) { Log 'DryRun：计划校验通过（未修改系统）' } else { Log ('DryRun：发现 {0} 个问题' -f $fail.Count) 'ERROR' }
        $result.Success = ($fail.Count -eq 0)
        exit $(if ($result.Success) { 0 } else { 2 })
    }
    if ($fail.Count -gt 0) { throw ('计划校验失败: ' + ($fail -join '; ')) }

    # ---------------- 备份 + 应用 ----------------
    Ensure-Dir $stateDir | Out-Null
    $backupDir = Join-Path $stateDir 'backup'
    Ensure-Dir $backupDir | Out-Null
    $actions = [System.Collections.Generic.List[object]]::new()
    $idx = 0
function Test-PopupGuardPayload {
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Destination)
    $name = [IO.Path]::GetFileName($Source)
    if ($name -ine [IO.Path]::GetFileName($Destination)) { return $false }
    $inputHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $Source -ErrorAction Stop).Hash
    $installedHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $Destination -ErrorAction Stop).Hash
    if (!$inputHash -or !$installedHash) { throw '[PopupGuard] Cannot read the component payload.' }
    if ($inputHash -eq $installedHash) { return $true }
    # Allow clean overwrite-upgrade from known previous HwPcMod 1.1 releases (beta1..beta6-r2).
    $knownLegacyByName = @{
        'popupguard.exe'             = @('32B4237845F38CEF3FCCFD85285E03F5E982A6CCC256B1E889D0C9B6F71DCB55')
        'popupguardrecords.exe'      = @('BCC20C5D07A553910783757220F2F23F0AEAF34F0D1AC1C2677E3A29950E0D64')
        'popupguarduserlauncher.exe' = @('5998AB12A68DA38D7F3774C46536E85F8227D1A5BB25C3B9AFEBF590389D8872')
        'start-popupguard.ps1'       = @(
            '255D932614935281093144EF5B85FD9C4F13C2D165C10B74D57CD32D353A7C81',
            '8CC027AE7859995F7E9A3A2A0D25E9020F94297EACF064B35B307D8F31F7E9C0'
        )
    }
    $key = $name.ToLowerInvariant()
    if ($knownLegacyByName.ContainsKey($key) -and ($installedHash -in $knownLegacyByName[$key])) {
        return $true
    }
    return $false
}

function Assert-PopupGuardExistingPayload {
    param([Parameter(Mandatory)][string]$SourceDirectory, [Parameter(Mandatory)][string]$DeployDirectory)
    foreach ($name in 'PopupGuard.exe', 'PopupGuardRecords.exe', 'Start-PopupGuard.ps1', 'PopupGuardUserLauncher.exe') {
        $source = Join-Path $SourceDirectory $name
        $destination = Join-Path $DeployDirectory $name
        if (!(Test-Path -LiteralPath $source -PathType Leaf -ErrorAction Stop)) {
            throw ('[PopupGuard] 安装包缺少弹窗拦截文件 ' + $name)
        }
        if (!(Test-Path -LiteralPath $destination -ErrorAction Stop)) { continue }
        if (!(Test-Path -LiteralPath $destination -PathType Leaf -ErrorAction Stop) -or
            !(Test-PopupGuardPayload -Source $source -Destination $destination)) {
            throw ('[PopupGuard] 已安装的弹窗拦截文件与本版不兼容：' + $destination + '。已保留现有文件。')
        }
    }
}

    if ($selected -contains 'popupguard') {
        try {
            Assert-PopupGuardExistingPayload -SourceDirectory (Join-Path $PackageDir 'popupguard') -DeployDirectory (Expand-Dst '%ProgramData%\HwPcMod\components\popupguard')
        } catch {
            $result.FailedComponent = 'popupguard'
            Log $_.Exception.Message 'ERROR'
            throw
        }
    }
    function Backup-Target {
        param([string]$Path)
        $script:idx++
        $rec = [ordered]@{ Index = $script:idx; Path = $Path; Existed = (Test-Path -LiteralPath $Path); Backup = $null; Sha256 = $null; IsDir = $false }
        if ($rec.Existed) {
            $leaf = Split-Path $Path -Leaf
            if (-not $leaf) { $leaf = 'item' }
            $b = Join-Path $backupDir ('{0:D4}_{1}' -f $rec.Index, $leaf)
            if (Test-Path -LiteralPath $Path -PathType Container) { Copy-Item -LiteralPath $Path -Destination $b -Recurse -Force; $rec.IsDir = $true }
            else {
                $rec.Sha256 = Get-Sha256 $Path
                if (-not $rec.Sha256) { throw ('无法读取备份前哈希: ' + $Path) }
                Invoke-FileCopyWithRetry -Source $Path -Destination $b
                if ((Get-Sha256 $b) -ne $rec.Sha256) { throw ('备份哈希不一致: ' + $Path) }
            }
            $rec.Backup = $b
        }
        return [pscustomobject]$rec
    }

    # 只清理路径确认的安装目录 exe；服务由 prepare 快照管理，TestMode 不操作本机。
    Log '复制前检查安装目录 exe 占用（TestMode 跳过；不停止服务）' 'INFO'
    $null = Stop-KnownFileLockers
    Start-Sleep -Milliseconds 600
    $script:optionalSkipped = @{}
    foreach ($p in $plan) {
        if ($script:optionalSkipped[$p.Component]) { continue }
        try {
            Log ('[{0}/{1}] {2}: {3}' -f $p.Seq, $plan.Count, $p.Component, $p.Detail) 'STEP'
            switch ($p.Type) {
                'copy' {
                    if ($p.SkipIfExists -and (Test-Path -LiteralPath $p.Destination)) { Log ('  跳过（已存在）: ' + $p.Destination) 'WARN'; $p.Status = 'skipped'; continue }
                    if ($p.OnlyIfDirExists -and -not (Test-Path -LiteralPath $p.OnlyIfDirExists)) { Log ('  跳过（目录不存在）: ' + $p.OnlyIfDirExists) 'WARN'; $p.Status = 'skipped'; continue }
                    $rec = Backup-Target -Path $p.Destination
                    $actions.Add([pscustomobject]@{ Type = $(switch ($p.Type) { 'config-add-line' { 'config' } 'write-ini' { 'ini' } default { 'copy' } }); Destination = $p.Destination; Backup = $rec.Backup; Sha256 = $rec.Sha256; Existed = $rec.Existed; Component = $p.Component })
                    Ensure-Dir (Split-Path $p.Destination -Parent) | Out-Null
                    Invoke-FileCopyWithRetry -Source $p.Source -Destination $p.Destination
                    $h = Get-Sha256 $p.Destination; $exp = Get-Sha256 $p.Source
                    if ($h -ne $exp) { throw ('复制后哈希不一致: ' + $p.Destination) }
                    $p.Status = 'done'
                }
                'copytree' {
                    $files = @(Get-ChildItem -LiteralPath $p.Source -Recurse -File -ErrorAction Stop)
                    foreach ($f in $files) {
                        $rel = $f.FullName.Substring($p.Source.Length).TrimStart('\')
                        $dst = Join-Path $p.Destination $rel
                        $rec = Backup-Target -Path $dst
                        $actions.Add([pscustomobject]@{ Type = 'copy'; Destination = $dst; Backup = $rec.Backup; Sha256 = $rec.Sha256; Existed = $rec.Existed; Component = $p.Component })
                        Ensure-Dir (Split-Path $dst -Parent) | Out-Null
                        Invoke-FileCopyWithRetry -Source $f.FullName -Destination $dst
                        if ((Get-Sha256 $dst) -ne (Get-Sha256 $f.FullName)) { throw ('复制后哈希不一致: ' + $dst) }
                    }
                    $p.Status = 'done'
                }
                'config-add-line' {
                    $rec = Backup-Target -Path $p.Destination
                    $actions.Add([pscustomobject]@{ Type = $(switch ($p.Type) { 'config-add-line' { 'config' } 'write-ini' { 'ini' } default { 'copy' } }); Destination = $p.Destination; Backup = $rec.Backup; Sha256 = $rec.Sha256; Existed = $rec.Existed; Component = $p.Component })
                    $bytes = [IO.File]::ReadAllBytes($p.Destination)
                    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
                    $enc = New-Object System.Text.UTF8Encoding($false)
                    $text = $enc.GetString($bytes)
                    if ($hasBom) { $text = $text.TrimStart([char]0xFEFF) }
                    if ($text.Contains($p.Marker)) {
                        $lines = $text -split "`r?`n"; $out = foreach ($ln in $lines) { if ($ln.Contains($p.Marker)) { $p.Line } else { $ln } }; $text = ($out -join "`r`n")
                    } elseif ($text.Contains($p.InsertBefore)) {
                        $idx2 = $text.LastIndexOf($p.InsertBefore)
                        $lineStart = $idx2
                        while ($lineStart -gt 0 -and $text[$lineStart - 1] -ne "`n") { $lineStart-- }
                        $text = $text.Substring(0, $lineStart) + $p.Line + "`r`n" + $text.Substring($lineStart)
                    } else { throw ('未找到插入点 {0}: {1}' -f $p.InsertBefore, $p.Destination) }
                    if ($hasBom) { $text = [char]0xFEFF + $text }
                    [System.IO.File]::WriteAllText($p.Destination, $text, $enc)
                    $p.Status = 'done'
                }
                'write-ini' {
                    $rec = Backup-Target -Path $p.Destination
                    $actions.Add([pscustomobject]@{ Type = $(switch ($p.Type) { 'config-add-line' { 'config' } 'write-ini' { 'ini' } default { 'copy' } }); Destination = $p.Destination; Backup = $rec.Backup; Sha256 = $rec.Sha256; Existed = $rec.Existed; Component = $p.Component })
                    Ensure-Dir (Split-Path $p.Destination -Parent) | Out-Null
                    [System.IO.File]::WriteAllText($p.Destination, (($p.Lines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
                    $p.Status = 'done'
                }
                'run' {
                    if (-not (Test-Path -LiteralPath $p.Script)) { throw ('run 脚本不存在: ' + $p.Script) }
                    $runArgValues = @($p.Args | ForEach-Object { ([string]$_).Replace('{PCM}', (Get-PcManagerDir)) })
                    $runArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $p.Script) + $runArgValues
                    $runAction = [pscustomobject]@{ Type = 'run'; Destination = $p.Script; Args = @($p.Args); UndoScript = $p.UndoScript; UndoArgs = @($p.UndoArgs); ExitCode = $null; Component = $p.Component }
                    $actions.Add($runAction)
                    $oldEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
                    try { & powershell.exe @runArgs 2>&1 | ForEach-Object { $line = [string]$_; if ($line.Trim()) { Log ('  [run] ' + $line) } }; $rc = $LASTEXITCODE } finally { $ErrorActionPreference = $oldEap }
                    $runAction.ExitCode = [int]$rc
                    if ($rc -ne 0) { throw ('脚本退出码 {0}: {1}' -f $rc, $p.Script) }
                    $p.Status = 'done'
                }
            }
        } catch {
            $stepError = $_.Exception.Message
            if ($script:optionalComponents -contains [string]$p.Component) {
                $script:optionalSkipped[$p.Component] = $true
                $result.OptionalFailures += ('{0}: {1}' -f $p.Component, $stepError)
                Add-Warn ('可选组件失败，已跳过（不影响整体安装）: {0}: {1}' -f $p.Component, $stepError)
                continue
            }
            $result.FailedComponent = $p.Component
            Add-Fail ('步骤失败（{0}）: {1}' -f $p.Component, $stepError)
            throw
        }
    }

    # ---------------- 完成：状态/报告 ----------------
    $result.Actions = @($actions)
    $result.Success = ($fail.Count -eq 0)
    if (@($result.OptionalFailures).Count -gt 0) {
        Log ('可选组件失败 {0} 个（已跳过，不影响安装判定）: {1}' -f @($result.OptionalFailures).Count, (@($result.OptionalFailures) -join '; ')) 'WARN'
    }
    if (-not $result.Success) { throw ('安装失败: ' + ($fail -join '; ')) }

    $installedManifest = Join-Path $stateDir 'installed-manifest.json'
    Copy-Item -LiteralPath $Manifest -Destination $installedManifest -Force
    $state = [ordered]@{
        Kind = 'mod-installer-state'; Timestamp = (Get-Date).ToString('o'); PackageDir = $PackageDir
        PcManagerDir = $pcm; PcManagerVersion = $pcmVer; SelectedComponents = @($selected)
        KillUpdateLevel = $KillUpdateLevel; BackupRoot = $BackupRoot; BackupDir = $backupDir
        Actions = @($actions); LogFile = $logPath; InstalledManifest = $installedManifest
    }
    Write-Utf8NoBom -Path (Join-Path $stateDir 'state.json') -Text ($state | ConvertTo-Json -Depth 8)
    $latestPointer = Join-Path $BackupRoot 'last-install.txt'
    Write-Utf8NoBom -Path $latestPointer -Text ($stateDir + "`r`n")

    if ($Restart -and -not $script:TestMode) {
        Log '按 -Restart 重启 HwMdcUI/HwMdcCenter（不重启 PCManager）...'
        foreach ($n in @('HwMdcUI', 'HwMdcCenter', 'HwMdcCenterHelper')) {
            foreach ($pr in @(Get-Process -Name $n -ErrorAction SilentlyContinue)) { try { Stop-Process -Id $pr.Id -Force -ErrorAction Stop; Log ('  已结束 ' + $n + '(' + $pr.Id + ')') } catch { Add-Warn ('结束进程失败: ' + $n + ' - ' + $_.Exception.Message) } }
        }
        Start-Sleep -Milliseconds 800
        $hw = Join-Path $pcm 'HwMdcCenter.exe'
        if (Test-Path -LiteralPath $hw) { try { Start-Process -FilePath $hw -ErrorAction Stop; Log '  已重新启动 HwMdcCenter.exe' } catch { Add-Warn ('启动 HwMdcCenter 失败: ' + $_.Exception.Message) } }
        else { Add-Warn '未找到 HwMdcCenter.exe，跳过重启组件' }
    }

    $md = [System.Collections.Generic.List[string]]::new()
    $md.Add('# 华为电脑管家增强安装包 · 安装报告')
    $md.Add('')
    $md.Add(('- 结果: **SUCCESS**（DryRun={0}）' -f [bool]$DryRun))
    $md.Add(('- 时间: {0}；管理员: {1}' -f (Get-Date).ToString('o'), (Test-Admin)))
    $md.Add(('- 安装目录: `{0}`；PCManager 版本: {1}' -f $pcm, $(if ($pcmVer) { $pcmVer } else { '未检测到' })))
    $md.Add(('- 已选组件: `{0}`' -f ($selected -join '`, `')))
    $md.Add(('- kill-update 选择: {0}' -f $KillUpdateLevel))
    $md.Add(('- 备份/状态目录: `{0}`' -f $stateDir))
    $md.Add(('- 日志: `{0}`' -f $logPath))
    $md.Add('')
    $md.Add('## 操作清单')
    $md.Add('')
    $md.Add('| # | 组件 | 类型 | 目标 | 备份 |')
    $md.Add('| --- | --- | --- | --- | --- |')
    $i2 = 0
    foreach ($a in $actions) { $i2++; $md.Add(('| {0} | {1} | {2} | `{3}` | `{4}` |' -f $i2, $a.Component, $a.Type, $a.Destination, $a.Backup)) }
    $md.Add('')
    $md.Add('## 安装后提示')
    foreach ($cv in @($man.caveats)) { $md.Add('- ' + $cv) }
    if ($script:TestMode) { $md.Add('- TestMode：未重启任何本机进程') }
    elseif ($Restart) { $md.Add('- 已按 -Restart 重启 HwMdcUI/HwMdcCenter') } else { $md.Add('- 未自动重启：请手动重启电脑管家，或重启电脑后生效') }
    $md.Add('')
    $md.Add('## 卸载')
    $md.Add('- 运行包内 `Uninstall.ps1`（或 Inno 卸载项）；会读取本状态目录逆序恢复。')
    Write-Utf8Bom -Path (Join-Path $stateDir 'INSTALL-REPORT.md') -Text (($md -join "`r`n") + "`r`n")
    Log ('安装完成；报告: ' + (Join-Path $stateDir 'INSTALL-REPORT.md'))
}
catch {
    $result.Success = $false
    $result.OriginalError = [ordered]@{
        Message = $_.Exception.Message; ExceptionType = $_.Exception.GetType().FullName
        HResult = $_.Exception.HResult; FullyQualifiedErrorId = $_.FullyQualifiedErrorId
        PositionMessage = $_.InvocationInfo.PositionMessage; ScriptStackTrace = $_.ScriptStackTrace
    }
    $result.Actions = @($actions)
    Add-Fail ('安装异常: ' + $_.Exception.Message)
    $rollbackErrors = [System.Collections.Generic.List[object]]::new()
    $result.RollbackAttempted = (@($actions | Where-Object { $null -ne $_ }).Count -gt 0)
    # 自动回滚已执行动作（逆序）
    try {
        Log '失败：自动回滚已执行步骤...' 'WARN'
        $acts = @($actions | Where-Object { $null -ne $_ })
        if ($acts.Count -gt 0) { [array]::Reverse($acts) }
        foreach ($a in $acts) {
            if ($null -eq $a) { continue }
            try {
                if ($a.Type -eq 'run') {
                    if ([string]::IsNullOrWhiteSpace([string]$a.UndoScript) -or -not (Test-Path -LiteralPath ([string]$a.UndoScript))) { throw ('无法回滚 run（缺少 undo）: ' + $a.Destination) }
                    $uargs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $a.UndoScript) + @($a.UndoArgs | ForEach-Object { ([string]$_).Replace('{PCM}', (Get-PcManagerDir)) })
                    & powershell.exe @uargs 2>&1 | ForEach-Object { $l = [string]$_; if ($l.Trim()) { Log ('  [rollback-run] ' + $l) } }
                    if ($LASTEXITCODE -ne 0) { throw ('undo 失败 exit=' + $LASTEXITCODE) }
                } elseif ($a.Existed) {
                    if ([string]::IsNullOrWhiteSpace([string]$a.Backup) -or -not (Test-Path -LiteralPath ([string]$a.Backup) -PathType Leaf)) { throw ('回滚备份缺失: ' + $a.Destination) }
                    if (-not $a.Sha256 -or (Get-Sha256 $a.Backup) -ne $a.Sha256) { throw ('回滚备份哈希不一致: ' + $a.Destination) }
                    Ensure-Dir (Split-Path ([string]$a.Destination) -Parent) | Out-Null
                    Invoke-FileCopyWithRetry -Source $a.Backup -Destination $a.Destination
                    if ((Get-Sha256 $a.Destination) -ne $a.Sha256) { throw ('回滚恢复哈希不一致: ' + $a.Destination) }
                    Log ('  恢复备份并核对哈希: ' + $a.Destination)
                } elseif (-not [string]::IsNullOrWhiteSpace([string]$a.Destination) -and (Test-Path -LiteralPath ([string]$a.Destination))) {
                    Remove-Item -LiteralPath $a.Destination -Force -ErrorAction Stop
                    if (Test-Path -LiteralPath $a.Destination) { throw ('回滚删除失败: ' + $a.Destination) }
                    Log ('  删除新增: ' + $a.Destination)
                }
            } catch {
                $rollbackErrors.Add([pscustomobject]@{ Component = $a.Component; Destination = $a.Destination; Message = $_.Exception.Message; PositionMessage = $_.InvocationInfo.PositionMessage; ScriptStackTrace = $_.ScriptStackTrace })
                Add-Fail ('回滚失败: ' + $_.Exception.Message)
            }
        }
    } catch {
        $rollbackErrors.Add([pscustomobject]@{ Message = $_.Exception.Message; PositionMessage = $_.InvocationInfo.PositionMessage; ScriptStackTrace = $_.ScriptStackTrace })
        Add-Fail ('自动回滚异常: ' + $_.Exception.Message)
    }
    $result.RollbackFailures = @($rollbackErrors)
    if ($result.RollbackAttempted) {
        $result.RollbackSucceeded = ($rollbackErrors.Count -eq 0)
        if ($result.RollbackSucceeded) { Log '自动回滚完成（全部动作验证通过）' 'WARN' }
        else { Log '自动回滚不完整：存在失败，需人工恢复' 'ERROR' }
    }
}
finally {
    $result.Failures = @($fail); $result.Warnings = @($warn)
    if (-not $DryRun) {
        Ensure-Dir (Split-Path -Parent $logPath) | Out-Null
        Ensure-Dir $stateDir | Out-Null
        Write-Utf8NoBom -Path (Join-Path $stateDir 'install-result.json') -Text ($result | ConvertTo-Json -Depth 8)
        Write-Utf8Bom -Path (Join-Path $stateDir 'INSTALL-ERROR.md') -Text (($script:logLines -join "`r`n") + "`r`n")
        try { [System.IO.File]::WriteAllText($logPath, ($script:logLines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false))) | Out-Null } catch { }
    } else {
        Write-Host 'DryRun：未创建安装状态/备份目录（零系统修改）'
    }
    Write-Host ''
    Write-Host ('结果: {0}；状态目录: {1}' -f $(if ($result.Success) { 'SUCCESS' } else { 'FAIL（已尝试自动回滚）' }), $stateDir) -ForegroundColor $(if ($result.Success) { 'Green' } else { 'Red' })
    if ($fail.Count -gt 0) { foreach ($f in $fail) { Write-Host ('  - ' + $f) -ForegroundColor Yellow } }
}
exit $(if ($result.Success) { 0 } else { 4 })
