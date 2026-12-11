# Repair stale Windows shell brand surfaces for Huawei apps installed from the
# white-label (XX) PC Manager package.
#
# Background:
#   The upstream PC Manager 14.0.7.310(C233) package is an OEM white-label
#   build: when the OEM brand is not configured it keeps the literal
#   placeholders "XX" (short brand) and "XXXXXX" (long brand).  Those
#   placeholders are baked into install-time shell artifacts:
#
#     - HKCU\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\MuiCache
#       ("<exe>.FriendlyAppName"), e.g. "XXXXXX图片查看器" / "XXXXXX Share";
#     - Start Menu / Quick Launch shortcuts, e.g.
#       "...\Programs\XXXXXX\PCManager\XX电脑管家.lnk".  Task Manager takes the
#       name of its "应用" row from the shell app registration, i.e. from this
#       shortcut, so Task Manager keeps showing "XX电脑管家";
#     - the ARP entry DisplayName ("设置 > 应用"), e.g.
#       "XX电脑管家（多屏协同和官方驱动）".
#
#   After the FLOW identity layer makes PC Manager report a HUAWEI machine the
#   app renders the proper 华为 brand again, but these shell artifacts are only
#   written at install time and never refreshed.
#
# This script rewrites ONLY placeholder brand names on Huawei-owned targets,
# backs every change up and can restore the previous state.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File Repair-ShellBrandCache.ps1
#   powershell -ExecutionPolicy Bypass -File Repair-ShellBrandCache.ps1 -DryRun
#   powershell -ExecutionPolicy Bypass -File Repair-ShellBrandCache.ps1 -Restore
#   powershell -ExecutionPolicy Bypass -File Repair-ShellBrandCache.ps1 -RestartExplorer
#
# Administrator rights are required for the public (all users) Start Menu
# shortcut and the HKLM uninstall entry; without them only MuiCache and
# per-user shortcuts are repaired (a warning is printed).
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Restore,
    [switch]$RestartExplorer,
    [string]$BrandName = '华为'
)

$ErrorActionPreference = 'Stop'

$MuiCacheKey = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\MuiCache'
$LegacyMuiCacheKey = 'HKCU:\Software\Microsoft\Windows\ShellNoRoam\MUICache'
$BackupDir = Join-Path $env:LOCALAPPDATA 'HwPcMod'
$BackupFile = Join-Path $BackupDir 'shell-brand-cache-backup.json'
$script:Wsh = $null
$script:Warnings = New-Object System.Collections.Generic.List[string]

# Canonical display names for the well-known PC Manager executables.  Anything
# not listed falls back to replacing the leading X-placeholder run with the
# brand (see Resolve-BrandName).
$KnownNames = @{
    'hwphotoviewer.exe'     = ($BrandName + '图片查看器')
    'hwshareui.exe'         = ($BrandName + '分享')
    'hwmirror.exe'          = '多屏协同'
    'hwmdcui.exe'           = '超级终端'
    'hwtransferstation.exe' = '文件中转站'
    'hwsettings.exe'        = '设置中心'
    'pcmanager.exe'         = '电脑管家'
    'uninstallguide.exe'    = '卸载向导'
    'screensnipper.exe'     = '截图'
    'hwexscreen.exe'        = 'Huawei Extend Screen Viewer'
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Add-Warning([string]$Message) {
    if (-not $script:Warnings.Contains($Message)) { $script:Warnings.Add($Message) }
}

function Test-HuaweiExePath([string]$Path) {
    if (-not $Path) { return $false }
    foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $root) { continue }
        $prefix = [IO.Path]::GetFullPath($root).TrimEnd('\') + '\Huawei\'
        if ($Path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Test-MaskedBrand([string]$Name) {
    if (-not $Name) { return $false }
    # White-label placeholder runs are "XX..." (short brand) or "XXXXXX"
    # (long brand).  Only treat a name as masked when the X run is a whole
    # token prefix, so unrelated names are never touched.
    return ($Name -match '^X{2,}') -or ($Name -match 'X{6}')
}

function Resolve-MaskedBrandText([string]$Text) {
    if (-not $Text) { return $null }
    $new = $Text -replace 'X{6}', $BrandName
    $new = $new -replace '^X{2,}', $BrandName
    if ($new -eq $Text) { return $null }
    return $new
}

function Resolve-BrandName([string]$ExePath, [string]$CurrentName) {
    $leaf = [IO.Path]::GetFileName($ExePath).ToLowerInvariant()
    if ($KnownNames.ContainsKey($leaf)) { return $KnownNames[$leaf] }
    return Resolve-MaskedBrandText $CurrentName
}

function Get-ShortcutTarget([string]$Path) {
    try {
        if (-not $script:Wsh) { $script:Wsh = New-Object -ComObject WScript.Shell }
        return [string]$script:Wsh.CreateShortcut($Path).TargetPath
    } catch { return '' }
}

function Get-ShortcutRoots {
    $roots = @()
    foreach ($special in @('StartMenu', 'CommonStartMenu')) {
        $base = [Environment]::GetFolderPath($special)
        if ($base) { $roots += (Join-Path $base 'Programs') }
    }
    $quickLaunch = Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch'
    if (Test-Path -LiteralPath $quickLaunch) { $roots += $quickLaunch }
    return @($roots | Select-Object -Unique)
}

function New-ShortcutRenameOps {
    # Returns shortcut/folder renames that are possible right now.  Called
    # repeatedly by the apply loop so parent-folder renames never leave stale
    # child paths behind.
    $ops = @()
    foreach ($root in (Get-ShortcutRoots)) {
        if (-not (Test-Path -LiteralPath $root)) { continue }

        # 1) masked folders, e.g. "...\Programs\XXXXXX\PCManager"
        $dirs = @(Get-ChildItem -LiteralPath $root -Directory -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '^X{2,}' } |
                Sort-Object { ($_.FullName.Split('\')).Count })
        foreach ($dir in $dirs) {
            $newName = Resolve-MaskedBrandText $dir.Name
            if (-not $newName) { continue }
            $newPath = Join-Path $dir.Parent.FullName $newName
            if (Test-Path -LiteralPath $newPath) {
                Add-Warning ('shortcut folder target already exists: ' + $newPath)
                continue
            }
            # Only repair folders that actually hold Huawei app shortcuts.
            $hasHuawei = $false
            foreach ($lnk in @(Get-ChildItem -LiteralPath $dir.FullName -Filter *.lnk -File -Recurse -ErrorAction SilentlyContinue)) {
                if (Test-HuaweiExePath (Get-ShortcutTarget $lnk.FullName)) { $hasHuawei = $true; break }
            }
            if (-not $hasHuawei) { continue }
            $ops += [pscustomobject]@{ Kind = 'shortcut'; OldPath = $dir.FullName; NewPath = $newPath }
        }

        # 2) masked shortcut files, e.g. "XX电脑管家.lnk"
        $links = @(Get-ChildItem -LiteralPath $root -Filter *.lnk -File -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $_.BaseName -match 'X{2,}' })
        foreach ($lnk in $links) {
            if (-not (Test-HuaweiExePath (Get-ShortcutTarget $lnk.FullName))) { continue }
            $newBase = Resolve-MaskedBrandText $lnk.BaseName
            if (-not $newBase) { continue }
            $newPath = Join-Path $lnk.Directory.FullName ($newBase + $lnk.Extension)
            if (Test-Path -LiteralPath $newPath) {
                Add-Warning ('shortcut target already exists: ' + $newPath)
                continue
            }
            $ops += [pscustomobject]@{ Kind = 'shortcut'; OldPath = $lnk.FullName; NewPath = $newPath }
        }
    }
    return @($ops)
}

function Get-UninstallBrandEntries {
    $entries = @()
    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        foreach ($key in @(Get-ChildItem -Path $root -ErrorAction SilentlyContinue)) {
            try {
                $p = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
                if (-not $p -or -not $p.DisplayName) { continue }
                if (-not (Test-MaskedBrand ([string]$p.DisplayName))) { continue }
                $identity = (@($p.UninstallString, $p.InstallLocation, $p.DisplayIcon, $p.Publisher) -join ' ')
                if ($identity -notmatch '(?i)Huawei|PCManager') { continue }
                $newName = Resolve-MaskedBrandText ([string]$p.DisplayName)
                if (-not $newName) { continue }
                $entries += [pscustomobject]@{
                    Kind      = 'uninstallName'
                    KeyName   = $key.PSPath
                    ValueName = 'DisplayName'
                    OldValue  = [string]$p.DisplayName
                    NewValue  = $newName
                }
            } catch { }
        }
    }
    return @($entries)
}

function Get-TargetEntries([string]$Key) {
    $entries = @()
    if (-not (Test-Path -LiteralPath $Key)) { return $entries }
    $item = Get-Item -LiteralPath $Key
    foreach ($valueName in @($item.GetValueNames())) {
        if ($valueName -notmatch '^(?<exe>.+\.exe)\.FriendlyAppName$') { continue }
        $entries += [pscustomobject]@{
            Kind      = 'muiCache'
            KeyName   = $Key
            ValueName = $valueName
            ExePath   = $Matches['exe']
            Friendly  = [string](Get-ItemProperty -LiteralPath $Key -Name $valueName -ErrorAction SilentlyContinue).$valueName
        }
    }
    return $entries
}

function Read-BackupTable {
    if (-not (Test-Path -LiteralPath $BackupFile)) { return @() }
    try {
        $raw = Get-Content -LiteralPath $BackupFile -Raw -Encoding UTF8 | ConvertFrom-Json
        return @($raw.entries)
    } catch { return @() }
}

function Save-BackupTable($Entries) {
    if (-not (Test-Path -LiteralPath $BackupDir)) { New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null }
    [ordered]@{
        schemaVersion = 2
        timestamp     = (Get-Date).ToString('o')
        entries       = @($Entries)
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $BackupFile -Encoding UTF8
}

# ---------------------------------------------------------------- restore path
if ($Restore) {
    $backup = @(Read-BackupTable)
    if ($backup.Count -eq 0) {
        Write-Host ('没有可恢复的备份（' + $BackupFile + '），跳过。')
        exit 0
    }
    if (-not (Test-IsAdmin)) {
        Write-Host '提示：当前不是管理员，公共开始菜单快捷方式和 HKLM 应用列表项可能无法恢复。'
    }
    $restored = 0
    $failed = 0
    for ($i = $backup.Count - 1; $i -ge 0; $i--) {
        $e = $backup[$i]
        $kind = [string]$e.Kind
        if (-not $kind) { $kind = 'muiCache' }
        switch ($kind) {
            'shortcut' {
                if (-not (Test-Path -LiteralPath $e.NewPath)) {
                    Write-Host ('[skip] 快捷方式已不在新路径: ' + $e.NewPath)
                    continue
                }
                if ($DryRun) {
                    Write-Host ('[dry-run] rename "' + $e.NewPath + '" -> "' + $e.OldPath + '"')
                    continue
                }
                try {
                    $oldParent = Split-Path -Parent $e.OldPath
                    if (-not (Test-Path -LiteralPath $oldParent)) { New-Item -ItemType Directory -Force -Path $oldParent | Out-Null }
                    Move-Item -LiteralPath $e.NewPath -Destination $e.OldPath -Force
                    Write-Host ('restored name: "' + $e.OldPath + '"')
                    $restored++
                } catch {
                    Write-Host ('[failed] ' + $e.OldPath + ' : ' + $_.Exception.Message)
                    $failed++
                }
            }
            'uninstallName' {
                if (-not (Test-Path -LiteralPath $e.KeyName)) { continue }
                if ($DryRun) {
                    Write-Host ('[dry-run] ' + $e.ValueName + ' = "' + $e.OldValue + '"')
                    continue
                }
                try {
                    Set-ItemProperty -LiteralPath $e.KeyName -Name $e.ValueName -Value ([string]$e.OldValue) -Force
                    Write-Host ('restored ' + $e.ValueName + ' = "' + $e.OldValue + '"')
                    $restored++
                } catch {
                    Write-Host ('[failed] ' + $e.KeyName + ' : ' + $_.Exception.Message)
                    $failed++
                }
            }
            default {
                if (-not (Test-Path -LiteralPath $e.KeyName)) { continue }
                if ($DryRun) {
                    Write-Host ('[dry-run] restore ' + $e.ValueName + ' = "' + $e.OldValue + '"')
                    continue
                }
                try {
                    New-ItemProperty -LiteralPath $e.KeyName -Name $e.ValueName -Value ([string]$e.OldValue) -PropertyType String -Force | Out-Null
                    Write-Host ('restored ' + $e.ValueName + ' = "' + $e.OldValue + '"')
                    $restored++
                } catch {
                    Write-Host ('[failed] ' + $e.KeyName + ' : ' + $_.Exception.Message)
                    $failed++
                }
            }
        }
    }
    if (-not $DryRun) {
        if ($failed -eq 0) { Remove-Item -LiteralPath $BackupFile -Force -ErrorAction SilentlyContinue }
        Write-Host ('已恢复 ' + $restored + ' 项' + $(if ($failed -gt 0) { '，' + $failed + ' 项失败（备份保留）' } else { '，并删除备份文件' }) + '。')
    }
    exit 0
}

# ---------------------------------------------------------------- repair path
$isAdmin = Test-IsAdmin
$now = (Get-Date).ToString('o')
$backup = @(Read-BackupTable)
$changes = 0

# 1) MuiCache "friendly app name" entries (HKCU, no elevation needed)
$all = @()
foreach ($key in @($MuiCacheKey, $LegacyMuiCacheKey)) { $all += Get-TargetEntries $key }
$cacheChanges = @()
$skipped = @()
foreach ($e in $all) {
    if (-not (Test-HuaweiExePath $e.ExePath)) { continue }
    if (-not (Test-MaskedBrand $e.Friendly)) { continue }
    $newName = Resolve-BrandName $e.ExePath $e.Friendly
    if (-not $newName -or $newName -eq $e.Friendly) { $skipped += $e; continue }
    $cacheChanges += [pscustomobject]@{
        Kind      = 'muiCache'
        KeyName   = $e.KeyName
        ValueName = $e.ValueName
        OldValue  = $e.Friendly
        NewValue  = $newName
    }
}
foreach ($c in $cacheChanges) {
    Write-Host (('{0} -> "{1}" (was "{2}")') -f $c.ValueName, $c.NewValue, $c.OldValue)
    if ($DryRun) { continue }
    New-ItemProperty -LiteralPath $c.KeyName -Name $c.ValueName -Value ([string]$c.NewValue) -PropertyType String -Force | Out-Null
    $c | Add-Member -NotePropertyName FixedAt -NotePropertyValue $now -Force
    $backup += $c
    $changes++
}

# 2) Start Menu / Quick Launch shortcut and folder names (Task Manager app row)
if ($DryRun) {
    $shortcutPlan = @(New-ShortcutRenameOps)
    foreach ($op in $shortcutPlan) {
        Write-Host ('[dry-run] rename "' + $op.OldPath + '" -> "' + $op.NewPath + '"')
    }
    $shortcutChanges = $shortcutPlan.Count
} else {
    $shortcutChanges = 0
    $pass = 0
    while ($pass -lt 10) {
        $pass++
        $ops = @(New-ShortcutRenameOps)
        $moved = 0
        foreach ($op in $ops) {
            # Skip stale plans left over from a parent-folder rename in this
            # pass; they are re-discovered on the next pass.
            if (-not (Test-Path -LiteralPath $op.OldPath)) { continue }
            try {
                Move-Item -LiteralPath $op.OldPath -Destination $op.NewPath -Force -ErrorAction Stop
                Write-Host ('renamed "' + $op.OldPath + '" -> "' + $op.NewPath + '"')
                $backup += [pscustomobject]@{ Kind = 'shortcut'; OldPath = $op.OldPath; NewPath = $op.NewPath; FixedAt = $now }
                $moved++
            } catch {
                Add-Warning ('rename failed: ' + $op.OldPath + ' : ' + $_.Exception.Message)
            }
        }
        $shortcutChanges += $moved
        if ($moved -eq 0) { break }
    }
    $changes += $shortcutChanges
}

# 3) ARP display name in "设置 > 应用" (HKLM entry needs elevation)
$uninstallEntries = @(Get-UninstallBrandEntries)
$uninstallApplied = 0
foreach ($e in $uninstallEntries) {
    Write-Host (('应用列表名称: "{0}" -> "{1}"') -f $e.OldValue, $e.NewValue)
    if ($DryRun) { continue }
    try {
        Set-ItemProperty -LiteralPath $e.KeyName -Name $e.ValueName -Value ([string]$e.NewValue) -Force -ErrorAction Stop
        $e | Add-Member -NotePropertyName FixedAt -NotePropertyValue $now -Force
        $backup += $e
        $changes++
        $uninstallApplied++
    } catch {
        Add-Warning ('应用列表名称写入失败（需要管理员）: ' + $e.KeyName + ' : ' + $_.Exception.Message)
    }
}
if ($uninstallEntries.Count -gt 0 -and -not $isAdmin) {
    Add-Warning '当前不是管理员：公共开始菜单快捷方式与 HKLM 应用列表项可能未修复，请以管理员身份重新运行。'
}

# ---------------------------------------------------------------- summary
if ($DryRun) {
    Write-Host ''
    Write-Host ('[dry-run] 将修复 MuiCache ' + $cacheChanges.Count + ' 项、外壳快捷方式 ' + $shortcutChanges + ' 项、应用列表名称 ' + $uninstallEntries.Count + ' 项；未写入任何系统状态。')
    if (-not $isAdmin -and ($shortcutChanges -gt 0 -or $uninstallEntries.Count -gt 0)) {
        Write-Host '[dry-run] 提示：正式执行需要管理员权限（公共开始菜单 / HKLM 应用列表项）。'
    }
    exit 0
}

if ($changes -eq 0) {
    Write-Host '未发现被 XX 屏蔽的华为应用外壳名称（已是最新状态）。'
    foreach ($w in $script:Warnings) { Write-Host ('  WARN: ' + $w) }
    exit 0
}

Save-BackupTable $backup
Write-Host ''
Write-Host ('已修复 MuiCache ' + $cacheChanges.Count + ' 项、外壳快捷方式 ' + $shortcutChanges + ' 项、应用列表名称 ' + $uninstallApplied + ' 项；备份: ' + $BackupFile)
foreach ($w in $script:Warnings) { Write-Host ('  WARN: ' + $w) }
Write-Host '提示：任务管理器中的"应用"名称来自开始菜单快捷方式，重新打开任务管理器后生效；'
Write-Host '      开始菜单/文件资源管理器在刷新或重新登录后显示修复后的名称（可用 -RestartExplorer 立即刷新）。'

if ($RestartExplorer) {
    # Explorer caches app names in memory; a restart makes the corrected names
    # visible immediately.  Re-launch it detached from this process tree.
    Write-Host '正在重启 explorer.exe 以刷新外壳名称缓存…'
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 800
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
        Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe')
    }
}
exit 0
