#requires -Version 5.1
param([switch]$Stop)
$ErrorActionPreference = 'Continue'
$dir = 'C:\ProgramData\HwPcMod\lab\packets'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$file = Join-Path $dir 'p2p-share.etl'
$log = Join-Path $dir 'packet.log'
function L([string]$m) {
    try { Add-Content -LiteralPath $log -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {}
    Write-Host $m
}
if ($Stop) {
    try { & pktmon.exe stop 2>&1 | Out-Null; L 'pktmon stopped' } catch { L ('pktmon stop failed: ' + $_.Exception.Message) }
    exit 0
}
try {
    & pktmon.exe stop 2>&1 | Out-Null
    & pktmon.exe start --capture --comp nics --pkt-size 128 --log-mode circular --file-name $file --file-size 64 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { L 'pktmon started' } else { L ('pktmon start exit=' + $LASTEXITCODE) }
} catch { L ('pktmon start failed: ' + $_.Exception.Message) }
exit 0
