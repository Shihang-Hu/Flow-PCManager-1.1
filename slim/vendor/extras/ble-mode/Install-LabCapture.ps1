#requires -Version 5.1
param([switch]$Remove)
$ErrorActionPreference = 'Continue'
$taskName = 'HwPcMod-LabCapture'
$script = Join-Path $PSScriptRoot 'Watch-LabSession.ps1'
$logDir = 'C:\ProgramData\HwPcMod\lab'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir 'capture-install.log'
function L([string]$m) {
    try { Add-Content -LiteralPath $log -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {}
    Write-Host $m
}

$dumps = Join-Path $PSScriptRoot 'Enable-LabDumps.ps1'
$trace = Join-Path $PSScriptRoot 'Lab-EtwTrace.ps1'
$packets = Join-Path $PSScriptRoot 'Lab-PacketTrace.ps1'
if ($Remove) {
    try { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue; L 'task removed' } catch { L ('remove failed: ' + $_.Exception.Message) }
    if (Test-Path -LiteralPath $dumps) { & powershell.exe -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $dumps -Remove }
    if (Test-Path -LiteralPath $trace) { & powershell.exe -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $trace -Stop }
    if (Test-Path -LiteralPath $packets) { & powershell.exe -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $packets -Stop }
    try { Unregister-ScheduledTask -TaskName 'HwPcMod-LabGuard' -Confirm:$false -ErrorAction SilentlyContinue } catch {}
    exit 0
}
if (Test-Path -LiteralPath $dumps) { & powershell.exe -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $dumps }
if (Test-Path -LiteralPath $trace) { & powershell.exe -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $trace }
if (Test-Path -LiteralPath $packets) { & powershell.exe -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $packets }

# 崩溃保护：代理导致 HiConnectivityService 崩溃时自动回滚 native
try {
    $guard = Join-Path $PSScriptRoot 'Lab-Guard.ps1'
    if (Test-Path -LiteralPath $guard) {
        $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $guardSettings = New-ScheduledTaskSettingsSet -Hidden -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
        $guardAction = New-ScheduledTaskAction -Execute $psExe -Argument ('-NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $guard + '"')
        $guardTrigger = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(2)) -RepetitionInterval (New-TimeSpan -Minutes 2) -RepetitionDuration (New-TimeSpan -Days 3650)
        $guardPrincipal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
        Register-ScheduledTask -TaskName 'HwPcMod-LabGuard' -Action $guardAction -Trigger $guardTrigger -Principal $guardPrincipal -Settings $guardSettings -Force | Out-Null
        Start-ScheduledTask -TaskName 'HwPcMod-LabGuard' -ErrorAction SilentlyContinue
        L 'guard registered'
    }
} catch { L ('guard register failed: ' + $_.Exception.Message) }

if (-not (Test-Path -LiteralPath $script)) { L ('watcher missing: ' + $script); exit 2 }
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$args = '-NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $script + '" -NoPause'
$action = New-ScheduledTaskAction -Execute $ps -Argument $args
$settings = New-ScheduledTaskSettingsSet -Hidden -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
$trigger1 = New-ScheduledTaskTrigger -AtLogOn
$trigger2 = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(1)) -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 3650)
$principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
try {
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger @($trigger1,$trigger2) -Principal $principal -Settings $settings -Force | Out-Null
    Start-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    L 'task registered/started'
    exit 0
} catch {
    L ('register failed: ' + $_.Exception.Message)
    exit 3
}
