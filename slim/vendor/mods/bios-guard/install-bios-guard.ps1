# Install HwPcMod BIOS guard as a SYSTEM scheduled task (idempotent, never fails the setup).
$ErrorActionPreference = 'Continue'
$stateRoot = 'C:\ProgramData\HwPcMod\BiosGuard'
$scriptDst = Join-Path $stateRoot 'BiosGuard.ps1'
$taskName = 'HwPcMod-BiosGuard'
$logPath = Join-Path $stateRoot 'install.log'

function Log([string]$m) {
  try {
    New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
    Add-Content -Path $logPath -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) -Encoding UTF8
  } catch {}
}

try {
  New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
  $src = Join-Path $PSScriptRoot 'BiosGuard.ps1'
  if (-not (Test-Path -LiteralPath $src)) { Log 'source BiosGuard.ps1 missing'; exit 0 }
  Copy-Item -LiteralPath $src -Destination $scriptDst -Force

  $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $scriptDst)
  $trigger = New-ScheduledTaskTrigger -AtStartup
  $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
  Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
  Start-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 1
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptDst -Once | Out-Null
  $state = [ordered]@{
    installedAt = (Get-Date).ToString('o')
    task = $taskName
    script = $scriptDst
    guardRoot = $scriptDst.Substring(0, $scriptDst.LastIndexOf('\'))
  }
  $state | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $stateRoot 'state.json') -Encoding UTF8
  Log 'bios guard installed'
} catch {
  Log ('bios guard install failed: ' + $_.Exception.Message)
}
exit 0
