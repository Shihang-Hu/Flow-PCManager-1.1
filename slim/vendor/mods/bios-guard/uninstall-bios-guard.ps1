# Remove HwPcMod BIOS guard. Restores blocked package names (uninstall means the identity spoof is gone too).
$ErrorActionPreference = 'Continue'
$stateRoot = 'C:\ProgramData\HwPcMod\BiosGuard'
$taskName = 'HwPcMod-BiosGuard'
$root = 'C:\ProgramData\Comms\BasicService\DriverUpgrade\Update\Downloaded'

try {
  Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*HwPcMod\BiosGuard\BiosGuard.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

  if (Test-Path -LiteralPath $root) {
    Get-ChildItem -LiteralPath $root -Recurse -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -like '*.biosguard-blocked' } |
      ForEach-Object {
        try { Rename-Item -LiteralPath $_.FullName -NewName ($_.Name -replace '\.biosguard-blocked$', '') -ErrorAction Stop } catch {}
      }
  }
} catch {}
exit 0
