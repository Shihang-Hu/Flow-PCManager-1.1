#requires -Version 7.0
<#
.SYNOPSIS
    Best-effort rollback for the upstream-minus SlimProfile installation.

.DESCRIPTION
    Restores the upstream extras (BLE/P2P/GPU/HardwareHal/firewall), then calls
    the upstream mods Uninstall.ps1 with the latest mod-installer state.  The
    upstream components' own backups are used; this wrapper never deletes the
    official PC Manager.

.PARAMETER PackageDir
    Payload directory.  Defaults to the package recorded in
    C:\ProgramData\HwPcMod\slim-profile\slim-profile-state.json, then to the
    vendored <repo>\slim\vendor, then to the local extracted upstream payload.

.PARAMETER DryRun
    Print the plan and skip all changes.
#>
[CmdletBinding()]
param(
    [string]$PackageDir = '',
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$stateRoot = 'C:\ProgramData\HwPcMod\slim-profile'
$stateFile = Join-Path $stateRoot 'slim-profile-state.json'
$pwshExe = Join-Path $PSHOME 'pwsh.exe'
if (-not (Test-Path -LiteralPath $pwshExe)) { $pwshExe = (Get-Command pwsh.exe -ErrorAction Stop).Source }
$logFile = Join-Path (Join-Path $stateRoot 'logs') ('uninstall-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $logFile) | Out-Null
function Log([string]$m) { $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m; Write-Host $line; Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue }
function Invoke-Upstream([string]$Script, [string[]]$Arguments) {
    $out = & $pwshExe -NoProfile -ExecutionPolicy Bypass -File $Script @Arguments 2>&1
    foreach ($line in @($out)) { if ($null -ne $line) { Log ('  ' + [string]$line) } }
    return [int]$LASTEXITCODE
}

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $DryRun -and -not (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw '需要管理员权限。'
}

$state = $null
if (Test-Path -LiteralPath $stateFile) { try { $state = Get-Content -LiteralPath $stateFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } }
if (-not $PackageDir) {
    if ($state -and $state.packageDir -and (Test-Path -LiteralPath (Join-Path ([string]$state.packageDir) 'mods\Install.ps1'))) {
        $PackageDir = [string]$state.packageDir
    } elseif (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'vendor\mods\Install.ps1')) {
        $PackageDir = Join-Path $PSScriptRoot 'vendor'
    } else {
        $PackageDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'build\tools\flow-core-extract\{app}'
    }
}
if (-not (Test-Path -LiteralPath (Join-Path $PackageDir 'mods\Install.ps1'))) { throw ('上游包目录无效: ' + $PackageDir) }
$pcm = [IO.Path]::GetFullPath($PcManagerDir).TrimEnd('\')

Log '=== SlimProfile uninstall ==='
Log ('package=' + $PackageDir)
Log ('pcmanager=' + $pcm)
if ($DryRun) {
    Log 'DryRun: 将移除用户设置守护任务；恢复 BLE/P2P/GPU/HardwareHal/firewall extras；调用上游 mods Uninstall.ps1。'
    return
}

# Remove the persistence task first.
try {
    $t = Get-ScheduledTask -TaskName 'HwPcModSlim-UserSettingsGuard' -ErrorAction SilentlyContinue
    if ($t) { Stop-ScheduledTask -TaskName 'HwPcModSlim-UserSettingsGuard' -ErrorAction SilentlyContinue; Unregister-ScheduledTask -TaskName 'HwPcModSlim-UserSettingsGuard' -Confirm:$false -ErrorAction Stop; Log 'removed HwPcModSlim-UserSettingsGuard' }
} catch { Log ('remove guard task failed: ' + $_.Exception.Message) }
try {
    $launcher = Join-Path $stateRoot 'Run-UserSettingsGuard.vbs'
    if (Test-Path -LiteralPath $launcher) { Remove-Item -LiteralPath $launcher -Force -ErrorAction Stop; Log 'removed user-settings guard launcher' }
} catch { Log ('remove guard launcher failed: ' + $_.Exception.Message) }

# Restore extras in reverse order.
if (Test-Path -LiteralPath (Join-Path $PackageDir 'extras\p2p\Ensure-FirewallRules.ps1')) {
    [void](Invoke-Upstream (Join-Path $PackageDir 'extras\p2p\Ensure-FirewallRules.ps1') -Arguments @('-Remove'))
}
if (Test-Path -LiteralPath (Join-Path $PackageDir 'extras\hwmirror-fix\Patch-HwMirrorHardwareHal.ps1')) {
    [void](Invoke-Upstream (Join-Path $PackageDir 'extras\hwmirror-fix\Patch-HwMirrorHardwareHal.ps1') -Arguments @('-Restore'))
}
if (Test-Path -LiteralPath (Join-Path $PackageDir 'extras\tablet-gpu-bypass\Install-TabletGpuBypass.ps1')) {
    [void](Invoke-Upstream (Join-Path $PackageDir 'extras\tablet-gpu-bypass\Install-TabletGpuBypass.ps1') -Arguments @('-Mode', 'Restore', '-NoPause'))
}
if (Test-Path -LiteralPath (Join-Path $PackageDir 'extras\p2p\Set-P2pMode.ps1')) {
    [void](Invoke-Upstream (Join-Path $PackageDir 'extras\p2p\Set-P2pMode.ps1') -Arguments @('-Uninstall'))
}
if (Test-Path -LiteralPath (Join-Path $PackageDir 'extras\ble-mode\Set-BleMode.ps1')) {
    [void](Invoke-Upstream (Join-Path $PackageDir 'extras\ble-mode\Set-BleMode.ps1') -Arguments @('-Uninstall'))
}

# Restore HKCU user settings from the upstream backup written by apply-user-settings.
$restoreUser = Join-Path $PackageDir 'mods\user-settings\restore-user-settings.ps1'
if (Test-Path -LiteralPath $restoreUser) { [void](Invoke-Upstream $restoreUser -Arguments @()) }

# Upstream mods uninstaller, patched to use pwsh for child scripts.
$stateRoot = 'C:\ProgramData\HwPcMod\slim-profile'
$unSrc = Join-Path $PackageDir 'mods\Uninstall.ps1'
$unPatched = Join-Path $stateRoot 'Uninstall.slim.ps1'
$text = Get-Content -LiteralPath $unSrc -Raw -Encoding UTF8
$quoted = "'" + $pwshExe + "'"
$text = $text.Replace('& powershell.exe', ('& ' + $quoted))
$text = $text.Replace("(Join-Path `$PSHOME 'powershell.exe')", $quoted)
New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
[IO.File]::WriteAllText($unPatched, $text, (New-Object Text.UTF8Encoding($false)))
$rc = Invoke-Upstream $unPatched -Arguments @('-PackageDir', (Join-Path $PackageDir 'mods'), '-PcmDir', $pcm, '-NoElevate', '-Yes')
if ($rc -ne 0) { Log ('mods Uninstall exit=' + $rc) }
Log '卸载完成（官方电脑管家保留）。'
if ($rc -ne 0) { exit $rc }
exit 0
