[CmdletBinding()]
param(
    [ValidateSet('Install','Restore')][string]$Action = 'Install',
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [string]$StateRoot = 'C:\ProgramData\HwPcMod\collaboration-unlock',
    [string]$TestRoot,
    [switch]$DryRun,
    [switch]$TokenMismatch
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'MachineState.ps1')
if ($DryRun) {
    Write-Output 'Plan only: validate official UcsCertification.dll and running WUCS/WUCSProxy; snapshot both HKLM views and services; set installService REG_SZ TRUE. Restore uses the first snapshot. No machine or file changes.'
    return
}
Initialize-MachineState $TestRoot
Assert-SandboxPath $StateRoot
Assert-SandboxPath $PcManagerDir
$statePath = Join-Path $StateRoot 'original.clixml'
if ($Action -eq 'Restore') {
    if (-not (Test-Path -LiteralPath $statePath)) { Write-Output 'No collaboration state; no changes to restore.'; return }
    $state = Import-Clixml -LiteralPath $statePath
    if ($state.PcManagerDir -ne [IO.Path]::GetFullPath($PcManagerDir) -or $state.TestRoot -ne $script:Sandbox) { throw 'State belongs to a different installation or sandbox.' }
    foreach ($r in $state.Registry) { Write-MachineValue $r }
    # WUCS service running state belongs to the parent prepare snapshot, not this registry-only component.
    return
}
$dll = Join-Path $PcManagerDir 'plugins\UcsCertification.dll'
$hash = 'C4EEDC2DBBBD274BEEC0E5A0020C78662CE4D22F5E48B4F4880F0AFA0FFDA6CF'
# A sandbox supplies only a hash fixture; no test DLL is loaded or executed.
$actual = if ($TestRoot) { $script:Machine.UcsCertificationHash } elseif (Test-Path -LiteralPath $dll) { (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash } else { $null }
if ($actual -ne $hash) { throw 'Official installation integrity check failed: missing/unrecognized UcsCertification.dll. Repair using the official installer.' }
$services = @(Read-MachineService 'WUCS'; Read-MachineService 'WUCSProxy')
foreach ($s in $services) {
    # prepare has stopped Huawei services for file changes; registry installService does not require them running.
    if (-not $s.Exists) { throw "Official fallback prerequisite failed: $($s.Name) is not installed. Repair using the official installer; no success reported." }
}
New-Item -ItemType Directory -Path $StateRoot -Force | Out-Null
if (-not (Test-Path -LiteralPath $statePath)) {
    $values = @(Read-MachineValue 'Registry64' 'SOFTWARE\WUCS' 'installService'; Read-MachineValue 'Registry32' 'SOFTWARE\WUCS' 'installService')
    Save-FirstState $statePath @{ Registry=$values; PcManagerDir=[IO.Path]::GetFullPath($PcManagerDir); TestRoot=$script:Sandbox }
}
$original = Import-Clixml -LiteralPath $statePath
if ($original.PcManagerDir -ne [IO.Path]::GetFullPath($PcManagerDir) -or $original.TestRoot -ne $script:Sandbox) { throw 'State belongs to a different installation or sandbox.' }
Add-Content -LiteralPath (Join-Path $StateRoot 'account-notice.log') -Encoding UTF8 -Value ('Account policy: token consistency is not inferred from machine configuration. If tokens differ, the user must sign out and sign back in with the same official account using official UI. Account actions belong to the user; this component never signs out or clears credentials. TokenMismatchReported=' + [bool]$TokenMismatch)
try {
    foreach ($view in @('Registry64','Registry32')) { Set-MachineValue $view 'SOFTWARE\WUCS' 'installService' 'String' 'TRUE' }
} catch {
    $failure = $_
    try { foreach ($r in $original.Registry) { Write-MachineValue $r } } catch { Write-Warning "Restore failed; original state retained at $statePath : $_" }
    throw $failure
}
Write-Output 'UCS machine configuration applied. This is not a collaboration/account connectivity certification; same-account login is user-operated.'
