# HwPcMod BIOS guard: neutralise Huawei BIOS flasher packages before BasicService can run them.
# Runs as SYSTEM (scheduled task HwPcMod-BiosGuard) or once with -Once.
param([switch]$Once, [string]$Root = 'C:\ProgramData\Comms\BasicService\DriverUpgrade\Update\Downloaded')
$ErrorActionPreference = 'Continue'
$root = $Root
$stateRoot = 'C:\ProgramData\HwPcMod\BiosGuard'
$logPath = Join-Path $stateRoot 'guard.log'
$mutexName = 'Global\HwPcModBiosGuard'

function Log([string]$m) {
  try {
    New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
    if ((Test-Path $logPath) -and ((Get-Item $logPath).Length -gt 262144)) {
      Move-Item $logPath ($logPath + '.1') -Force
    }
    Add-Content -Path $logPath -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) -Encoding UTF8
  } catch {}
}

function Block-Item([System.IO.FileSystemInfo]$item) {
  if ($null -eq $item) { return }
  if ($item.Name -like '*.biosguard-blocked') { return }
  try {
    $newName = $item.Name + '.biosguard-blocked'
    if ($item.PSIsContainer) {
      Rename-Item -LiteralPath $item.FullName -NewName $newName -ErrorAction Stop
    } else {
      Rename-Item -LiteralPath $item.FullName -NewName $newName -ErrorAction Stop
    }
    Log ('blocked: ' + $item.FullName + ' -> ' + $newName)
  } catch {
    Log ('block failed (retry): ' + $item.FullName + ' :: ' + $_.Exception.Message)
  }
}

function Sweep {
  if (-not (Test-Path -LiteralPath $root)) { return }
  # 1) whole BIOS package folders (rename first: invalidates the install path)
  Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^BIOS' -and $_.Name -notlike '*.biosguard-blocked' } |
    ForEach-Object { Block-Item $_ }
  # 2) any leftover BIOS flasher / package under the download tree
  Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object {
      $_.Name -notlike '*.biosguard-blocked' -and (
        $_.Name -match 'BIOS' -and $_.Extension -in @('.exe', '.zip')
      )
    } | ForEach-Object { Block-Item $_ }
}

if ($Once) {
  Sweep
  Log 'once sweep complete'
  exit 0
}

$created = $false
$mutex = New-Object System.Threading.Mutex($true, $mutexName, [ref]$created)
if (-not $created) { exit 0 }
Log ('guard start pid=' + $PID)
while ($true) {
  try { Sweep } catch { Log ('sweep error: ' + $_.Exception.Message) }
  Start-Sleep -Seconds 2
}
