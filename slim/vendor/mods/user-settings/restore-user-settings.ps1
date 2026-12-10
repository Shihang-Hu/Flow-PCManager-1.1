# gapfix user-level settings rollback (HKCU only)
# Restores values recorded by apply-user-settings.ps1 (%LOCALAPPDATA%\HwPcMod\gapfix-user-settings.json)
param(
  [string]$BackupFile = (Join-Path (Join-Path $env:LOCALAPPDATA 'HwPcMod') 'gapfix-user-settings.json')
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path $BackupFile)) { throw ('backup not found: ' + $BackupFile) }
$data = Get-Content $BackupFile -Raw | ConvertFrom-Json
$restored = 0
foreach ($prop in $data.values.PSObject.Properties) {
  $parts = $prop.Name -split '\|'
  $path = $parts[0]; $name = $parts[1]
  $entry = $prop.Value
  if ($null -eq $entry -or $null -eq $entry.value) {
    Remove-ItemProperty -Path $path -Name $name -ErrorAction SilentlyContinue
    Write-Host ('  removed ' + $path + '\' + $name)
  } else {
    if ($entry.type -eq 'DWord') {
      New-ItemProperty -Path $path -Name $name -Value ([int]$entry.value) -PropertyType DWord -Force | Out-Null
    } else {
      New-ItemProperty -Path $path -Name $name -Value ([string]$entry.value) -PropertyType String -Force | Out-Null
    }
    Write-Host ('  restored ' + $path + '\' + $name + ' = ' + $entry.value)
  }
  $restored++
}
Write-Host ('DONE. restored ' + $restored + ' values from ' + $BackupFile)

# Stop and remove the optional HwSettings account patch watcher (user scope)
$hwDir = Join-Path $env:LOCALAPPDATA 'HwPcMod'
$patchState = Join-Path $hwDir 'hwsettings-account-patch.json'
$stopFlag = Join-Path $hwDir 'hwsettings-account-patch.stop'
try { [IO.File]::WriteAllText($stopFlag, 'stop', (New-Object System.Text.UTF8Encoding($false))) } catch { }
Start-Sleep -Milliseconds 700
try {
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*HwSettingsAccountPatch.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
} catch { }
if (Test-Path -LiteralPath $patchState) {
  try {
    $st = Get-Content -LiteralPath $patchState -Raw | ConvertFrom-Json
    foreach ($p in @($st.startupCmd, $st.startupLauncher, $st.script, (Join-Path ([Environment]::GetFolderPath('Startup')) 'HwPcModAccountPatch.cmd'))) {
      if ($p -and (Test-Path -LiteralPath $p)) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue; Write-Host ('  removed ' + $p) }
    }
    Remove-Item -LiteralPath $patchState -Force -ErrorAction SilentlyContinue
  } catch { }
}
Remove-Item -LiteralPath $stopFlag -Force -ErrorAction SilentlyContinue
