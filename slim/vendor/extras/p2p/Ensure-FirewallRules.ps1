<#
.SYNOPSIS
    Idempotently adds Windows Defender Firewall inbound allow rules (Domain/Private/Public)
    for Huawei PCManager multi-screen & Huawei Share executables and compat channel ports,
    or cleanly removes all HwPcMod-* rules when called with -Remove.
#>
[CmdletBinding()]
param(
    [string]$PCManagerDir = 'C:\Program Files\Huawei\PCManager',
    [switch]$Remove
)

$ErrorActionPreference = 'Continue'

$programRules = @(
    @{ Name = 'HwPcMod-HwDistributedMainService'; Path = (Join-Path $PCManagerDir 'HwDistributedMainService.exe'); Desc = 'Allow Huawei DSoftBus distributed service inbound' },
    @{ Name = 'HwPcMod-HwMdcCenter';              Path = (Join-Path $PCManagerDir 'HwMdcCenter.exe');              Desc = 'Allow Huawei Multi-Device Center inbound' },
    @{ Name = 'HwPcMod-HwExScreen';               Path = (Join-Path $PCManagerDir 'HwExScreen.exe');               Desc = 'Allow Huawei Tablet Extended Screen inbound' },
    @{ Name = 'HwPcMod-HwMirror';                 Path = (Join-Path $PCManagerDir 'HwMirror.exe');                 Desc = 'Allow Huawei Multi-Screen Collaboration inbound' },
    @{ Name = 'HwPcMod-HwShareUI';                Path = (Join-Path $PCManagerDir 'HwShareUI.exe');                Desc = 'Allow Huawei Share UI inbound' },
    @{ Name = 'HwPcMod-HiConnectivityService';    Path = (Join-Path $PCManagerDir 'HiConnectivityService.exe');    Desc = 'Allow Huawei HiConnectivityService inbound' },
    @{ Name = 'HwPcMod-ShareCompatWorker';        Path = (Join-Path $PCManagerDir 'HwPcMod\HwStarRiverWorker.exe'); Desc = 'Allow HwPcMod Share Compat Worker inbound' }
)

$portRules = @(
    @{ Name = 'HwPcMod-ShareCompat-TCP5684';  Proto = 'TCP'; Port = '5684'; Desc = 'Allow HwPcMod Share Compat TCP 5684' },
    @{ Name = 'HwPcMod-ShareCompat-UDP5684';  Proto = 'UDP'; Port = '5684'; Desc = 'Allow HwPcMod Share Compat UDP 5684' },
    @{ Name = 'HwPcMod-ShareCompat-mDNS5353'; Proto = 'UDP'; Port = '5353'; Desc = 'Allow HwPcMod Share Compat mDNS UDP 5353' }
)

$allNames = @($programRules | ForEach-Object { $_.Name }) + @($portRules | ForEach-Object { $_.Name })

function Remove-AllHwPcModRules {
    $removed = 0
    foreach ($n in $allNames) {
        try {
            $existing = Get-NetFirewallRule -DisplayName $n -ErrorAction SilentlyContinue
            if ($existing) {
                $existing | Remove-NetFirewallRule -ErrorAction SilentlyContinue
                $removed++
            }
        } catch {
            try { & netsh.exe advfirewall firewall delete rule name="$n" 2>$null | Out-Null; $removed++ } catch {}
        }
    }
    return $removed
}

if ($Remove) {
    $cnt = Remove-AllHwPcModRules
    Write-Host ("[HwPcMod] 已清理防火墙规则: {0} 条" -f $cnt)
    exit 0
}

$applied = 0
foreach ($r in $programRules) {
    if (-not (Test-Path -LiteralPath $r.Path)) { continue }
    try {
        $existing = Get-NetFirewallRule -DisplayName $r.Name -ErrorAction SilentlyContinue
        if ($existing) { $existing | Remove-NetFirewallRule -ErrorAction SilentlyContinue }
        New-NetFirewallRule -DisplayName $r.Name -Direction Inbound -Action Allow -Program $r.Path -Profile Any -Enabled True -Description $r.Desc -ErrorAction Stop | Out-Null
        $applied++
    } catch {
        try {
            & netsh.exe advfirewall firewall delete rule name="$($r.Name)" 2>$null | Out-Null
            & netsh.exe advfirewall firewall add rule name="$($r.Name)" dir=in action=allow program="$($r.Path)" enable=yes profile=any 2>$null | Out-Null
            $applied++
        } catch {}
    }
}

foreach ($p in $portRules) {
    try {
        $existing = Get-NetFirewallRule -DisplayName $p.Name -ErrorAction SilentlyContinue
        if ($existing) { $existing | Remove-NetFirewallRule -ErrorAction SilentlyContinue }
        New-NetFirewallRule -DisplayName $p.Name -Direction Inbound -Action Allow -Protocol $p.Proto -LocalPort $p.Port -Profile Any -Enabled True -Description $p.Desc -ErrorAction Stop | Out-Null
        $applied++
    } catch {
        try {
            & netsh.exe advfirewall firewall delete rule name="$($p.Name)" 2>$null | Out-Null
            & netsh.exe advfirewall firewall add rule name="$($p.Name)" dir=in action=allow protocol=$($p.Proto) localport=$($p.Port) enable=yes profile=any 2>$null | Out-Null
            $applied++
        } catch {}
    }
}

Write-Host ("[HwPcMod] 已配置 Windows 防火墙全网络放行规则（Domain/Private/Public）: {0} 条" -f $applied)
exit 0
