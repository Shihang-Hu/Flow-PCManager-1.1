#requires -Version 5.1
param([switch]$Stop)
$ErrorActionPreference = 'Continue'
$dir = 'C:\ProgramData\HwPcMod\lab\etw'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$log = Join-Path $dir 'etw.log'
$sessions = @(
    @{ Name='HwPcMod-BthPort';  Provider='{8A1F9517-3A8C-4A9E-A018-4F17A200F277}'; File='bth-port.etl' },
    @{ Name='HwPcMod-BthUsb';   Provider='{33693E1D-246A-471B-83BE-3E75F47A832D}'; File='bth-usb.etl' },
    @{ Name='HwPcMod-WlanAuto'; Provider='{9580D7DD-0379-4658-9870-D5BE7D52D6DE}'; File='wlan-auto.etl' },
    @{ Name='HwPcMod-WlanMgr';  Provider='{E5C16D49-2464-4382-BB20-97A4B5465DB9}'; File='wlan-mgr.etl' },
    @{ Name='HwPcMod-Wfd';      Provider='{712880E9-7813-41A3-8E4C-E4E0C4F6580A}'; File='wfd.etl' },
    @{ Name='HwPcMod-VWiFi';    Provider='{314B2B0D-81EE-4474-B6E0-C2AAEC0DDBDE}'; File='vwifi.etl' }
)
function L([string]$m) {
    try { Add-Content -LiteralPath $log -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {}
    Write-Host $m
}
if ($Stop) {
    foreach ($s in $sessions) {
        try { & logman.exe stop $s.Name -ets 2>&1 | Out-Null; L ('stopped ' + $s.Name) } catch {}
    }
    exit 0
}
foreach ($s in $sessions) {
    try {
        & logman.exe delete $s.Name -ets 2>&1 | Out-Null
        $file = Join-Path $dir $s.File
        & logman.exe start $s.Name -p $s.Provider -f bincirc -max 64 -o $file -ets 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { L ('started ' + $s.Name) } else { L ('start ' + $s.Name + ' exit=' + $LASTEXITCODE) }
    } catch { L ('start ' + $s.Name + ' failed: ' + $_.Exception.Message) }
}
exit 0
