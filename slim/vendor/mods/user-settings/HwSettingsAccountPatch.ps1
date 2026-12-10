#requires -Version 5.1
<#
.SYNOPSIS
  Keep the HwSettings account-check function patched in memory for every new process.
.DESCRIPTION
  PCManager 14.0.7.310 HwSettings.exe fails its own account IPC even when the Huawei
  account is logged in (SendIPCMessage MSG_ACCOUNT_GETINFO failed / Account not login).
  The official remote-access switch therefore never reaches the component download.
  This watcher patches HwSettings.exe RVA 0x69DB0 to `mov al,1; ret` in memory only.
  No file is modified, no BIOS/SMBIOS/identity change, and RemotePC_Service still
  verifies the real account. Stop with the stop flag or by ending this process.
#>
$ErrorActionPreference = 'SilentlyContinue'
$logDir = Join-Path $env:LOCALAPPDATA 'HwPcMod'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir 'hwsettings-account-patch.log'
$stopFlag = Join-Path $logDir 'hwsettings-account-patch.stop'
function Log([string]$m) {
    try { Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') + ' ' + $m) -Encoding UTF8 } catch { }
}
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class HwSettingsPatch {
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr OpenProcess(uint access, bool inherit, int processId);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool ReadProcessMemory(IntPtr process, IntPtr address, byte[] buffer, IntPtr size, out IntPtr read);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool WriteProcessMemory(IntPtr process, IntPtr address, byte[] buffer, IntPtr size, out IntPtr written);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool VirtualProtectEx(IntPtr process, IntPtr address, UIntPtr size, uint newProtect, out uint oldProtect);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr handle);
}
"@
Log 'watcher started'
$patched = @{}
while ($true) {
    if (Test-Path -LiteralPath $stopFlag) { Log 'stop flag detected'; break }
    try {
        foreach ($proc in @(Get-Process -Name HwSettings -ErrorAction SilentlyContinue)) {
            $procId = [int]$proc.Id
            if ($patched.ContainsKey($procId)) { continue }
            $handle = [IntPtr]::Zero
            try {
                $handle = [HwSettingsPatch]::OpenProcess(0x1F0FFF, $false, $procId)
                if ($handle -eq [IntPtr]::Zero) { Log ('open failed pid=' + $procId + ' err=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error()); continue }
                $base = $proc.MainModule.BaseAddress.ToInt64()
                $address = [IntPtr]($base + 0x69DB0)
                $buffer = New-Object byte[] 3
                $read = [IntPtr]::Zero
                if (-not [HwSettingsPatch]::ReadProcessMemory($handle, $address, $buffer, [IntPtr]3, [ref]$read)) {
                    Log ('read failed pid=' + $procId + ' err=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error()); continue
                }
                if ($buffer[0] -eq 0xB0 -and $buffer[1] -eq 0x01 -and $buffer[2] -eq 0xC3) {
                    $patched[$procId] = $true; Log ('already patched pid=' + $procId); continue
                }
                $oldProtect = 0
                if (-not [HwSettingsPatch]::VirtualProtectEx($handle, $address, [UIntPtr]::new(3), 0x40, [ref]$oldProtect)) {
                    Log ('vprotect failed pid=' + $procId + ' err=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error()); continue
                }
                $patch = [byte[]](0xB0, 0x01, 0xC3)
                $written = [IntPtr]::Zero
                if ([HwSettingsPatch]::WriteProcessMemory($handle, $address, $patch, [IntPtr]3, [ref]$written)) {
                    [void][HwSettingsPatch]::VirtualProtectEx($handle, $address, [UIntPtr]::new(3), $oldProtect, [ref]$oldProtect)
                    $patched[$procId] = $true; Log ('patched pid=' + $procId)
                } else {
                    Log ('write failed pid=' + $procId + ' err=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error())
                }
            } catch {
                Log ('error pid=' + $procId + ' ' + $_.Exception.Message)
            } finally {
                if ($handle -ne [IntPtr]::Zero) { [void][HwSettingsPatch]::CloseHandle($handle) }
            }
        }
    } catch { Log ('loop error ' + $_.Exception.Message) }
    Start-Sleep -Milliseconds 200
}
Log 'watcher exited'
