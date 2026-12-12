#requires -Version 7.0
<#
.SYNOPSIS
    FLOW 1.1 "upstream minus" installer: install only the multi-screen
    collaboration subset by filtering the upstream component manifest.

.DESCRIPTION
    This installer does not reimplement the compatibility layer.  It takes the
    upstream FLOW 1.1 package (extracted setup payload), keeps the upstream
    component definitions and payload files untouched, and drives the upstream
    mods orchestrator with a slim manifest generated from slim-profile.json.

    The result is upstream FLOW minus every component that is not needed for
    multi-screen collaboration:
      - identity-v2 + official native baseline/data fixes
      - HwMdcMod control-center keepalive
      - HwShare/AutoDiscovery user settings
      - BIOS flash guard and WUCS installService prerequisite
      - upstream BLE / WiFiCx P2P / wtsapi32 / HardwareHal / firewall extras

    Reversible files are backed up by the upstream mods installer
    (C:\ProgramData\HwPcMod\backup\mod-installer\...) and by the extras
    scripts' own state.  Run Uninstall-SlimProfile.ps1 for best-effort rollback.

.PARAMETER PackageDir
    Payload directory.  Defaults to the vendored repo payload
    <repo>\slim\vendor (recommended), then to an extracted upstream FLOW 1.1
    package / locally extracted build\tools\flow-core-extract\{app}.

.PARAMETER PcManagerDir
    Official PC Manager directory.  Official PC Manager 14.0.7.310 must already
    be installed and complete; it is the prerequisite, not part of this profile.

.PARAMETER SkipExtras
    Skip the upstream extras scripts (BLE/P2P/GPU/HardwareHal/firewall).

.PARAMETER DryRun
    Print the selected components and planned actions without changing the
    machine.

.NOTES
    Requires PowerShell 7 and administrator rights.  The upstream script copies
    are patched in a private state directory to call pwsh.exe instead of
    Windows PowerShell 5.1 for their child invocations.
#>
[CmdletBinding()]
param(
    [string]$PackageDir = '',
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [switch]$SkipExtras,
    [switch]$SkipPostStart,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$stateRoot = 'C:\ProgramData\HwPcMod\slim-profile'
$logDir = Join-Path $stateRoot 'logs'
$ts = Get-Date -Format 'yyyyMMdd-HHmmss'
$logFile = Join-Path $logDir ('install-' + $ts + '.log')
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

function Write-SlimLog {
    param([string]$Message, [ValidateSet('INFO', 'OK', 'WARN', 'ERROR', 'STEP')][string]$Level = 'INFO')
    $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    Write-Host $line
    Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
}

function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw '需要管理员权限（请从提升后的 PowerShell 7 运行）。'
    }
}

function Resolve-PackageDir([string]$Override) {
    $candidates = @()
    if ($Override) { $candidates += $Override }
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $candidates += (Join-Path $PSScriptRoot 'vendor')
    $candidates += (Join-Path $repoRoot 'build\tools\flow-core-extract\{app}')
    $candidates += 'C:\ProgramData\HwPcMod\slim-profile\package'
    foreach ($c in $candidates) {
        if (-not $c) { continue }
        $full = [IO.Path]::GetFullPath($c)
        if ((Test-Path -LiteralPath (Join-Path $full 'mods\Install.ps1')) -and
            (Test-Path -LiteralPath (Join-Path $full 'mods\installer-manifest.json')) -and
            (Test-Path -LiteralPath (Join-Path $full 'extras'))) {
            return $full.TrimEnd('\')
        }
    }
    throw '找不到 slim payload：仓库内 slim\vendor 或上游 FLOW 1.1 解包目录（需包含 mods\Install.ps1、mods\installer-manifest.json、extras）。可用 -PackageDir 指定。'
}

function Get-PcManagerDisplayVersion([string]$Dir) {
    if (-not (Test-Path -LiteralPath (Join-Path $Dir 'PCManager.exe'))) { return $null }
    foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
        try {
            foreach ($k in @(Get-ChildItem -Path $root -ErrorAction SilentlyContinue)) {
                try {
                    $p = Get-ItemProperty -Path $k.PSPath -ErrorAction SilentlyContinue
                    if ($p -and [string]$p.DisplayName -match '(?i)(Huawei|PCManager|电脑管家)' -and $p.DisplayVersion) { return [string]$p.DisplayVersion }
                } catch { }
            }
        } catch { }
    }
    return $null
}

function Invoke-Upstream([string]$Script, [string[]]$Arguments) {
    $out = & $script:PwshExe -NoProfile -ExecutionPolicy Bypass -File $Script @Arguments 2>&1
    foreach ($line in @($out)) { if ($null -ne $line) { Write-SlimLog ('  ' + [string]$line) } }
    return [int]$LASTEXITCODE
}

try {
    $script:PwshExe = Join-Path $PSHOME 'pwsh.exe'
    if (-not (Test-Path -LiteralPath $script:PwshExe)) { $script:PwshExe = (Get-Command pwsh.exe -ErrorAction Stop).Source }
    Assert-Admin
    Write-SlimLog '=== FLOW SlimProfile (upstream-minus profile) ===' 'STEP'
    Write-SlimLog ('profile=' + (Join-Path $PSScriptRoot 'slim-profile.json'))

    $profilePath = Join-Path $PSScriptRoot 'slim-profile.json'
    if (-not (Test-Path -LiteralPath $profilePath)) { throw ('缺少 profile: ' + $profilePath) }
    $profile = Get-Content -LiteralPath $profilePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $allowed = @($profile.components | ForEach-Object { [string]$_ })
    if ($allowed.Count -eq 0) { throw 'profile.components 为空。' }

    $pkg = Resolve-PackageDir $PackageDir
    Write-SlimLog ('package=' + $pkg) 'OK'
    $pcm = [IO.Path]::GetFullPath($PcManagerDir).TrimEnd('\')
    $pcmVer = Get-PcManagerDisplayVersion $pcm
    if (-not $pcmVer) { throw ('未检测到已安装的官方电脑管家: ' + $pcm + '；请先安装官方 14.0.7.310 后再运行本 profile。') }
    Write-SlimLog ('pcmanager=' + $pcm + ' version=' + $pcmVer)
    if ($pcmVer -notmatch '^14\.0\.7\.310') { throw ('本 profile 只验证过官方 14.0.7.310，当前=' + $pcmVer + '。') }

    $srcManifest = Join-Path $pkg 'mods\installer-manifest.json'
    $srcObj = Get-Content -LiteralPath $srcManifest -Raw -Encoding UTF8 | ConvertFrom-Json
    $available = @($srcObj.components | ForEach-Object { [string]$_.id })
    $missing = @($allowed | Where-Object { $available -notcontains $_ })
    if ($missing.Count -gt 0) { throw ('profile 组件在 manifest 中不存在: ' + ($missing -join ',')) }
    $selected = @($allowed | Where-Object { $available -contains $_ })
    $excluded = @($srcObj.defaults | Where-Object { $selected -notcontains [string]$_ })

    Write-SlimLog ('selected components: ' + ($selected -join ','))
    Write-SlimLog ('excluded defaults: ' + ($excluded -join ','))

    if ($DryRun) {
        Write-SlimLog '--- DryRun 计划 ---' 'STEP'
        Write-SlimLog '1) 生成 slim installer-manifest.json（仅保留 selected components）'
        Write-SlimLog '2) mods\prepare-mod-phase.ps1 停服快照'
        Write-SlimLog '3) 调用上游 mods\Install.ps1（私有副本，子进程改为 pwsh）'
        Write-SlimLog '4) prepare-mod-phase -Restore 恢复服务'
        if (-not $SkipExtras) { Write-SlimLog ('5) extras: ' + (@($profile.extras) -join ',')) }
        if (-not $SkipPostStart) { Write-SlimLog '6) 启动 PCManager 后复应用 user-settings' }
        if (-not $SkipPostStart) { Write-SlimLog '7) 修复 Windows 外壳残留的 XX 品牌名（MuiCache / 开始菜单快捷方式 / 应用列表）' }
        Write-SlimLog 'DryRun 完成；未修改系统。' 'OK'
        return
    }

    New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
    $slimManifest = Join-Path $stateRoot 'installer-manifest.slim.json'
    $slimObj = Get-Content -LiteralPath $srcManifest -Raw -Encoding UTF8 | ConvertFrom-Json
    $slimObj.components = @($srcObj.components | Where-Object { $selected -contains [string]$_.id })
    $slimObj.installOrder = @($srcObj.installOrder | Where-Object { $selected -contains [string]$_ })
    $slimObj.defaults = @($srcObj.defaults | Where-Object { $selected -contains [string]$_ })
    $slimObj | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $slimManifest -Encoding UTF8
    Copy-Item -LiteralPath $profilePath -Destination (Join-Path $stateRoot 'slim-profile.used.json') -Force
    Write-SlimLog ('slim manifest: ' + $slimManifest) 'OK'

    # Copy and patch the upstream mods installer so its child invocations use pwsh.
    $modsSrc = Join-Path $pkg 'mods\Install.ps1'
    $modsPatched = Join-Path $stateRoot 'Install.slim.ps1'
    $modsText = Get-Content -LiteralPath $modsSrc -Raw -Encoding UTF8
    $quotedPwsh = "'" + $script:PwshExe + "'"
    $modsText = $modsText.Replace('& powershell.exe', ('& ' + $quotedPwsh))
    $modsText = $modsText.Replace("(Join-Path `$PSHOME 'powershell.exe')", $quotedPwsh)
    [IO.File]::WriteAllText($modsPatched, $modsText, (New-Object Text.UTF8Encoding($false)))
    Write-SlimLog ('patched mods installer: ' + $modsPatched)

    $prep = Join-Path $pkg 'mods\prepare-mod-phase.ps1'
    $prepArgs = @('-PcmDir', $pcm)
    $prepared = $false
    Write-SlimLog '=== prepare: 停服快照 ===' 'STEP'
    $prepRc = Invoke-Upstream -Script $prep -Arguments $prepArgs
    if ($prepRc -ne 0) { throw ('prepare-mod-phase 失败，exit=' + $prepRc) }
    $prepared = $true

    $modsRc = 1
    try {
        Write-SlimLog '=== 上游 mods Install（slim manifest） ===' 'STEP'
        $modsArgs = @(
            '-PackageDir', (Join-Path $pkg 'mods'),
            '-Manifest', $slimManifest,
            '-PcmDir', $pcm,
            '-Yes', '-NoElevate', '-Restart'
        )
        $modsRc = Invoke-Upstream -Script $modsPatched -Arguments $modsArgs
        if ($modsRc -ne 0) { throw ('mods Install.ps1 失败，exit=' + $modsRc) }
    } finally {
        if ($prepared) {
            Write-SlimLog '=== prepare: 恢复服务快照 ===' 'STEP'
            $restoreRc = Invoke-Upstream -Script $prep -Arguments (@('-Restore') + $prepArgs)
            if ($restoreRc -ne 0) { Write-SlimLog ('prepare-mod-phase -Restore exit=' + $restoreRc) 'WARN' }
        }
    }

    $warnings = New-Object System.Collections.ArrayList
    if (-not $SkipExtras) {
        Write-SlimLog '=== 上游 extras（多屏协同基础代理） ===' 'STEP'
        $extras = @($profile.extras | ForEach-Object { [string]$_ })
        if ($extras -contains 'ble-mode') {
            $rc = Invoke-Upstream -Script (Join-Path $pkg 'extras\ble-mode\Set-BleMode.ps1') -Arguments @('-Mode', 'auto')
            if ($rc -ne 0) {
                Write-SlimLog ('BLE mode 首次失败(exit={0})，按 -Force 重试（兼容旧版残留代理）' -f $rc) 'WARN'
                $rc = Invoke-Upstream -Script (Join-Path $pkg 'extras\ble-mode\Set-BleMode.ps1') -Arguments @('-Mode', 'auto', '-Force')
            }
            if ($rc -ne 0) { [void]$warnings.Add('BLE mode exit=' + $rc) }
        }
        if ($extras -contains 'p2p') {
            $rc = Invoke-Upstream -Script (Join-Path $pkg 'extras\p2p\Set-P2pMode.ps1') -Arguments @('-Mode', 'auto')
            if ($rc -ne 0) {
                Write-SlimLog ('P2P mode 首次失败(exit={0})，按 -Force 重试（兼容旧版残留代理）' -f $rc) 'WARN'
                $rc = Invoke-Upstream -Script (Join-Path $pkg 'extras\p2p\Set-P2pMode.ps1') -Arguments @('-Mode', 'auto', '-Force')
            }
            if ($rc -ne 0) { [void]$warnings.Add('P2P mode exit=' + $rc) }
        }
        if ($extras -contains 'tablet-gpu-bypass') {
            $rc = Invoke-Upstream -Script (Join-Path $pkg 'extras\tablet-gpu-bypass\Install-TabletGpuBypass.ps1') -Arguments @('-Mode', 'Install', '-NoPause')
            if ($rc -ne 0) { [void]$warnings.Add('tablet-gpu-bypass exit=' + $rc) }
        }
        if ($extras -contains 'hwmirror-fix') {
            $dry = Invoke-Upstream -Script (Join-Path $pkg 'extras\hwmirror-fix\Patch-HwMirrorHardwareHal.ps1') -Arguments @('-DryRun')
            if ($dry -eq 0) {
                $rc = Invoke-Upstream -Script (Join-Path $pkg 'extras\hwmirror-fix\Patch-HwMirrorHardwareHal.ps1') -Arguments @()
                if ($rc -ne 0) { [void]$warnings.Add('HardwareHal patch exit=' + $rc) }
            } else {
                Write-SlimLog 'HardwareHal 版本指纹不匹配，跳过补丁。' 'WARN'
            }
        }
        if ($extras -contains 'unified-identity') {
            $rc = Invoke-Upstream -Script (Join-Path $pkg 'extras\unified-identity\Apply-UnifiedIdentity.ps1') -Arguments @('-Mode', 'Apply', '-NoPause', '-NoLaunchUI', '-PcManagerDir', $pcm)
            if ($rc -ne 0) { [void]$warnings.Add('unified-identity exit=' + $rc) }
        }
        if ($extras -contains 'basic-service-identity') {
            # HOTA/cloud runs in Huawei\BasicService and does not import the
            # PCManager version.dll.  Without an app-local identity there, the
            # cloud device identity is empty and phone collaboration fails at
            # the security-authentication stage.  Deploy the same unified
            # identity DLL into BasicService while the Huawei services are
            # stopped by a fresh prepare snapshot.
            $bsDir = Join-Path (Split-Path -Parent $pcm) 'BasicService'
            $srcVer = Join-Path $pcm 'version.dll'
            $dstVer = Join-Path $bsDir 'version.dll'
            if ((Test-Path -LiteralPath $bsDir -PathType Container) -and (Test-Path -LiteralPath $srcVer -PathType Leaf)) {
                $srcHash = (Get-FileHash -LiteralPath $srcVer -Algorithm SHA256).Hash
                $dstHash = if (Test-Path -LiteralPath $dstVer -PathType Leaf) { (Get-FileHash -LiteralPath $dstVer -Algorithm SHA256).Hash } else { '' }
                if ($dstHash -ne $srcHash) {
                    $prep2Rc = Invoke-Upstream -Script $prep -Arguments $prepArgs
                    if ($prep2Rc -eq 0) {
                        try {
                            $backupVer = Join-Path $stateRoot 'BasicService.version.backup.dll'
                            if ((Test-Path -LiteralPath $dstVer -PathType Leaf) -and -not (Test-Path -LiteralPath $backupVer)) {
                                Copy-Item -LiteralPath $dstVer -Destination $backupVer -Force
                            }
                            Copy-Item -LiteralPath $srcVer -Destination $dstVer -Force
                            Write-SlimLog ('deployed unified identity to BasicService: ' + $dstVer) 'OK'
                        } finally {
                            [void](Invoke-Upstream -Script $prep -Arguments (@('-Restore') + $prepArgs))
                        }
                    } else {
                        [void]$warnings.Add('basic-service-identity prepare exit=' + $prep2Rc)
                    }
                } else {
                    Write-SlimLog 'BasicService identity already matches PCManager; skipped.'
                }
            } else {
                [void]$warnings.Add('BasicService directory or PCManager version.dll missing')
            }
        }
        if ($extras -contains 'firewall') {
            $rc = Invoke-Upstream -Script (Join-Path $pkg 'extras\p2p\Ensure-FirewallRules.ps1') -Arguments @('-PCManagerDir', $pcm)
            if ($rc -ne 0) { [void]$warnings.Add('firewall exit=' + $rc) }
        }
    }

    if (-not $SkipPostStart) {
        Write-SlimLog '=== post-start: 用户发现/分享开关 ===' 'STEP'
        foreach ($s in @('HwPCCoreService', 'MBAMainService', 'HwDistributedMainService', 'HiConnectivityService')) {
            $svc = Get-Service -Name $s -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -ne 'Running') { try { Start-Service -Name $s -ErrorAction Stop } catch { Write-SlimLog ('启动服务失败: ' + $s + ' ' + $_.Exception.Message) 'WARN' } }
        }
        if (-not (Get-Process -Name PCManager -ErrorAction SilentlyContinue)) {
            $pcmExe = Join-Path $pcm 'PCManager.exe'
            if (Test-Path -LiteralPath $pcmExe) { Start-Process -FilePath $pcmExe -WorkingDirectory $pcm | Out-Null }
        }
        Start-Sleep -Seconds 8
        $us = Join-Path $pkg 'mods\user-settings\apply-user-settings.ps1'
        if (Test-Path -LiteralPath $us) {
            $rc = Invoke-Upstream -Script $us -Arguments @()
            if ($rc -ne 0) { [void]$warnings.Add('user-settings exit=' + $rc) }
        } else {
            [void]$warnings.Add('user-settings script missing')
        }

        # PC Manager caches localized app display names on several shell
        # surfaces while it still runs in white-label (XX) branding mode:
        #   - MuiCache FriendlyAppName entries such as "XXXXXX图片查看器";
        #   - the install-time Start Menu shortcut "...\XXXXXX\PCManager\XX电脑管家.lnk"
        #     (Task Manager's "应用" row name comes from this shell app
        #     registration, so Task Manager keeps showing "XX电脑管家");
        #   - the ARP DisplayName "XX电脑管家（多屏协同和官方驱动）".
        # After the identity layer kicks in the app renders 华为 again, but these
        # artifacts are never refreshed.  Repair them once after the
        # identity/PC Manager startup (this step needs the admin rights the
        # installer already holds).
        $brandCacheSrc = Join-Path (Split-Path -Parent $PSScriptRoot) 'src\deployment-scripts\mods-orchestration\user-settings\Repair-ShellBrandCache.ps1'
        if (Test-Path -LiteralPath $brandCacheSrc) {
            $brandCacheDst = Join-Path $stateRoot 'Repair-ShellBrandCache.ps1'
            Copy-Item -LiteralPath $brandCacheSrc -Destination $brandCacheDst -Force
            $rc = Invoke-Upstream -Script $brandCacheDst -Arguments @()
            if ($rc -ne 0) {
                [void]$warnings.Add('brand-cache repair exit=' + $rc)
            } else {
                Write-SlimLog '已修复 Windows 外壳中残留的 XX 品牌名（MuiCache、任务管理器/开始菜单快捷方式、应用列表名称）。' 'OK'
            }
        } else {
            Write-SlimLog 'brand-cache repair script missing; skipped.' 'WARN'
        }
    }

    # Persist the discovery switches across PC Manager restarts/reboots.  PC
    # Manager rewrites AutoDiscovery while it starts; a one-shot post-start
    # re-apply is not enough after a reboot.
    $guardTaskName = 'HwPcModSlim-UserSettingsGuard'
    try {
        $guardScript = Join-Path $stateRoot 'Apply-UserSettings.ps1'
        $guardText = @'
#requires -Version 7.0
$ErrorActionPreference = 'Stop'
$hi = 'HKCU:\Software\Huawei\PCManager\HiShare'
$setting = 'HKCU:\Software\Huawei\PCManager\setting'
$logDir = Join-Path $env:LOCALAPPDATA 'HwPcMod'
$logFile = Join-Path $logDir 'slim-profile-user-settings.log'
function L($m) {
    try {
        if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
        Add-Content -LiteralPath $logFile -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') + '] ' + $m) -Encoding UTF8 -ErrorAction SilentlyContinue
    } catch { }
}
function Set-Dword($path, $name, $value) {
    if (-not (Test-Path -LiteralPath $path)) { New-Item -Path $path -Force | Out-Null }
    $cur = (Get-ItemProperty -Path $path -Name $name -ErrorAction SilentlyContinue).$name
    if ($cur -ne $value) {
        New-ItemProperty -Path $path -Name $name -Value $value -PropertyType DWord -Force | Out-Null
        L ("set $path\$name ($cur -> $value)")
    }
}
$deadline = (Get-Date).AddSeconds(180)
while ((Get-Date) -lt $deadline -and -not (Get-Process -Name PCManager -ErrorAction SilentlyContinue)) { Start-Sleep -Seconds 1 }
Start-Sleep -Seconds 5
$end = (Get-Date).AddSeconds(120)
while ((Get-Date) -lt $end) {
    Set-Dword $setting 'HwshareSwitchValue' 1
    Set-Dword $setting 'CurrentHwshareSwitchValue' 1
    Set-Dword $hi 'AutoDiscovery' 1
    Start-Sleep -Seconds 1
}
L 'guard monitor window finished'
'@
        [IO.File]::WriteAllText($guardScript, $guardText, (New-Object Text.UTF8Encoding($false)))
        # Windows 11 hosts console apps in Windows Terminal by default, so a
        # scheduled task that starts pwsh.exe directly pops a terminal window on
        # every logon (the terminal host ignores -WindowStyle Hidden).  Launch
        # pwsh through a hidden WSH launcher instead: the task action is then a
        # GUI-subsystem process and the child console is created with SW_HIDE.
        $guardLauncher = Join-Path $stateRoot 'Run-UserSettingsGuard.vbs'
        $launcherText = @(
            "' HwPcMod slim profile: hidden user-settings guard launcher (no console window)",
            'Set sh = CreateObject("WScript.Shell")',
            ('exe = "' + $script:PwshExe + '"'),
            ('scr = "' + $guardScript + '"'),
            'cmd = Chr(34) & exe & Chr(34) & " -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " & Chr(34) & scr & Chr(34)',
            'sh.Run cmd, 0, False'
        ) -join "`r`n"
        [IO.File]::WriteAllText($guardLauncher, $launcherText + "`r`n", (New-Object Text.ASCIIEncoding))
        $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $wscriptExe = Join-Path $env:SystemRoot 'System32\wscript.exe'
        $action = New-ScheduledTaskAction -Execute $wscriptExe -Argument ('//nologo "{0}"' -f $guardLauncher)
        $trigger = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
        $principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName $guardTaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
        Start-ScheduledTask -TaskName $guardTaskName -ErrorAction SilentlyContinue
        Write-SlimLog ('已注册用户设置守护任务（隐藏启动器）: ' + $guardTaskName) 'OK'
        Write-SlimLog ('守护任务启动器: ' + $guardLauncher)
    } catch {
        [void]$warnings.Add('user-settings guard: ' + $_.Exception.Message)
    }

    $stateFile = Join-Path $stateRoot 'slim-profile-state.json'
    [ordered]@{
        schemaVersion = 1
        installedAt = (Get-Date).ToString('o')
        packageDir = $pkg
        profile = $profile.name
        selectedComponents = @($selected)
        excludedDefaults = @($excluded)
        extras = @($profile.extras)
        userSettingsTask = $guardTaskName
        userSettingsLauncher = $guardLauncher
        logFile = $logFile
    } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $stateFile -Encoding UTF8

    Write-SlimLog '=== 安装后校验 ===' 'STEP'
    $checks = New-Object System.Collections.ArrayList
    function Add-Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
        [void]$script:checks.Add([pscustomobject]@{ Name = $Name; Ok = $Ok; Detail = $Detail })
        if ($Ok) { Write-SlimLog ('PASS ' + $Name + ' ' + $Detail) 'OK' } else { Write-SlimLog ('FAIL ' + $Name + ' ' + $Detail) 'ERROR' }
    }
    foreach ($f in @('version.dll', 'HwPcModHook.dll', 'HwPcModIdentityLoader.dll', 'HwMdcMod.dll', 'RealtekWiFi.dll', 'RealtekBTHuawei.dll', 'wtsapi32.dll')) {
        Add-Check ('deployed ' + $f) (Test-Path -LiteralPath (Join-Path $pcm $f))
    }
    $cfg = Join-Path $pcm 'HwMdcUI.exe.config'
    if (Test-Path -LiteralPath $cfg) {
        $ct = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8
        Add-Check 'config identity module' ($ct -match 'assemblyFile="HwPcModIdentityLoader\.dll"')
        Add-Check 'config HwMdcMod module' ($ct -match 'assemblyFile="HwMdcMod\.dll"')
    } else { Add-Check 'HwMdcUI.exe.config exists' $false }
    foreach ($s in @('HwPCCoreService', 'MBAMainService', 'HwDistributedMainService', 'HiConnectivityService', 'WUCS', 'WUCSProxy')) {
        $svc = Get-Service -Name $s -ErrorAction SilentlyContinue
        Add-Check ('service ' + $s) ([bool]($svc -and $svc.Status -eq 'Running'))
    }
    $fwCount = @(Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'HwPcMod-*' }).Count
    Add-Check 'firewall HwPcMod rules' ($fwCount -gt 0) ([string]$fwCount)
    Add-Check 'scheduled task HwPcModSlim-UserSettingsGuard' ([bool](Get-ScheduledTask -TaskName 'HwPcModSlim-UserSettingsGuard' -ErrorAction SilentlyContinue))

    $failed = @($checks | Where-Object { -not $_.Ok })
    Write-SlimLog ('安装完成: {0} 项通过, {1} 项失败, {2} 个警告' -f ($checks.Count - $failed.Count), $failed.Count, $warnings.Count) $(if ($failed.Count) { 'ERROR' } else { 'OK' })
    if ($warnings.Count -gt 0) { foreach ($w in $warnings) { Write-SlimLog ('WARN ' + $w) 'WARN' } }
    Write-SlimLog ('日志: ' + $logFile)
    Write-SlimLog '下一步：打开电脑管家/控制中心，手机保持蓝牙+华为分享+同一 Wi-Fi。' 'OK'
    if ($failed.Count -gt 0) { throw ('安装后校验失败: ' + (($failed | ForEach-Object { $_.Name }) -join ', ')) }
} catch {
    Write-SlimLog ('安装失败: ' + $_.Exception.GetBaseException().Message) 'ERROR'
    throw
}
