# gapfix user-level settings (HKCU only, NO admin needed, reversible)
#   - HKCU\Software\Huawei\PCManager\setting\HwshareSwitchValue = 1        (华为分享 user switch on)
#   - HKCU\Software\Huawei\PCManager\HiShare\AutoDiscovery      = 1        (nearby auto-discovery on)
#   - HKCU\Software\Huawei\PCManager\setting\recordclipboards   = 1        (clipboard history recording on)
# These are REQUIRED but NOT SUFFICIENT for multi-screen/phone discovery:
#   still need: logged-in Huawei account (Personal Center), WLAN connected/on, phone-side conditions.
# Current values are backed up to %LOCALAPPDATA%\HwPcMod\gapfix-user-settings.json
param(
  [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
$PCMKey   = 'HKCU:\Software\Huawei\PCManager'
$Setting  = Join-Path $PCMKey 'setting'
$HiShare  = Join-Path $PCMKey 'HiShare'
$BackupDir = Join-Path $env:LOCALAPPDATA 'HwPcMod'
$BackupFile = Join-Path $BackupDir 'gapfix-user-settings.json'

function Get-Val([string]$path, [string]$name) {
  $p = Get-ItemProperty -Path $path -Name $name -ErrorAction SilentlyContinue
  if ($null -eq $p) { return $null }
  return $p.$name
}
function Set-Val([string]$path, [string]$name, $value, [string]$type) {
  if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
  if ($type -eq 'DWord') { New-ItemProperty -Path $path -Name $name -Value ([int]$value) -PropertyType DWord -Force | Out-Null }
  else { New-ItemProperty -Path $path -Name $name -Value ([string]$value) -PropertyType String -Force | Out-Null }
}

$targets = @(
  @{ path=$Setting; name='HwshareSwitchValue'; type='DWord'; value=1 },
  @{ path=$Setting; name='CurrentHwshareSwitchValue'; type='DWord'; value=1; onlyIfExists=$true },
  @{ path=$HiShare; name='AutoDiscovery'; type='DWord'; value=1 },
  @{ path=$Setting; name='recordclipboards'; type='DWord'; value=1 },
  @{ path=$Setting; name='recorddocs'; type='DWord'; value=1 },
  # Screenshot engine selector (VERIFIED ON REAL MACHINE 2026-10-25):
  #   SnipperSelection = 0 -> Windows SnippingTool (ms-screenclip)
  #   SnipperSelection = 1 -> native Huawei ScreenSnipper.exe (restores官方截图 UI)
  # This is the decisive per-user switch; FeatureSwitch MicrosoftSnipper patch alone is NOT enough.
  @{ path=$PCMKey+'\\MDC'; name='SnipperSelection'; type='DWord'; value=1 }
)

# backup current state (always)
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
$before = @{}
foreach ($t in $targets) {
  $key = $t.path + '|' + $t.name
  $v = Get-Val $t.path $t.name
  $before[$key] = if ($null -eq $v) { $null } else { @{ value=$v; type=$t.type } }
}
if ($DryRun) {
  Write-Host '=== DRY RUN: current values ==='
  $before.GetEnumerator() | ForEach-Object { Write-Host ('  ' + $_.Key + ' = ' + ($_.Value | ConvertTo-Json -Compress -Depth 4)) }
  Write-Host '=== DRY RUN: planned ==='
  foreach ($t in $targets) { Write-Host ('  ' + $t.path + '\' + $t.name + ' -> ' + $t.value) }
  exit 0
}
if (Test-Path -LiteralPath $BackupFile) {
  Write-Host ('backup kept from first install: ' + $BackupFile)
} else {
  @{ timestamp=(Get-Date).ToString('o'); values=$before } | ConvertTo-Json -Depth 6 | Set-Content -Path $BackupFile -Encoding UTF8
  Write-Host ('backup: ' + $BackupFile)
}

foreach ($t in $targets) {
  $cur = Get-Val $t.path $t.name
  if ($t.onlyIfExists -and $null -eq $cur) { Write-Host ('  skip (absent): ' + $t.name); continue }
  Set-Val $t.path $t.name $t.value $t.type
  Write-Host ('  set ' + $t.path + '\' + $t.name + ' = ' + $t.value + ' (was ' + $cur + ')')
}
Write-Host ''
# The HwSettings account patch runs inside HwPcModUserGuard.ps1 (remote-keepalive component).
Write-Host ''
Write-Host 'NOTE: multi-screen/phone detection still needs a logged-in Huawei account + WLAN connected + phone-side conditions.'
Write-Host ('Rollback: powershell -NoProfile -ExecutionPolicy Bypass -File ' + (Join-Path $PSScriptRoot 'restore-user-settings.ps1'))
