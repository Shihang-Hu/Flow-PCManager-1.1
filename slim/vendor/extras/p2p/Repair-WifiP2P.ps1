#requires -Version 5.1
# HwPcMod Wi-Fi P2P / 华为分享传输修复
# 目标：修复 HiConnectivityService 的 SoftAP/P2P 适配器缺失或异常。
# 不修改 EVOTestMode，不做 BLE 代理；只修复 Windows Wi-Fi Direct/SoftAP 承载。
param([switch]$DryRun, [switch]$NoRestart, [switch]$NoPause)
$ErrorActionPreference = 'Continue'
$logDir = 'C:\ProgramData\HwPcMod\p2p'
$log = Join-Path $logDir 'p2p-repair.log'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
function L([string]$m) {
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m
    try { Add-Content -LiteralPath $log -Value $line -Encoding UTF8 } catch {}
    Write-Host $line
}
function Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
if (-not $DryRun -and -not (Admin)) {
    $a = @('-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$PSCommandPath`"")
    if ($NoRestart) { $a += '-NoRestart' }
    if ($NoPause) { $a += '-NoPause' }
    try { Start-Process powershell.exe -Verb RunAs -ArgumentList $a | Out-Null } catch { Write-Host ('提权失败：' + $_.Exception.Message) }
    exit
}
L ('start dryrun=' + [bool]$DryRun)
$changed = $false

# 1) 驱动能力
try {
    $drv = & netsh.exe wlan show drivers 2>&1 | Out-String
    $drv | Out-File (Join-Path $logDir 'netsh-wlan-drivers.txt') -Encoding UTF8
    foreach ($line in ($drv -split "`r?`n")) {
        if ($line -match 'Wi-Fi Direct|P2P|Hosted|支持的承载网络|SoftAP') { L ('driver: ' + $line.Trim()) }
    }
} catch { L ('netsh failed: ' + $_.Exception.Message) }

# 1.5) 检测三方应用/虚拟网卡 IP 冲突（PCManager 报“三方应用 IP 地址冲突”）
try {
    $ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notmatch '^127\.' })
    foreach ($ip in $ips) {
        $ad = Get-NetAdapter -InterfaceIndex $ip.InterfaceIndex -ErrorAction SilentlyContinue
        L ('ip: ' + $ip.IPAddress + '/' + $ip.PrefixLength + ' if=' + $ip.InterfaceAlias + ' desc=' + $(if($ad){$ad.InterfaceDescription}else{''}) + ' state=' + $(if($ad){$ad.Status}else{''}))
    }
    $dups = @($ips | Group-Object IPAddress | Where-Object { $_.Count -gt 1 })
    foreach ($g in $dups) { L ('IP_CONFLICT duplicate=' + $g.Name + ' count=' + $g.Count) }
    $softAp = @($ips | Where-Object { $_.IPAddress -like '192.168.137.*' -or $_.IPAddress -like '192.168.49.*' })
    foreach ($s in $softAp) { L ('SOFTAP_SUBNET ip=' + $s.IPAddress + ' if=' + $s.InterfaceAlias) }
} catch { L ('ip conflict scan failed: ' + $_.Exception.Message) }
# 2) 查找 P2P/SoftAP 适配器（隐藏设备也要看）
$p2p = @(Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Where-Object {
    $_.InterfaceDescription -match '(?i)Wi-Fi Direct|Hosted Network|SoftAP|P2P'
})
if ($p2p.Count -eq 0) {
    L '未找到 Microsoft Wi-Fi Direct/SoftAP 虚拟适配器'
    # 尝试通过 PnP 设备树查找并启用
    $pnp = @(Get-PnpDevice -PresentOnly:$false -ErrorAction SilentlyContinue | Where-Object {
        $_.FriendlyName -match '(?i)Wi-Fi Direct|Hosted Network|SoftAP' -or $_.InstanceId -match '(?i)VWIFIMP_WFD|WIFIDIRECT|MS_WIFIDIRECT'
    })
    foreach ($d in $pnp) {
        L ('PnP: ' + $d.FriendlyName + ' status=' + $d.Status + ' problem=' + $d.Problem + ' instance=' + $d.InstanceId)
        if (-not $DryRun -and $d.Status -ne 'OK') {
            try { Enable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction Stop; L ('enabled ' + $d.InstanceId); $changed = $true } catch { L ('enable failed: ' + $_.Exception.Message) }
        }
    }
    # 尝试 hostednetwork allow 以触发虚拟适配器（若驱动支持）
    if (-not $DryRun) {
        try {
            $o = & netsh.exe wlan set hostednetwork mode=allow 2>&1 | Out-String
            L ('set hostednetwork mode=allow: ' + $o.Trim())
            $changed = $true
        } catch { L ('hostednetwork failed: ' + $_.Exception.Message) }
    }
    Start-Sleep -Seconds 1
    $p2p = @(Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Where-Object {
        $_.InterfaceDescription -match '(?i)Wi-Fi Direct|Hosted Network|SoftAP|P2P'
    })
}

foreach ($a in $p2p) {
    L ('adapter: ' + $a.Name + ' | ' + $a.InterfaceDescription + ' | status=' + $a.Status + ' | idx=' + $a.InterfaceIndex)
    if (-not $DryRun) {
        try {
            if ($a.Status -eq 'Disabled') {
                Enable-NetAdapter -Name $a.Name -Confirm:$false -ErrorAction Stop
                L ('enabled ' + $a.Name); $changed = $true
            } elseif ($a.Status -eq 'Disconnected') {
                # P2P 适配器应保持存在并可重新枚举；重启一次让 SoftAP 重新绑定。
                try {
                    Restart-NetAdapter -Name $a.Name -Confirm:$false -ErrorAction Stop
                    Start-Sleep -Seconds 1
                    L ('restarted ' + $a.Name)
                    $changed = $true
                } catch { L ('restart adapter failed: ' + $_.Exception.Message) }
            }
        } catch { L ('adapter action failed: ' + $_.Exception.Message) }
    }
}

# 3) 确保 WLAN AutoConfig 服务可用
try {
    $w = Get-Service -Name WlanSvc -ErrorAction SilentlyContinue
    if ($w) {
        L ('WlanSvc=' + $w.Status + ' start=' + $w.StartType)
        if (-not $DryRun -and $w.StartType -eq 'Disabled') {
            Set-Service -Name WlanSvc -StartupType Manual -ErrorAction SilentlyContinue
            L 'WlanSvc start type set Manual'; $changed = $true
        }
        if (-not $DryRun -and (-not $NoRestart) -and $w.Status -ne 'Running') {
            Start-Service -Name WlanSvc -ErrorAction SilentlyContinue
            L ('WlanSvc -> ' + (Get-Service WlanSvc).Status); $changed = $true
        }
    }
} catch { L ('WlanSvc failed: ' + $_.Exception.Message) }

# 4) 重启华为协同服务（让 SoftAP 重新枚举）
if (-not $DryRun -and -not $NoRestart) {
    foreach ($n in @('HiConnectivityService','HwDistributedMainService')) {
        try {
            Restart-Service -Name $n -Force -ErrorAction Stop
            L ('restarted ' + $n)
        } catch { L ('restart ' + $n + ' failed: ' + $_.Exception.Message) }
    }
}

L ('done changed=' + [bool]$changed + ' p2p_adapters=' + $p2p.Count)
$result = [pscustomobject]@{
    Time = (Get-Date).ToString('o')
    P2PAdapters = @($p2p | ForEach-Object { $_.Name + '|' + $_.InterfaceDescription + '|' + $_.Status })
    Changed = [bool]$changed
}
$result | ConvertTo-Json -Depth 4 | Out-File (Join-Path $logDir 'p2p-state.json') -Encoding UTF8

if (-not $NoPause -and -not $DryRun) { Read-Host '按回车关闭' }
