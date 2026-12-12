#requires -Version 7.0
<#
.SYNOPSIS
    Verify the upstream-minus SlimProfile installation.

.DESCRIPTION
    Compares the deployed identity/proxy binaries with the upstream FLOW 1.1
    package payload, checks the HwMdcUI Prism module lines, Huawei services,
    WUCS installService registry values, firewall rules and the user-settings
    logon guard task.

.PARAMETER PackageDir
    Payload directory.  Defaults to the package recorded by the last
    Install-SlimProfile run, then to the vendored <repo>\slim\vendor, then to
    <repo>\build\tools\flow-core-extract\{app}.

.PARAMETER PcManagerDir
    Official PC Manager directory.
#>
[CmdletBinding()]
param(
    [string]$PackageDir = '',
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager'
)

$ErrorActionPreference = 'Stop'
$stateRoot = 'C:\ProgramData\HwPcMod\slim-profile'
$stateFile = Join-Path $stateRoot 'slim-profile-state.json'
$checks = New-Object System.Collections.ArrayList

function Check([string]$Name, [bool]$Ok, [string]$Detail = '', [switch]$WarnOnly) {
    [void]$checks.Add([pscustomobject]@{ Name = $Name; Ok = $Ok; WarnOnly = [bool]$WarnOnly })
    $level = if ($Ok) { 'PASS' } elseif ($WarnOnly) { 'WARN' } else { 'FAIL' }
    Write-Host ("[{0}] {1} {2}" -f $level, $Name, $Detail)
}
function Get-Sha([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

$state = $null
if (Test-Path -LiteralPath $stateFile) { try { $state = Get-Content -LiteralPath $stateFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } }
$profilePath = Join-Path $PSScriptRoot 'slim-profile.json'
$profile = Get-Content -LiteralPath $profilePath -Raw -Encoding UTF8 | ConvertFrom-Json
$extrasList = @($profile.extras | ForEach-Object { [string]$_ })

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
Write-Host ('package=' + $PackageDir)
Write-Host ('pcmanager=' + $pcm)

# Expected binaries come from the upstream package payload.
$expect = @(
    @{ Name = 'version.dll'; Src = 'mods\core-identity\version.dll' },
    @{ Name = 'HwPcModHook.dll'; Src = 'mods\core-identity\HwPcModHook.dll' },
    @{ Name = 'HwPcModIdentityLoader.dll'; Src = 'mods\core-identity\HwPcModIdentityLoader.dll' },
    @{ Name = 'HwMdcMod.dll'; Src = 'mods\hwmdcmod\HwMdcMod.dll' },
    @{ Name = 'RealtekWiFi.dll'; Src = 'extras\p2p\RealtekWiFi.dll' },
    @{ Name = 'RealtekBTHuawei.dll'; Src = 'extras\ble-mode\RealtekBTHuawei.dll' },
    @{ Name = 'wtsapi32.dll'; Src = 'extras\tablet-gpu-bypass\wtsapi32.dll' }
)
$unifiedStateFile = 'C:\ProgramData\HwPcMod\identity-v3\machine-identity.json'
$unifiedIdentityApplied = Test-Path -LiteralPath $unifiedStateFile
foreach ($e in $expect) {
    $src = Join-Path $PackageDir $e.Src
    $dst = Join-Path $pcm $e.Name
    $exp = Get-Sha $src
    $act = Get-Sha $dst
    if ($unifiedIdentityApplied -and $e.Name -in @('version.dll', 'HwPcModHook.dll')) {
        # Upstream unified-identity deliberately rewrites the identity binaries
        # with a per-machine SN/UUID, so the payload hash no longer applies.
        Check ('deployed ' + $e.Name + ' (unified identity)') ([bool]$act) ($act.Substring(0, [Math]::Min(16, $act.Length)))
    } else {
        Check ('deployed ' + $e.Name) ($exp -and $act -eq $exp) ($act.Substring(0, [Math]::Min(16, $act.Length)))
    }
}
if ($unifiedIdentityApplied) {
    $uid = Get-Content -LiteralPath $unifiedStateFile -Raw -Encoding UTF8 | ConvertFrom-Json
    Check 'unified per-machine identity state' ([bool]$uid.sn -and [bool]$uid.uuidHex) ([string]$uid.sn)
} else {
    Check 'unified per-machine identity state' $true 'not enabled (payload identity)' -WarnOnly
}
if ($extrasList -contains 'basic-service-identity') {
    $bsVersion = Join-Path (Split-Path -Parent $pcm) 'BasicService\version.dll'
    $pcVersion = Join-Path $pcm 'version.dll'
    $bsHash = Get-Sha $bsVersion
    $pcHash = Get-Sha $pcVersion
    Check 'BasicService unified identity' ([bool]$bsHash -and $bsHash -eq $pcHash) ($bsHash.Substring(0, [Math]::Min(16, $bsHash.Length)))
} else {
    Check 'BasicService unified identity' $true 'not enabled in profile' -WarnOnly
}
if ($extrasList -contains 'share-compat') {
    Check 'share-compat task' ([bool](Get-ScheduledTask -TaskName 'HwPcMod-ShareCompat' -ErrorAction SilentlyContinue)) '' -WarnOnly
    $shareStatus = 'C:\ProgramData\HwPcMod\share-channel\active-status.ini'
    if (Test-Path -LiteralPath $shareStatus) {
        $st = Get-Content -LiteralPath $shareStatus -Raw -Encoding UTF8
        $stDetail = ((@($st -split "\r?\n") | Where-Object { $_ -match 'effective_mode|peer_count' }) -join '; ')
        Check 'share-compat effective mode' ($st -match 'effective_mode=(auto|compat)' -or $st -match 'engine_running=1') $stDetail -WarnOnly
    }
}

$cfg = Join-Path $pcm 'HwMdcUI.exe.config'
if (Test-Path -LiteralPath $cfg) {
    $ct = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8
    Check 'identity Prism module' ($ct -match 'assemblyFile="HwPcModIdentityLoader\.dll"')
    Check 'HwMdcMod Prism module' ($ct -match 'assemblyFile="HwMdcMod\.dll"')
} else { Check 'HwMdcUI.exe.config exists' $false }

foreach ($s in @('HwPCCoreService', 'MBAMainService', 'HwDistributedMainService', 'HiConnectivityService', 'WUCS', 'WUCSProxy')) {
    $svc = Get-Service -Name $s -ErrorAction SilentlyContinue
    Check ('service ' + $s) ([bool]($svc -and $svc.Status -eq 'Running'))
}

foreach ($view in @('Registry64', 'Registry32')) {
    try {
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::$view)
        $k = $base.OpenSubKey('SOFTWARE\WUCS')
        $v = if ($k) { $k.GetValue('installService') } else { $null }
        if ($k) { $k.Dispose() }
        $base.Dispose()
        Check ('WUCS installService ' + $view) ([string]$v -eq 'TRUE') ([string]$v)
    } catch { Check ('WUCS installService ' + $view) $false $_.Exception.Message }
}

try {
    $fw = @(Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'HwPcMod-*' }).Count
    Check 'HwPcMod firewall rules' ($fw -gt 0) ([string]$fw)
} catch { Check 'HwPcMod firewall rules' $false $_.Exception.Message -WarnOnly }

Check 'user-settings logon guard task' ([bool](Get-ScheduledTask -TaskName 'HwPcModSlim-UserSettingsGuard' -ErrorAction SilentlyContinue)) '' -WarnOnly
Check 'user-settings hidden launcher' (Test-Path -LiteralPath (Join-Path $stateRoot 'Run-UserSettingsGuard.vbs')) '' -WarnOnly

$hwmdc = Join-Path $pcm 'HwMdcMod.dll'
if (Test-Path -LiteralPath $hwmdc) { Check 'HwMdcMod.dll present' $true } else { Check 'HwMdcMod.dll present' $false }
Check 'PCManager.exe present' (Test-Path -LiteralPath (Join-Path $pcm 'PCManager.exe'))

$fails = @($checks | Where-Object { -not $_.Ok -and -not $_.WarnOnly })
$warns = @($checks | Where-Object { -not $_.Ok -and $_.WarnOnly })
Write-Host ''
Write-Host ("RESULT: {0} ({1} warnings)" -f $(if ($fails.Count) { 'FAIL' } else { 'PASS' }), $warns.Count)
if ($fails.Count) { exit 1 }
exit 0
