#requires -Version 5.1
<#
.SYNOPSIS
    华为电脑管家增强安装包 · 卸载器（逆序回滚）。
.DESCRIPTION
    读取安装时写入的 state.json，严格逆序：
      运行卸载脚本（no-bios 任务 / kill-update / color-modes）→ 恢复被覆盖文件的备份 → 删除安装时新增的文件。
    默认使用最近一次安装（BackupRoot\last-install.txt），也可 -StateDir 指定。
.PARAMETER DryRun
    只打印回滚计划，不修改系统。
.PARAMETER Restart
    卸载完成后重启 HwMdcUI/HwMdcCenter（不重启 PCManager）。
#>
[CmdletBinding()]
param(
    [string]$PackageDir = '',
    [string]$PcmDir = '',
    [switch]$TestMode,
    [string]$TestRoot = 'C:\PCMTest',
    [string]$StateDir = '',
    [string]$BackupRoot = '',
    [switch]$DryRun,
    [switch]$Restart,
    [string[]]$Components = @(),
    [switch]$Yes,
    [switch]$NoElevate
)

$ErrorActionPreference = 'Stop'
$scriptDir = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($PackageDir)) { $PackageDir = $scriptDir }
$PackageDir = [System.IO.Path]::GetFullPath($PackageDir).TrimEnd('\')
$script:PcmDirOverride = $PcmDir
$script:TestMode = [bool]$TestMode
$script:TestRoot = [System.IO.Path]::GetFullPath($TestRoot).TrimEnd('\')
$ts = Get-Date -Format 'yyyyMMdd-HHmmss'

function Test-Admin { try { $id = [Security.Principal.WindowsIdentity]::GetCurrent(); return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { return $false } }
function Ensure-Dir { param([string]$Path) if (-not (Test-Path -LiteralPath $Path)) { $null = New-Item -ItemType Directory -Path $Path -Force }; return $Path }
function Write-Utf8Bom { param([string]$Path,[string]$Text) [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($true))) }
function Write-Utf8NoBom { param([string]$Path,[string]$Text) [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false))) }
$script:logLines = [System.Collections.Generic.List[string]]::new()
function Log { param([string]$m,[ValidateSet('INFO','WARN','ERROR','STEP')][string]$lv='INFO') $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $lv, $m; Write-Host $line -ForegroundColor $(switch ($lv) { 'WARN' { 'Yellow' } 'ERROR' { 'Red' } 'STEP' { 'Cyan' } default { 'Gray' } }); $script:logLines.Add($line) }
function Get-PcManagerDir {
    if (-not [string]::IsNullOrWhiteSpace($script:PcmDirOverride)) { return [System.IO.Path]::GetFullPath($script:PcmDirOverride).TrimEnd('\') }
    $candidates = @()
    if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'Huawei\PCManager') }
    if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Huawei\PCManager') }
    foreach ($c in $candidates) { if (Test-Path -LiteralPath (Join-Path $c 'PCManager.exe')) { return $c } }
    return 'C:\Program Files\Huawei\PCManager'
}

if ((-not $DryRun) -and (-not (Test-Admin))) {
    if ($NoElevate) { Write-Host 'ERROR: 需要管理员权限（-NoElevate 已指定）'; exit 5 }
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'), '-PackageDir', ('"' + $PackageDir + '"'))
    if ($PcmDir) { $argList += @('-PcmDir', ('"' + $PcmDir + '"')) }
    if ($StateDir) { $argList += @('-StateDir', ('"' + $StateDir + '"')) }
    if ($BackupRoot) { $argList += @('-BackupRoot', ('"' + $BackupRoot + '"')) }
    if ($Restart -and -not $script:TestMode) { $argList += '-Restart' }
    if ($Yes) { $argList += '-Yes' }
    Write-Host '卸载需要管理员权限，正在静默提权...' -ForegroundColor Cyan
    $p = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList ($argList -join ' ') -Verb RunAs -Wait -PassThru
    exit $p.ExitCode
}

$pcm = Get-PcManagerDir
if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
    if ($script:TestMode) { $BackupRoot = Join-Path $script:TestRoot 'backups' }
    else { $BackupRoot = if (Test-Path -LiteralPath 'D:\') { 'D:\PCManagerBackup\mod-installer' } else { 'C:\ProgramData\HwPcMod\backup\mod-installer' } }
}
$BackupRoot = [System.IO.Path]::GetFullPath($BackupRoot).TrimEnd('\')
$logPath = Join-Path $BackupRoot ('logs\uninstall-' + $ts + '.log')
$result = [ordered]@{
    Kind = 'mod-installer-uninstall'; Timestamp = (Get-Date).ToString('o'); DryRun = [bool]$DryRun
    StateDir = $StateDir; Restored = @(); Removed = @(); RunUndo = @(); Failures = @(); Warnings = @(); Success = $false; LogFile = $logPath
}
$fail = [System.Collections.Generic.List[string]]::new()
$warn = [System.Collections.Generic.List[string]]::new()
function Add-Fail { param([string]$m) $script:fail.Add($m); Log $m 'ERROR' }
function Add-Warn { param([string]$m) $script:warn.Add($m); Log $m 'WARN' }
$actions = @()
$state = $null

try {
    Log ('=' * 96)
    Log ('增强安装包 卸载器 开始（管理员={0}, DryRun={1}）' -f (Test-Admin), [bool]$DryRun)

    if ([string]::IsNullOrWhiteSpace($StateDir)) {
        $ptr = Join-Path $BackupRoot 'last-install.txt'
        if (Test-Path -LiteralPath $ptr) { $StateDir = (Get-Content -LiteralPath $ptr -Raw -Encoding UTF8).Trim().Split("`r`n")[0].Trim() }
    }
    if (-not $StateDir) { throw ('未找到安装记录（检查 ' + $BackupRoot + '）；不搜索其他安装记录') }
    $state = Get-Content -LiteralPath (Join-Path $StateDir 'state.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]::IsNullOrWhiteSpace([string]$state.PcManagerDir) -or
        -not [string]::Equals([IO.Path]::GetFullPath([string]$state.PcManagerDir).TrimEnd('\'), [IO.Path]::GetFullPath($pcm).TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) {
        $StateDir = '' # 不向其他安装的记录目录写入结果
        throw '安装记录 PcManagerDir 与解析的安装路径不一致'
    }
    $script:StateValidated = $true
    $actions = @($state.Actions)
$selectedComponents = @($Components | ForEach-Object { [string]$_ -split "," } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($selectedComponents.Count -gt 0) {
    $actions = @($actions | Where-Object { $selectedComponents -contains [string]$_.Component })
    Log ('按组件筛选卸载: ' + ($selectedComponents -join ', ') + '；actions=' + $actions.Count)
}
    $result.StateDir = $StateDir
    Log ('使用安装记录: {0}（{1} 个动作）' -f $StateDir, $actions.Count)
    Log ('安装时已选组件: ' + (@($state.SelectedComponents) -join ', '))

    # 逆序计划
    $plan = [System.Collections.Generic.List[object]]::new()
    $n = 0
    for ($actionIndex = $actions.Count - 1; $actionIndex -ge 0; $actionIndex--) {
        $a = $actions[$actionIndex]
        $n++
        $item = [ordered]@{ Seq = $n; ActionIndex = $actionIndex; Action = $a; Type = [string]$a.Type; Destination = [string]$a.Destination; Component = [string]$a.Component; Status = 'planned'; Detail = '' }
        switch ([string]$a.Type) {
            'run' {
                if ($a.UndoScript) {
                    $item.Detail = ('run undo: {0} {1}' -f $a.UndoScript, (@($a.UndoArgs) -join ' '))
                    if (-not (Test-Path -LiteralPath $a.UndoScript)) { $item.Status = 'undo-script-missing'; Add-Fail ('卸载脚本不存在: ' + $a.UndoScript) }
                } else { $item.Status = 'no-undo' }
            }
            default {
                if ($a.Existed) {
                    $item.Detail = ('restore backup: {0}' -f $a.Backup)
                    if (-not $a.Backup -or -not (Test-Path -LiteralPath $a.Backup)) { $item.Status = 'backup-missing'; Add-Fail ('备份不存在: ' + $a.Backup) }
                } else { $item.Detail = ('remove added: {0}' -f $a.Destination) }
            }
        }
        $plan.Add([pscustomobject]$item)
    }
    if ($DryRun) {
        foreach ($p in $plan) { Log ('  [{0}] {1}: {2}' -f $p.Status, $p.Component, $p.Detail) }
        Log 'DryRun：回滚计划打印完成（未修改系统）'
        $result.Success = ($fail.Count -eq 0)
        $result.Plan = @($plan)
        exit $(if ($result.Success) { 0 } else { 4 })
    }

    foreach ($p in $plan) {
        try {
            Log ('[{0}/{1}] {2}: {3}' -f $p.Seq, $plan.Count, $p.Component, $p.Detail) 'STEP'
            $a = $p.Action
            if ($p.Status -in @('undo-script-missing', 'backup-missing')) { throw $p.Detail }
            switch ($p.Type) {
                'run' {
                    if ($a.UndoScript -and (Test-Path -LiteralPath $a.UndoScript)) {
                        $uargs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $a.UndoScript) + @($a.UndoArgs | ForEach-Object { ([string]$_).Replace('{PCM}', $pcm) })
                        $oldEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
                        $global:LASTEXITCODE = $null
                        try { & powershell.exe @uargs 2>&1 | ForEach-Object { $l = [string]$_; if ($l.Trim()) { Log ('  [undo] ' + $l) } }; $rc = $LASTEXITCODE } finally { $ErrorActionPreference = $oldEap }
                        $result.RunUndo += [pscustomobject]@{ Script = $a.UndoScript; Args = @($a.UndoArgs); ExitCode = [int]$rc }
                        if ($null -eq $rc -or $rc -ne 0) { throw ('卸载脚本退出码 {0}: {1}' -f $rc, $a.UndoScript) }
                    } elseif ([string]::IsNullOrWhiteSpace([string]$a.UndoScript)) {
                        $p.Status = 'not-applicable'
                        $result.RunUndo += [pscustomobject]@{ Script = ''; Args = @(); ExitCode = $null; Status = 'not-applicable'; ActionIndex = $p.ActionIndex }
                    } else { throw ('卸载脚本不存在: ' + $a.UndoScript) }
                }
                default {
                    if ($a.Existed -and $a.Backup -and (Test-Path -LiteralPath $a.Backup)) {
                        Ensure-Dir (Split-Path $a.Destination -Parent) | Out-Null
                        if (Test-Path -LiteralPath $a.Destination -PathType Container) { Remove-Item -LiteralPath $a.Destination -Recurse -Force -ErrorAction Stop }
                        Copy-Item -LiteralPath $a.Backup -Destination $a.Destination -Recurse -Force
                        $result.Restored += [pscustomobject]@{ Destination = $a.Destination; Backup = $a.Backup }
                    } elseif (-not $a.Existed) {
                        if (Test-Path -LiteralPath $a.Destination) {
                            if (Test-Path -LiteralPath $a.Destination -PathType Container) { Remove-Item -LiteralPath $a.Destination -Recurse -Force -ErrorAction Stop }
                            else { Remove-Item -LiteralPath $a.Destination -Force -ErrorAction Stop }
                            $result.Removed += [pscustomobject]@{ Destination = $a.Destination }
                        }
                    } else { throw ('备份/原状态缺失: ' + $a.Destination) }
                }
            }
        } catch {
            Add-Fail ('回滚失败（{0}）: {1}' -f $p.Component, $_.Exception.Message)
        }
    }

    $result.Success = ($fail.Count -eq 0)
    # 清理指针
    if ($result.Success) {
        $ptr = Join-Path $BackupRoot 'last-install.txt'
        if (Test-Path -LiteralPath $ptr) {
            $cur = (Get-Content -LiteralPath $ptr -Raw -Encoding UTF8).Trim()
            if ($cur -eq $StateDir) { Remove-Item -LiteralPath $ptr -Force -ErrorAction SilentlyContinue }
        }
    }

    if ($Restart) {
        Log '按 -Restart 重启 HwMdcUI/HwMdcCenter（不重启 PCManager）...'
        foreach ($nm in @('HwMdcUI', 'HwMdcCenter', 'HwMdcCenterHelper')) { foreach ($pr in @(Get-Process -Name $nm -ErrorAction SilentlyContinue)) { try { Stop-Process -Id $pr.Id -Force -ErrorAction Stop } catch { } } }
        Start-Sleep -Milliseconds 800
        $hw = Join-Path $pcm 'HwMdcCenter.exe'
        if (Test-Path -LiteralPath $hw) { try { Start-Process -FilePath $hw -ErrorAction Stop; Log '  已重新启动 HwMdcCenter.exe' } catch { Add-Warn ('启动 HwMdcCenter 失败: ' + $_.Exception.Message) } }
    }

    Log ('卸载完成；JSON 报告: ' + (Join-Path $StateDir 'uninstall-result.json'))
}
catch {
    Add-Fail ('卸载异常: ' + $_.Exception.Message)
}
finally {
    if ($fail.Count -gt 0) { $result.Success = $false }
    $result.Failures = @($fail); $result.Warnings = @($warn)
    if (-not $DryRun) {
        if ($script:StateValidated -and $StateDir) { Ensure-Dir $StateDir | Out-Null; Write-Utf8NoBom -Path (Join-Path $StateDir 'uninstall-result.json') -Text ($result | ConvertTo-Json -Depth 8) }
        Ensure-Dir (Split-Path -Parent $logPath) | Out-Null
        try { [System.IO.File]::WriteAllText($logPath, ($script:logLines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false))) | Out-Null } catch { }
    }
    Write-Host ''
    Write-Host ('结果: {0}；安装记录: {1}' -f $(if ($result.Success) { 'SUCCESS' } else { 'FAIL/PARTIAL' }), $StateDir) -ForegroundColor $(if ($result.Success) { 'Green' } else { 'Red' })
    if ($fail.Count -gt 0) { foreach ($f in $fail) { Write-Host ('  - ' + $f) -ForegroundColor Yellow } }
}
exit $(if ($result.Success) { 0 } else { 4 })
