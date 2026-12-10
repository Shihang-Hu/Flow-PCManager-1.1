#requires -Version 5.1
param([switch]$Remove)
$ErrorActionPreference = 'Continue'
$base = 'C:\ProgramData\HwPcMod\lab\dumps'
$root = 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps'
$apps = @('HwMirror.exe','HiConnectivityService.exe','HwMdcCenter.exe','PCManager.exe','HwMdcUI.exe')
$log = 'C:\ProgramData\HwPcMod\lab\dumps-setup.log'
New-Item -ItemType Directory -Force -Path 'C:\ProgramData\HwPcMod\lab' | Out-Null
function L([string]$m) {
    try { Add-Content -LiteralPath $log -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {}
    Write-Host $m
}
if ($Remove) {
    foreach ($a in $apps) {
        try { Remove-Item -LiteralPath (Join-Path $root $a) -Recurse -Force -ErrorAction SilentlyContinue } catch {}
    }
    L 'LocalDumps keys removed'
    exit 0
}
try {
    New-Item -ItemType Directory -Force -Path $base | Out-Null
    New-Item -Path $root -Force | Out-Null
    foreach ($a in $apps) {
        $k = Join-Path $root $a
        New-Item -Path $k -Force | Out-Null
        Set-ItemProperty -LiteralPath $k -Name DumpFolder -Value $base -Type ExpandString
        Set-ItemProperty -LiteralPath $k -Name DumpType -Value 1 -Type DWord
        Set-ItemProperty -LiteralPath $k -Name DumpCount -Value 10 -Type DWord
    }
    L ('LocalDumps enabled -> ' + $base)
    exit 0
} catch {
    L ('LocalDumps enable failed: ' + $_.Exception.Message)
    exit 2
}
